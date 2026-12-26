import Foundation
import Combine

// 趣智校园热水服务（UniGo 热水模块对外入口）。
//
// 状态管理选 ObservableObject（不用 @Observable）：Swift 5 模式下
// 与 @StateObject/@ObservedObject 配合最稳，父级整合零风险。
// 单例 `QuzhiService.shared`，全部方法 @MainActor。
//
// 接口口径：《趣智校园逆向分析文档》+ LinYu iOS（MIT）移植核心。
// 只操作本人账号与宿舍设备，不绕计费。loginCode 只进 Keychain。
// 钱包金额单位厘、账单金额单位元，模型层已换算成元并注明。

@MainActor
final class QuzhiService: ObservableObject {
    static let shared = QuzhiService()

    // MARK: 对外状态

    @Published private(set) var session: QuzhiSession?
    @Published private(set) var balanceYuan: Double?
    @Published private(set) var devices: [SavedDevice] = []
    @Published private(set) var deviceInfos: [String: QuzhiDevice] = [:]
    @Published private(set) var activeOrder: ActiveWaterOrder?
    @Published private(set) var bills: [QuzhiBill] = []
    @Published private(set) var useCode = UseCodeState.empty
    @Published private(set) var isBusy = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var lastSettlementYuan: Double?
    @Published private(set) var kickedReason: String?
    /// 用水已持续秒数（每秒刷新，无订单时为 0）。
    @Published private(set) var elapsedSeconds = 0

    var isLoggedIn: Bool { session != nil }
    var isWaterRunning: Bool { activeOrder != nil }
    var displayName: String { session?.displayName ?? "" }
    var maskedTelephone: String {
        guard let phone = session?.telephone, phone.count == 11 else { return "" }
        return "\(phone.prefix(3))****\(phone.suffix(4))"
    }

    /// BLE 扫描器（附近设备列表供 UI 观察）。
    let scanner = BleScanner()
    private let ble = BleSession()
    /// internal：QuzhiService+Features 扩展共用同一客户端。
    let api = QuzhiApiClient()
    private let sessionBox = SessionBox()
    private var timer: Timer?
    private var scannerCancellable: AnyCancellable?
    private var autoCloseFired = false

    private final class SessionBox {
        private let lock = NSLock()
        private var value: QuzhiSession?
        func get() -> QuzhiSession? { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ v: QuzhiSession?) { lock.lock(); defer { lock.unlock() }; value = v }
    }

    private init() {
        session = QuzhiSessionStore.load()
        // 上次余额缓存：主页打开先显示缓存，随后自动刷新。
        if session != nil,
           UserDefaults.standard.object(forKey: "quzhi.cachedBalanceYuan") != nil {
            balanceYuan = UserDefaults.standard.double(
                forKey: "quzhi.cachedBalanceYuan")
        }
        sessionBox.set(session)
        devices = SavedDeviceStore.all()
        if let order = ActiveOrderStore.load(),
           session == nil || order.ownerKey == session?.ownerKey {
            activeOrder = order
            elapsedSeconds = order.elapsedSeconds
        }
        scanner.activeSession = ble
        loadNearbyNameCache()
        scanner.onDiscoveredSn = { [weak self] sn in
            Task { @MainActor in self?.resolveNearbyName(snCode: sn) }
        }
        scannerCancellable = scanner.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        api.sessionProvider = { [sessionBox] in sessionBox.get() }
        api.onSessionExpired = { [weak self] in
            Task { @MainActor in self?.handleSessionExpired() }
        }
        if activeOrder != nil {
            startTimer()
            if let order = activeOrder {
                WaterLiveActivityManager.shared.startOrUpdate(order: order)
            }
        }
        writeWidgetSnapshot()
    }

    // MARK: - 登录

    /// 手机号 + 密码登录。密码字段为 MD5 大写末 10 位。
    func login(phone: String, password: String, remember: Bool) async throws {
        let phone = phone.trimmingCharacters(in: .whitespaces)
        guard phone.count == 11, phone.allSatisfy({ $0.isNumber }) else {
            throw QuzhiError.invalidInput("请输入 11 位手机号")
        }
        guard !password.isEmpty else { throw QuzhiError.invalidInput("请输入密码") }
        let data = try await api.post("/user/login", form: [
            "telephone": phone,
            "password": QuzhiCrypto.encryptPassword(password),
            "type": "0",
            "phoneSystem": "android",
            "version": "1.1.11",
        ], withAuth: false)
        let resp = try api.decode(LoginData.self, from: data, path: "login")
        try persistLogin(resp.data, phone: phone)
        if remember {
            QuzhiSessionStore.saveRemembered(phone: phone, password: password)
        } else {
            QuzhiSessionStore.clearRemembered()
        }
        await afterLogin()
    }

