import SwiftUI

/// 热水页（趣智校园）：登录、余额、设备、开水/关水、账单、洗澡码。
/// 热水 Tab 与首页 NavigationLink 共用。
/// 本视图不自带 NavigationStack，假定外层已有。
/// 配色用系统语义色 + systemBlue，内容层 List 标准材质，
/// 玻璃只在控制层（工具栏/按钮系统样式）。
struct WaterView: View {
    @ObservedObject private var service = QuzhiService.shared

    var body: some View {
        Group {
            if service.isLoggedIn {
                WaterHomeView(service: service)
            } else {
                WaterLoginView(service: service)
            }
        }
        .navigationTitle("热水")
        .tint(.blue)
    }
}

// MARK: - 登录

private struct WaterLoginView: View {
    @ObservedObject var service: QuzhiService
    @State private var phone = ""
    @State private var password = ""
    @State private var smsCode = ""
    @State private var useSms = false
    @State private var remember = true
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let kicked = service.kickedReason {
                Section {
                    Label(kicked, systemImage: "person.crop.circle.badge.exclamationmark")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                Picker("登录方式", selection: $useSms) {
                    Text("密码登录").tag(false)
                    Text("短信登录").tag(true)
                }
                .pickerStyle(.segmented)

                TextField("手机号", text: $phone)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .autocorrectionDisabled()

                if useSms {
                    HStack {
                        TextField("验证码", text: $smsCode)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                        Button("发送验证码") { sendCode() }
                            .disabled(isWorking || phone.count != 11)
                    }
                } else {
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                    Toggle("记住密码", isOn: $remember)
                }
            } header: {
                Text("趣智校园账号")
            } footer: {
                Text("与官方 App 共用同一会话，在别处登录会使这里失效。凭证只保存在本机钥匙串。")
            }

            Section {
                Button {
                    login()
                } label: {
                    HStack {
                        Spacer()
                        if isWorking { ProgressView() }
                        Text("登录").fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(isWorking || phone.count != 11
                          || (useSms ? smsCode.isEmpty : password.isEmpty))
            }
        }
        .onAppear {
            if phone.isEmpty, let saved = service.rememberedCredential() {
                phone = saved.phone
                password = saved.password
            }
        }
        .alert("登录失败", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func sendCode() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await service.sendSmsCode(phone: phone)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func login() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                if useSms {
                    try await service.loginWithSms(phone: phone, smsCode: smsCode)
                } else {
                    try await service.login(phone: phone, password: password, remember: remember)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - 已登录主页

private struct WaterHomeView: View {
    @ObservedObject var service: QuzhiService
    @State private var newSnCode = ""
    @State private var pendingStart: SavedDevice?
    @State private var confirmStop = false
    @State private var confirmLogout = false
    @State private var errorMessage: String?
    @State private var isWorking = false

    var body: some View {
        List {
            balanceSection
            featuresSection
            if let order = service.activeOrder {
                runningSection(order)
            }
            devicesSection
            nearbySection
            useCodeSection
            billsSection
            accountSection
        }
        .refreshable { await service.refreshAll() }
        .task {
            await service.refreshAll()
            _ = try? await service.fetchUseCode()
            _ = try? await service.loadRecentBills()
        }
        .confirmationDialog("开始用水？", isPresented: startBinding, titleVisibility: .visible) {
            Button("开水") {
                if let device = pendingStart { start(device) }
                pendingStart = nil
            }
            Button("取消", role: .cancel) { pendingStart = nil }
        } message: {
            Text("开阀后按用量实时计费，预扣金额以设备配置为准。")
        }
        .confirmationDialog("结束用水？", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("关水并结算") { stop() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("退出趣智校园登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { service.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(service.isWaterRunning
                 ? "正在用水，退出后将失去关水入口，请先关水。"
                 : "本地设备与订单记录会一并清除。")
        }
        .alert("提示", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var startBinding: Binding<Bool> {
        Binding(get: { pendingStart != nil }, set: { if !$0 { pendingStart = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    // MARK: 分区

    private var balanceSection: some View {
        Section {
            HStack {
                Label("钱包余额", systemImage: "wallet.pass")
                Spacer()
                Text(MoneyFormat.withSymbol(service.balanceYuan))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
            if let settled = service.lastSettlementYuan {
                HStack {
                    Text("上次消费").foregroundStyle(.secondary)
                    Spacer()
                    Text(MoneyFormat.withSymbol(settled)).monospacedDigit()
                }
            }
            if let status = service.statusMessage {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
            Picker(selection: lowBalanceThresholdBinding) {
                Text("低于 ¥2 提醒").tag(2.0)
                Text("低于 ¥5 提醒").tag(5.0)
                Text("低于 ¥10 提醒").tag(10.0)
                Text("低于 ¥20 提醒").tag(20.0)
            } label: {
                Label("低余额提醒", systemImage: "bell.badge")
            }
            .pickerStyle(.menu)
        } footer: {
            Text("余额低于阈值时发本地通知，同一天只提醒一次，余额回升后重置。通知开关在「我的」页。")
        }
    }

    private var lowBalanceThresholdBinding: Binding<Double> {
        Binding(get: { service.lowBalanceThresholdYuan },
                set: { service.setLowBalanceThreshold($0) })
    }

    // MARK: 功能入口

    private var featuresSection: some View {
        Section("趣智服务") {
            NavigationLink {
                QuzhiRechargeView()
            } label: {
                Label("钱包充值", systemImage: "plus.circle")
            }
            NavigationLink {
                QuzhiBillsView()
            } label: {
                Label("月账单与消费统计", systemImage: "chart.bar")
            }
            NavigationLink {
                QuzhiBathView()
            } label: {
                Label("公共浴室排队", systemImage: "shower")
            }
            NavigationLink {
                QuzhiPushView()
            } label: {
                Label("公告消息", systemImage: "megaphone")
            }
        }
    }

    private func runningSection(_ order: ActiveWaterOrder) -> some View {
        Section("正在用水") {
            HStack {
                Label(order.deviceName, systemImage: "drop.fill")
                    .foregroundStyle(.blue)
                Spacer()
                Text(elapsedText)
                    .font(.title3.monospacedDigit().weight(.semibold))
            }
            HStack {
                Text("通道").foregroundStyle(.secondary)
                Spacer()
                Text(order.channel.label)
            }
            if order.preDeductYuan > 0 {
                HStack {
                    Text("预扣").foregroundStyle(.secondary)
                    Spacer()
                    Text(MoneyFormat.withSymbol(order.preDeductYuan)).monospacedDigit()
                }
            }
            Button(role: .destructive) {
                confirmStop = true
            } label: {
                HStack {
                    Spacer()
                    if service.isBusy { ProgressView() }
                    Text("关水").fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(service.isBusy)
        }
    }

    private var elapsedText: String {
        let s = service.elapsedSeconds
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    private var devicesSection: some View {
        Section("我的设备") {
            if service.devices.isEmpty {
                Text("还没有设备，输入设备号或扫描附近水表添加。")
                    .foregroundStyle(.secondary)
            }
            ForEach(service.devices) { device in
                deviceRow(device)
            }
            .onDelete { offsets in
                for index in offsets {
                    service.removeDevice(snCode: service.devices[index].snCode)
                }
            }
            HStack {
                TextField("12 位设备号", text: $newSnCode)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                Button("添加") { addDevice() }
                    .disabled(isWorking || newSnCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func deviceRow(_ device: SavedDevice) -> some View {
        let info = service.deviceInfos[device.snCode]
        let isActive = service.activeOrder?.snCode == device.snCode
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(info?.displayName ?? device.deviceName)
                Text(deviceSubtitle(device, info: info))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isActive {
                Text("使用中").font(.footnote.weight(.semibold)).foregroundStyle(.blue)
            } else {
                Button("开水") { pendingStart = device }
                    .buttonStyle(.borderedProminent)
                    .disabled(service.isBusy || service.isWaterRunning)
            }
        }
    }

    private func deviceSubtitle(_ device: SavedDevice, info: QuzhiDevice?) -> String {
        var parts = [device.primaryChannel.label]
        if let online = info?.isOnline {
            parts.append(online ? "在线" : "离线")
        }
        if let withhold = info?.withholdYuan ?? device.withholdYuan, withhold > 0 {
            parts.append("预扣 \(MoneyFormat.withSymbol(withhold))")
        }
        return parts.joined(separator: " · ")
    }

    private var nearbySection: some View {
        Section("附近水表") {
            if service.scanner.isScanning {
                HStack {
                    ProgressView()
                    Text("正在扫描…").foregroundStyle(.secondary)
                    Spacer()
                    Button("停止") { service.stopScan() }
                }
            } else {
                Button {
                    service.scanNearby()
                } label: {
                    Label("扫描附近设备", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
            ForEach(service.scanner.waterMeters) { found in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.nearbyDisplayName(found))
                        Text(found.parsedSnCode.map { "设备号 \($0) · 信号 \(found.rssi)" } ?? "信号 \(found.rssi)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let sn = found.parsedSnCode,
                       service.devices.contains(where: { $0.snCode == sn }) {
                        Text("已添加").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button("添加") { addNearby(found) }
                            .disabled(isWorking || found.parsedSnCode == nil)
                    }
                }
            }
        }
    }

    private var useCodeSection: some View {
        Section {
            if let code = service.useCode.currentCode {
                HStack {
                    Label("当前洗澡码", systemImage: "number.square")
                    Spacer()
                    Text(code)
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .textSelection(.enabled)
                }
                Toggle("启用洗澡码", isOn: useCodeEnabledBinding)
            } else {
                Text("尚未领取洗澡码").foregroundStyle(.secondary)
            }
            if let candidate = service.useCode.candidateCode,
               let expiresAt = service.useCode.candidateExpiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = UseCodePolicy.candidateRemaining(
                        expiresAt: expiresAt, now: context.date)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("候选码 \(candidate)").monospacedDigit()
                            Text(remaining > 0 ? "\(remaining) 秒内领取有效" : "候选码已过期")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("领取") { claimUseCode() }
                            .buttonStyle(.borderedProminent)
                            .disabled(isWorking || remaining == 0)
                    }
                }
            }
            Button {
                generateUseCode()
            } label: {
                Label("生成候选码", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(isWorking)
            if let remaining = service.useCode.remainingGenerations {
                Text("今日还可生成 \(remaining) 次")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("洗澡码")
        } footer: {
            Text("生成候选码消耗当日额度（每天 20 次），候选码 180 秒内领取有效。打开本页不会自动生成。")
        }
    }

    private var useCodeEnabledBinding: Binding<Bool> {
        Binding(
            get: { service.useCode.isEnabled },
            set: { enabled in
                Task {
                    do { try await service.setUseCodeEnabled(enabled) }
                    catch { errorMessage = error.localizedDescription }
                }
            })
    }

    private var billsSection: some View {
        Section("账单") {
            if service.bills.isEmpty {
                Text("暂无账单").foregroundStyle(.secondary)
            }
            ForEach(service.bills.prefix(20)) { bill in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bill.title)
                        Text(bill.dateText)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("-\(MoneyFormat.withSymbol(bill.amountYuan))")
                        .monospacedDigit()
                }
            }
            NavigationLink {
                QuzhiBillsView()
            } label: {
                Label("按月查看与统计", systemImage: "calendar")
            }
            Button {
                Task {
                    do { _ = try await service.loadRecentBills() }
                    catch { errorMessage = error.localizedDescription }
                }
            } label: {
                Label("刷新账单", systemImage: "arrow.clockwise")
            }
        }
    }

    private var accountSection: some View {
        Section {
            HStack {
                Label(service.displayName.isEmpty ? "趣智校园账号" : service.displayName,
                      systemImage: "person.crop.circle")
                Spacer()
                Text(service.maskedTelephone).foregroundStyle(.secondary)
            }
            Button(role: .destructive) {
                confirmLogout = true
            } label: {
                Text("退出登录")
            }
        }
    }

    // MARK: 动作

    private func run(_ work: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do { try await work() }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func start(_ device: SavedDevice) {
        run { try await service.startWater(device: device) }
    }

    private func stop() {
        run { _ = try await service.stopWater() }
    }

    private func addDevice() {
        let input = newSnCode
        run {
            _ = try await service.addDevice(snCodeOrQRCode: input)
            newSnCode = ""
        }
    }

    private func addNearby(_ found: DiscoveredPeripheral) {
        run { _ = try await service.addNearbyDevice(found) }
    }

    private func generateUseCode() {
        run { _ = try await service.generateUseCodeCandidate() }
    }

    private func claimUseCode() {
        run { try await service.claimUseCodeCandidate() }
    }
}