    /// 发送短信验证码（typeId=3 登录）。
    func sendSmsCode(phone: String) async throws {
        let phone = phone.trimmingCharacters(in: .whitespaces)
        guard phone.count == 11 else { throw QuzhiError.invalidInput("请输入 11 位手机号") }
        let data = try await api.get("/user/verification/code/get", query: [
            "telephone": phone,
            "secret": QuzhiCrypto.smsSecret(phone),
            "typeId": "3",
            "platform": "1",
        ], withAuth: false)
        _ = try api.decode(EmptyData.self, from: data, path: "smsCode")
    }

    /// 短信验证码登录（兼注册，未注册手机号会建号）。
    func loginWithSms(phone: String, smsCode: String) async throws {
        let phone = phone.trimmingCharacters(in: .whitespaces)
        guard phone.count == 11, !smsCode.isEmpty else {
            throw QuzhiError.invalidInput("请输入手机号和验证码")
        }
        let data = try await api.post("/user/registerAndLogin", form: [
            "telephone": phone,
            "smsCode": smsCode,
            "type": "5",
            "phoneSystem": "android",
            "version": "6.5.24",
        ], withAuth: false)
        let resp = try api.decode(LoginData.self, from: data, path: "smsLogin")
        try persistLogin(resp.data, phone: phone)
        await afterLogin()
    }

    private func persistLogin(_ data: LoginData?, phone: String) throws {
        guard let data, let loginCode = data.loginCode, !loginCode.isEmpty,
              let userId = data.userId,
              let accountId = data.userAccount?.accountId,
              let projectId = data.userAccount?.projectId
        else { throw QuzhiError.transport("登录响应不完整，请重试") }
        let newSession = QuzhiSession(
            loginCode: loginCode, userId: String(userId),
            accountId: String(accountId), projectId: String(projectId),
            telephone: phone, displayName: data.userAccount?.name ?? "")
        QuzhiSessionStore.save(newSession)
        session = newSession
        sessionBox.set(newSession)
        kickedReason = nil
        // 换账号时旧账号的设备/订单记录不带过来；同账号重登保留恢复态。
        if let order = activeOrder, order.ownerKey != newSession.ownerKey {
            activeOrder = nil
            ActiveOrderStore.clear()
            BleRecoveryStore.clear()
            stopTimer()
            WaterLiveActivityManager.shared.endAll()
        }
        QuzhiLog.info("趣智登录成功")
    }

    private func afterLogin() async {
        await refreshAll()
    }

    /// 记住的凭证（登录表单回填），无则 nil。
    func rememberedCredential() -> (phone: String, password: String)? {
        QuzhiSessionStore.rememberedCredential()
    }

    func clearRememberedCredential() {
        QuzhiSessionStore.clearRemembered()
    }

    /// 主动退出：清会话与本地记录（记住密码保留，供下次回填）。
    /// 用水中退出会失去关水入口，UI 应先确认。
    func logout() {
        session = nil
        sessionBox.set(nil)
        QuzhiSessionStore.clear()
        balanceYuan = nil
        UserDefaults.standard.removeObject(forKey: "quzhi.cachedBalanceYuan")
        bills = []
        useCode = .empty
        devices = []
        deviceInfos = [:]
        SavedDeviceStore.clear()
        activeOrder = nil
        ActiveOrderStore.clear()
        PendingSettlementStore.clearAll()
        BleRecoveryStore.clear()
        ble.disconnect()
        stopTimer()
        elapsedSeconds = 0
        WaterLiveActivityManager.shared.endAll()
        writeWidgetSnapshot()
    }

    /// 被挤号（errorCode 8）：清会话，保留订单恢复态，
    /// 重登后还能找到关水入口。水可能还在流，不结束灵动岛。
    private func handleSessionExpired() {
        guard session != nil else { return }
        session = nil
        sessionBox.set(nil)
        QuzhiSessionStore.clear()
        kickedReason = "账号已在其他设备登录，登录已失效"
        QuzhiLog.warn("趣智登录失效（被挤号），保留订单恢复态")
    }

    func consumeKickedReason() -> String? {
        defer { kickedReason = nil }
        return kickedReason
    }

    // MARK: - 余额 / 账单

    /// 钱包余额（元）。主路径文档口径 /account/wallet/money（厘），
    /// 失败退 LinYu 实测的 /account/wallet（money 为元）。
    @discardableResult
    func fetchBalance() async throws -> Double {
        do {
            let data = try await api.get("/account/wallet/money")
            let resp = try api.decode(WalletData.self, from: data, path: "walletMoney")
            if let yuan = resp.data?.yuan {
                balanceYuan = yuan
                UserDefaults.standard.set(yuan, forKey: "quzhi.cachedBalanceYuan")
                checkLowBalance(balanceYuan: yuan)
                writeWidgetSnapshot()
                return yuan
            }
            throw QuzhiError.transport("余额数据暂不可用")
        } catch let error as QuzhiError {
            if case .sessionExpired = error { throw error }
            if case .notLoggedIn = error { throw error }
            let data = try await api.get("/account/wallet")
            let resp = try api.decode(WalletData.self, from: data, path: "wallet")
            guard let yuan = resp.data?.yuan else {
                throw QuzhiError.transport("余额数据暂不可用")
            }
            balanceYuan = yuan
            UserDefaults.standard.set(yuan, forKey: "quzhi.cachedBalanceYuan")
            checkLowBalance(balanceYuan: yuan)
            writeWidgetSnapshot()
            return yuan
        }
    }

    /// 某月账单（month = "yyyy-MM"，金额元）。
    func fetchBills(month: String) async throws -> [QuzhiBill] {
        let data = try await api.get("/order/query/account/bill/list", query: [
            "month": month,
            "billRequestType": "2",
        ])
        let resp = try api.decode([BillItem].self, from: data, path: "billList")
        guard let rows = resp.data else { throw QuzhiError.transport("账单数据暂不可用") }
        return rows.compactMap { $0.consumeBillDTO?.toBill() }
            .sorted { $0.dateText > $1.dateText }
    }

    /// 最近 3 个月账单合并，写入 bills 状态。
    @discardableResult
    func loadRecentBills() async throws -> [QuzhiBill] {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM"
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        var all: [QuzhiBill] = []
        var lastError: Error?
        for offset in 0..<3 {
            guard let date = cal.date(byAdding: .month, value: -offset, to: Date()) else { continue }
            do {
                all += try await fetchBills(month: fmt.string(from: date))
            } catch {
                lastError = error
            }
        }
        if all.isEmpty, let lastError { throw lastError }
        bills = all.sorted { $0.dateText > $1.dateText }
        return bills
    }

    // MARK: - 设备

    /// 查设备台账（snCode 12 位）。
    func fetchDeviceInfo(snCode: String) async throws -> QuzhiDevice {
        guard let sn = DeviceAddress.normalize(snCode) else {
            throw QuzhiError.invalidInput("设备号应为 12 位")
        }
        let data = try await api.get("/device/info/mac", query: ["macAddress": sn])
        let resp = try api.decode(QuzhiDevice.self, from: data, path: "deviceInfo")
        guard let info = resp.data else { throw QuzhiError.transport("设备不存在或无权访问") }
        deviceInfos[info.sn.isEmpty ? sn : info.sn] = info
        persistNearbyNameCache()
        return info
    }

    /// 添加常用设备：接受 12 位设备号或二维码原文 `KLCXKJ-Water,G,xxxxxxxxxxxx`。
    @discardableResult
    func addDevice(snCodeOrQRCode input: String) async throws -> SavedDevice {
        let sn: String
        if let qr = DeviceAddress.parseQRCode(input) {
            sn = qr.snCode
        } else if let normalized = DeviceAddress.normalize(input) {
            sn = normalized
        } else {
            throw QuzhiError.invalidInput("请输入 12 位设备号或扫描设备二维码")
        }
        let info = try await fetchDeviceInfo(snCode: sn)
        var saved = SavedDevice(device: info)
        if saved.snCode.isEmpty { saved.snCode = sn }
        SavedDeviceStore.upsert(saved)
        devices = SavedDeviceStore.all()
        return saved
    }

    func removeDevice(snCode: String) {
        SavedDeviceStore.remove(snCode: snCode)
        devices = SavedDeviceStore.all()
        deviceInfos[snCode] = nil
    }

    /// 设备是否被占用（云端查询；蓝牙表恒返回空闲，仅供参考）。nil = 问不出来。
    func deviceInUse(snCode: String) async -> Bool? {
        let resp = try? await CloudShower.queryUsing(api: api, snCode: snCode)
        return resp?.deviceInUse
    }

    func scanNearby() {
        scanner.start()
        // 已缓存房间名的先展示，不闪回广播名；未缓存的逐台补查。
        for found in scanner.waterMeters {
            if let sn = found.parsedSnCode { resolveNearbyName(snCode: sn) }
        }
    }

    /// 附近水表房间名缓存（snCode → 台账），持久化避免重扫闪回广播名。
    private static let nearbyNameCacheKey = "quzhi.nearbyDeviceNames"
    private var resolvingNearby: Set<String> = []

    private func loadNearbyNameCache() {
        guard let data = UserDefaults.standard.data(forKey: Self.nearbyNameCacheKey),
              let cache = try? JSONDecoder().decode([String: QuzhiDevice].self, from: data)
        else { return }
        deviceInfos.merge(cache) { _, new in new }
    }

    private func persistNearbyNameCache() {
        let cache = deviceInfos.filter { !$0.value.displayName.isEmpty }
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: Self.nearbyNameCacheKey)
        }
    }

    /// 扫到附近水表后查台账补房间名与通信类型；查不到回退广播名。
    func resolveNearbyName(snCode: String) {
        guard isLoggedIn, deviceInfos[snCode] == nil,
              !resolvingNearby.contains(snCode) else { return }
        resolvingNearby.insert(snCode)
        Task { @MainActor in
            defer { resolvingNearby.remove(snCode) }
            if (try? await fetchDeviceInfo(snCode: snCode)) != nil {
                persistNearbyNameCache()
            }
        }
    }

    /// 附近列表主标题：房间名优先，查不到才显示广播名。
    func nearbyDisplayName(_ found: DiscoveredPeripheral) -> String {
        if let sn = found.parsedSnCode,
           let name = deviceInfos[sn]?.deviceName?
               .trimmingCharacters(in: .whitespaces),
           !name.isEmpty {
            return name
        }
        return found.name
    }
    func stopScan() { scanner.stop() }

    /// 把扫描到的附近水表加为常用设备。
    @discardableResult
    func addNearbyDevice(_ discovered: DiscoveredPeripheral) async throws -> SavedDevice {
        guard let sn = discovered.parsedSnCode else {
            throw QuzhiError.invalidInput("无法识别该设备编号")
        }
        return try await addDevice(snCodeOrQRCode: sn)
    }

    // MARK: - 刷新 / 恢复

    /// 刷新余额、设备台账，并恢复进行中订单 / 待对账结算。
    func refreshAll() async {
        guard isLoggedIn else { return }
        _ = try? await fetchBalance()
        for device in devices {
            _ = try? await fetchDeviceInfo(snCode: device.snCode)
        }
        await recoverActiveOrder()
        await retryPendingSettlements()
    }

    /// 订单恢复：本地有活跃订单则与服务端核对；
    /// 本地没有则查常用设备上有没有自己名下的进行中订单并接管。
    func recoverActiveOrder() async {
        guard let session else { return }
        if let order = activeOrder {
            guard order.channel == .cloud else { return }
            guard let resp = try? await CloudShower.queryUsing(api: api, snCode: order.snCode),
                  let inUse = resp.deviceInUse else { return }
            if !inUse {
                // 服务端已结束（自动关停/别处关闭）：转待对账结算。
                finishActiveOrderLocally(settle: true)
            } else if let owned = resp.ownedOrderNo(snCode: order.snCode),
                      owned != order.orderNo {
                var updated = order
                updated.orderNo = owned
                activeOrder = updated
                ActiveOrderStore.save(updated)
            }
            return
        }
        for device in devices {
            guard let resp = try? await CloudShower.queryUsing(api: api, snCode: device.snCode),
                  let owned = resp.ownedOrderNo(snCode: device.snCode) else { continue }
            let order = ActiveWaterOrder(
                snCode: device.snCode, orderNo: owned,
                deviceName: device.deviceName, channel: .cloud,
                startedAt: Date(),
                preDeductYuan: PreDeductPolicy.resolve(
                    device: device.withholdYuan,
                    response: resp.data?.preDeductMoney?.value),
                autoDisConSec: 0, consumeDate: "", ownerKey: session.ownerKey)
            adoptActiveOrder(order)
            statusMessage = "已恢复进行中的用水订单"
            return
        }
    }

    private func retryPendingSettlements() async {
        guard let session else { return }
        for pending in PendingSettlementStore.all() where pending.ownerKey == session.ownerKey {
            if let amount = await SettlementEngine.settleAmount(
                api: api, order: pending,
                fetchBills: { [weak self] month in
                    guard let self else { return [] }
                    return try await self.fetchBills(month: month)
                }) {
                PendingSettlementStore.clear(pending)
                lastSettlementYuan = amount
            }
        }
    }

    // MARK: - 开水 / 关水

    /// 开水：按台账 communicationTypeId / isBle 自动识别首选通道，
    /// 云端 306 或蓝牙找不到设备时互为兜底。涉及真实扣费。
    func startWater(device: SavedDevice) async throws {
        guard let session else { throw QuzhiError.notLoggedIn }
        guard activeOrder == nil else { throw QuzhiError.invalidInput("已有进行中的用水订单") }
        guard !isBusy else { throw QuzhiError.invalidInput("正在处理中，请稍候") }
        isBusy = true
        defer { isBusy = false }

        let info = (try? await fetchDeviceInfo(snCode: device.snCode)) ?? deviceInfos[device.snCode]
        let primary = info?.primaryChannel ?? device.primaryChannel
        let name = info?.displayName ?? device.deviceName

        switch primary {
        case .cloud:
            do {
                try await startCloud(device: device, info: info, name: name, session: session)
            } catch QuzhiError.deviceOffline {
                statusMessage = "云端不在线，改用蓝牙开启"
                try await startBle(device: device, info: info, name: name, session: session)
            }
        case .ble:
            do {
                try await startBle(device: device, info: info, name: name, session: session)
            } catch let error as QuzhiError {
                // 服务端明确只能蓝牙的表不兜底云端（必然 306）；
                // 仅蓝牙找不到设备且未被标记时才试云端。
                if case .bluetoothUnavailable = error, info?.isBle != true {
                    statusMessage = "附近未找到蓝牙设备，改用云端开启"
                    try await startCloud(device: device, info: info, name: name, session: session)
                } else {
                    throw error
                }
            }
        }
        var saved = device
        saved.lastUsedAt = Date()
        SavedDeviceStore.upsert(saved)
        devices = SavedDeviceStore.all()
        _ = try? await fetchBalance()
    }

    func startWater(snCode: String) async throws {
        if let device = devices.first(where: { $0.snCode == DeviceAddress.normalize(snCode) }) {
            try await startWater(device: device)
        } else {
            let device = try await addDevice(snCodeOrQRCode: snCode)
            try await startWater(device: device)
        }
    }

    private func startCloud(device: SavedDevice, info: QuzhiDevice?,
                            name: String, session: QuzhiSession) async throws {
        switch await CloudShower.open(api: api, snCode: device.snCode) {
        case .opened(let orderNo, let consumeDate, let autoDisCon, let preDeduct):
            adoptActiveOrder(ActiveWaterOrder(
                snCode: device.snCode, orderNo: orderNo, deviceName: name,
                channel: .cloud, startedAt: Date(),
                preDeductYuan: PreDeductPolicy.resolve(device: info?.withholdYuan,
                                                       response: preDeduct),
                autoDisConSec: autoDisCon, consumeDate: consumeDate,
                ownerKey: session.ownerKey))
            statusMessage = "已开水（云端）"
        case .resumed(let orderNo, let preDeduct):
            adoptActiveOrder(ActiveWaterOrder(
                snCode: device.snCode, orderNo: orderNo, deviceName: name,
                channel: .cloud, startedAt: Date(),
                preDeductYuan: PreDeductPolicy.resolve(device: info?.withholdYuan,
                                                       response: preDeduct),
                autoDisConSec: 0, consumeDate: "",
                ownerKey: session.ownerKey))
            statusMessage = "已恢复进行中的用水订单"
        case .inUseByOthers:
            throw QuzhiError.deviceInUseByOthers
        case .deviceOffline:
            throw QuzhiError.deviceOffline
        case .rejected(let message), .failed(let message):
            throw QuzhiError.business(code: -1, message: message)
        case .unconfirmed(let message):
            throw QuzhiError.unconfirmed(message)
        }
    }

    private func startBle(device: SavedDevice, info: QuzhiDevice?,
                          name: String, session: QuzhiSession) async throws {
        guard let info, let deviceId = info.deviceId else {
            throw QuzhiError.invalidInput("设备信息不完整，请刷新后重试")
        }
        let state = try await connectBle(device: device, info: info)
        defer { ble.disconnect() }

        var current = state
        if current.hasPendingSettle {
            // 上一笔遗留记录先补结算，清掉才能开新单。
            let result = await settleBlePending(info: info, state: current,
                                                orderNo: "", consumeDate: "")
            guard result.accepted else {
                throw QuzhiError.business(code: -1, message: "设备有未结清记录，请靠近后重试")
            }
            guard let refreshed = await ble.query() else {
                throw QuzhiError.bluetoothUnavailable("蓝牙无应答，请靠近设备重试")
            }
            current = refreshed
        }
        if current.isRunning {
            throw QuzhiError.deviceInUseByOthers
        }
        guard current.isIdle else {
            throw QuzhiError.business(code: -1, message: "设备状态异常（状态码 \(current.state)）")
        }

        let xfModel = "0"
        guard let signature = BleSign.signRateOrder(
            loginCode: session.loginCode, telephone: session.telephone,
            deviceId: String(deviceId), xfModel: xfModel,
            randomNumber: current.randomNumber)
        else { throw QuzhiError.sessionExpired }

        let data = try await api.post("/order/downRate/bluetooth/rateOrder", form:
            BleRequestFields.rate(
                deviceId: String(deviceId), mac: info.connectMac,
                macType: BleSign.macType(type: current.devType, a1: current.a1),
                bigTypeId: info.bigTypeId ?? 0, smallTypeId: info.smallTypeId ?? 0,
                state: current, xfModel: xfModel, signature: signature))
        let resp = try api.decode(BluetoothRateOrderData.self, from: data, path: "bluetoothRateOrder")
        guard let downHex = resp.data?.downData,
              let downBytes = BleFrame.fromHex(downHex), !downBytes.isEmpty
        else { throw QuzhiError.transport(resp.displayMessage ?? "获取计费信息失败，请重试") }

        let orderNo = resp.data?.resolvedOrderNo ?? ""
        let consumeDate = resp.data?.consumeDate ?? ""
        let startedAt = Date()
        BleRecoveryStore.save(BleRecoveryRecord(
            ownerKey: session.ownerKey, snCode: device.snCode, orderNo: orderNo,
            startedAt: startedAt, protocolType: current.protocolType,
            randomNumber: current.randomNumber, consumeDate: consumeDate))

        guard await ble.writeRate(downBytes) else {
            throw QuzhiError.unconfirmed("开启结果未确认，请检查是否出水")
        }
        adoptActiveOrder(ActiveWaterOrder(
            snCode: device.snCode, orderNo: orderNo, deviceName: name,
            channel: .ble, startedAt: startedAt,
            preDeductYuan: PreDeductPolicy.resolve(device: info.withholdYuan,
                                                  response: resp.data?.preDeductYuan),
            autoDisConSec: 0, consumeDate: consumeDate, ownerKey: session.ownerKey))
        statusMessage = "已开水（蓝牙）"
    }

    /// 关水并结算。返回本次消费（元），nil = 金额待对账（已登记，稍后自动复核）。
    @discardableResult
    func stopWater() async throws -> Double? {
        guard let session else { throw QuzhiError.notLoggedIn }
        guard let order = activeOrder else { throw QuzhiError.invalidInput("没有进行中的用水订单") }
        guard !isBusy else { throw QuzhiError.invalidInput("正在处理中，请稍候") }
        isBusy = true
        defer { isBusy = false }

        let amount: Double?
        switch order.channel {
        case .cloud:
            amount = try await stopCloud(order: order)
        case .ble:
            amount = try await stopBle(order: order, session: session)
        }
        lastSettlementYuan = amount
        statusMessage = amount.map { "已关水，本次消费 \(MoneyFormat.withSymbol($0))" }
            ?? "已关水，金额结算中"
        _ = try? await fetchBalance()
        _ = try? await loadRecentBills()
        return amount
    }

    private func stopCloud(order: ActiveWaterOrder) async throws -> Double? {
        var orderNo = order.orderNo
        if orderNo.isEmpty,
           let resp = try? await CloudShower.queryUsing(api: api, snCode: order.snCode),
           let owned = resp.ownedOrderNo(snCode: order.snCode) {
            orderNo = owned
        }
        switch await CloudShower.close(api: api, snCode: order.snCode, orderNo: orderNo) {
        case .closed, .replaced:
            break
        case .failed(let message):
            throw QuzhiError.business(code: -1, message: message)
        case .unconfirmed(let message):
            throw QuzhiError.unconfirmed(message)
        }
        let pending = PendingSettlement(
            snCode: order.snCode, orderNo: orderNo, startedAt: order.startedAt,
            deviceName: order.deviceName, createdAt: Date(),
            elapsedSec: order.elapsedSeconds, ownerKey: order.ownerKey)
        PendingSettlementStore.record(pending)
        clearActiveOrder()
        let amount = await SettlementEngine.settleAmount(
            api: api, order: pending,
            fetchBills: { [weak self] month in
                guard let self else { return [] }
                return try await self.fetchBills(month: month)
            })
        if amount != nil { PendingSettlementStore.clear(pending) }
        return amount
    }

    private func stopBle(order: ActiveWaterOrder, session: QuzhiSession) async throws -> Double? {
        let device = devices.first { $0.snCode == order.snCode }
            ?? SavedDevice(snCode: order.snCode, deviceName: order.deviceName,
                           deviceId: nil, bigTypeId: nil, smallTypeId: nil,
                           isBle: true, communicationTypeId: nil,
                           withholdYuan: order.preDeductYuan,
                           connectMac: order.snCode, lastUsedAt: Date())
        let info = deviceInfos[order.snCode]
        let state = try await connectBle(device: device, info: info)
        defer { ble.disconnect() }

        var current = state
        if current.isRunning {
            let result = await ble.closeValve()
            guard result.waterStopped else {
                throw QuzhiError.unconfirmed("关闭结果未确认，设备可能仍在出水")
            }
            // 等设备落稳到待结算态。
            for _ in 0..<4 {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let refreshed = await ble.query() else { break }
                current = refreshed
                if current.hasPendingSettle || current.isIdle { break }
            }
        }
        if current.isIdle {
            clearActiveOrder()
            BleRecoveryStore.clear()
            return nil
        }
        guard current.hasPendingSettle, let info else {
            throw QuzhiError.unconfirmed("阀门已关闭，但设备记录未结清，请靠近后重试")
        }
        let result = await settleBlePending(info: info, state: current,
                                            orderNo: order.orderNo,
                                            consumeDate: order.consumeDate)
        if result.accepted {
            clearActiveOrder()
            BleRecoveryStore.clear()
            return result.amount
        }
        await reportBleFail(consumeDate: order.consumeDate, session: session)
        let pending = PendingSettlement(
            snCode: order.snCode, orderNo: order.orderNo, startedAt: order.startedAt,
            deviceName: order.deviceName, createdAt: Date(),
            elapsedSec: order.elapsedSeconds, ownerKey: order.ownerKey)
        PendingSettlementStore.record(pending)
        clearActiveOrder()
        throw QuzhiError.unconfirmed("阀门已关闭，但设备记录未结清，请靠近后重试")
    }

    // MARK: - BLE 内部

    private func connectBle(device: SavedDevice, info: QuzhiDevice?) async throws -> DeviceState {
        guard let manager = scanner.manager else {
            throw QuzhiError.bluetoothUnavailable("蓝牙不可用")
        }
        guard let peripheral = await scanner.findPeripheral(snCode: device.snCode) else {
            throw QuzhiError.bluetoothUnavailable("附近未找到该设备，请靠近后重试")
        }
        guard await ble.connect(peripheral: peripheral, using: manager) else {
            throw QuzhiError.bluetoothUnavailable(ble.statusText)
        }
        guard let state = await ble.query() else {
            ble.disconnect()
            throw QuzhiError.bluetoothUnavailable("蓝牙无应答，请靠近设备重试")
        }
        let expectedMac = info?.connectMac ?? device.connectMac
        if !state.mac.isEmpty, !expectedMac.isEmpty,
           state.mac.caseInsensitiveCompare(expectedMac) != .orderedSame {
            ble.disconnect()
            throw QuzhiError.bluetoothUnavailable("连接的设备与台账不一致")
        }
        return state
    }

    /// 蓝牙采集 → 上传 → 写回。accepted = 服务端已记账；
    /// 写回失败不抹掉已确认金额。
    private func settleBlePending(info: QuzhiDevice, state: DeviceState,
                                  orderNo: String, consumeDate: String)
        async -> (accepted: Bool, amount: Double?) {
        guard let session else { return (false, nil) }
        guard let payload = await ble.collect(),
              payload.count >= 42, payload.first == 0x80
        else { return (false, nil) }
        let xfData = BleFrame.toHex(payload).lowercased()
        guard let signature = BleSign.signUpload(
            loginCode: session.loginCode, telephone: session.telephone, xfData: xfData)
        else { return (false, nil) }
        do {
            let data = try await api.post("/order/upload/bluetooth/data", form:
                BleRequestFields.upload(protocolType: state.protocolType,
                                        randomNumber: state.randomNumber,
                                        xfData: xfData, signature: signature))
            let resp = try api.decodeShell(BluetoothUploadData.self, from: data, path: "bluetoothUpload")
            let accepted = resp.isSuccess
                || QuzhiShell.bleUploadAcceptedCodes.contains(resp.errorCode ?? -1)
            guard accepted, let body = resp.data else { return (false, nil) }
            // 写回清设备记录，并回读状态确认（ACK 不能代替回读）。
            if let clData = body.clData, let bytes = KlcxkjCrypto.writeBackBytes(clData: clData) {
                for _ in 0..<2 {
                    _ = await ble.writeBack(bytes)
                    if let refreshed = await ble.query(), refreshed.isIdle { break }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            }
            return (true, body.upMoneyYuan)
        } catch {
            return (false, nil)
        }
    }

    private func reportBleFail(consumeDate: String, session: QuzhiSession) async {
        guard !consumeDate.isEmpty,
              let signature = BleSign.signFail(loginCode: session.loginCode,
                                               telephone: session.telephone,
                                               consumeDate: consumeDate)
        else { return }
        _ = try? await api.post("/order/upload/bluetooth/fail",
                                form: ["consumeDate": consumeDate, "signature": signature])
    }

    // MARK: - 洗澡码（使用码）

    /// 查当前洗澡码。打开页面只查、不生成（生成消耗当日额度）。
    @discardableResult
    func fetchUseCode() async throws -> UseCodeState {
        let data = try await api.get("/account/useCode/new")
        let resp = try api.decode(UseCodeData.self, from: data, path: "useCode")
        let body = resp.data
        useCode.currentCode = body?.useCode.flatMap { UseCodePolicy.isValidCode($0) ? $0 : nil }
        useCode.isEnabled = body?.useCodeStatus == 1
        useCode.canResetToday = body?.resetAvailability != 0
        return useCode
    }

    /// 手动生成候选码（消耗 1 次当日额度，180 秒有效，保留前导零）。
    @discardableResult
    func generateUseCodeCandidate() async throws -> String {
        let data = try await api.post("/account/useCode/new/generate")
        let resp = try api.decodeShell(GeneratedUseCode.self, from: data, path: "generateUseCode")
        if resp.errorCode == QuzhiShell.useCodeQuotaCode {
            useCode.remainingGenerations = 0
            throw QuzhiError.useCodeQuotaExhausted
        }
        guard resp.isSuccess, let code = resp.data?.useCode,
              UseCodePolicy.isValidCode(code)
        else {
            throw QuzhiError.business(code: resp.errorCode ?? -1,
                                      message: resp.displayMessage ?? "生成失败")
        }
        useCode.candidateCode = code
        useCode.candidateExpiresAt = Date().addingTimeInterval(UseCodePolicy.candidateLifetime)
        useCode.remainingGenerations = resp.data?.remainTimes
        return code
    }

    /// 领取候选码为生效码（唯一会改生效码的一步）。
    func claimUseCodeCandidate() async throws {
        guard let code = useCode.candidateCode,
              let expiresAt = useCode.candidateExpiresAt, expiresAt > Date()
        else { throw QuzhiError.invalidInput("候选码已过期，请重新生成") }
        let data = try await api.post("/account/useCode/new/set", form: ["useCode": code])
        _ = try api.decode(EmptyData.self, from: data, path: "setUseCode")
        useCode.candidateCode = nil
        useCode.candidateExpiresAt = nil
        _ = try? await fetchUseCode()
    }

    func setUseCodeEnabled(_ enabled: Bool) async throws {
        let data = try await api.post("/account/useCode/new/status/update",
                                      form: ["useCodeStatus": enabled ? "1" : "0"])
        _ = try api.decode(EmptyData.self, from: data, path: "useCodeStatus")
        useCode.isEnabled = enabled
    }

    // MARK: - 活跃订单 / 计时 / 快照

    private func adoptActiveOrder(_ order: ActiveWaterOrder) {
        activeOrder = order
        ActiveOrderStore.save(order)
        autoCloseFired = false
        elapsedSeconds = order.elapsedSeconds
        startTimer()
        WaterLiveActivityManager.shared.startOrUpdate(order: order)
        writeWidgetSnapshot()
    }

    private func clearActiveOrder() {
        activeOrder = nil
        ActiveOrderStore.clear()
        stopTimer()
        elapsedSeconds = 0
        WaterLiveActivityManager.shared.endAll()
        writeWidgetSnapshot()
    }

    private func finishActiveOrderLocally(settle: Bool) {
        guard let order = activeOrder else { return }
        if settle {
            PendingSettlementStore.record(PendingSettlement(
                snCode: order.snCode, orderNo: order.orderNo, startedAt: order.startedAt,
                deviceName: order.deviceName, createdAt: Date(),
                elapsedSec: order.elapsedSeconds, ownerKey: order.ownerKey))
        }
        clearActiveOrder()
        Task { await retryPendingSettlements() }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let order = activeOrder else { return }
        elapsedSeconds = order.elapsedSeconds
        // 云端自动关停：iOS 无常驻后台执行，只能在前台到点关阀。
        if let deadline = order.autoCloseDeadline, Date() >= deadline, !autoCloseFired, !isBusy {
            autoCloseFired = true
            Task { _ = try? await stopWater() }
        }
    }

    /// 写小组件快照（只非敏感：用水状态与更新时间，保留其他模块字段）。
    private func writeWidgetSnapshot() {
        var snapshot = WidgetSharedStore.read()
        snapshot.waterRunning = activeOrder != nil
        // 余额未拉到时保留快照旧值，不把小组件余额抹成空。
        if let balanceYuan { snapshot.balanceYuan = balanceYuan }
        snapshot.updatedAt = Date()
        WidgetSharedStore.write(snapshot)
    }
}
