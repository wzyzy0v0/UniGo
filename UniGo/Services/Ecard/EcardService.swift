import Foundation
import os

/// 科港 ecard 校园卡服务（定版：跳转小程序为主 + 令牌导入临时查询）。
///
/// 张家港校区校园卡与镇江不互通，独立走微信小程序「科港 ecard」
/// （AppID wx7f2ccbf6c76408c1，新中新体系，接口 ykt.justsit.edu.cn）。
/// 登录只有 wx.login 换 JWT（TTL 7200 秒、无续期），UniGo 不做登录：
/// 粘贴导入令牌后 2 小时窗口内查余额、账单与服务端付款码，
/// 到期或 retcode=8 / HTTP 403 清除并提示重新导入。
/// 充值不做（支付绑微信支付，独立 App 无通道），
/// 离线付款码不做（WASM 算法未还原）；日常充值、付款走小程序跳转。
///
/// 本类是 EcardView 的状态层：令牌倒计时、余额/账单加载与分页、
/// 付款码 60 秒刷新与消费通知轮询、余额快照写小组件。
/// 付款码按支付凭证规格：Face ID 验证后才请求并显示，
/// 切后台立即失效，不缓存、不落盘、不进日志。
@MainActor
final class EcardStore: ObservableObject {
    private static let log = Logger(subsystem: "com.wzyzy0v0.unigo", category: "ecard")

    // MARK: 令牌状态

    @Published private(set) var tokenExpiry: Date?
    /// 令牌剩余秒数（每秒更新，归零自动清除并提示重导）
    @Published private(set) var tokenRemaining: TimeInterval = 0

    var hasToken: Bool { tokenExpiry != nil }

    // MARK: 账户与账单

    @Published private(set) var account: EcardAccount?
    @Published private(set) var bills: [EcardBill] = []
    @Published private(set) var billTotals: [Int: Decimal] = [:]
    @Published private(set) var billPageNo = 0
    @Published private(set) var billTotalPage = 1
    @Published var billStartDate: Date
    @Published var billEndDate: Date
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    var hasMoreBills: Bool { billPageNo > 0 && billPageNo < billTotalPage }

    // MARK: 付款码（仅内存，切后台失效）

    @Published private(set) var paymentCode: String?
    /// 当前付款码剩余秒数（60 秒刷新周期）
    @Published private(set) var paymentCodeRemaining = 0
    @Published private(set) var paymentNotifyMessage: String?
    @Published private(set) var isPaymentLoading = false

    private let client: EcardAPIClient
    private var countdownTask: Task<Void, Never>?
    private var paymentTask: Task<Void, Never>?

    init(client: EcardAPIClient = EcardAPIClient()) {
        self.client = client
        let calendar = Calendar(identifier: .gregorian)
        self.billEndDate = Date()
        self.billStartDate = calendar.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        refreshTokenState()
    }

    // MARK: - 令牌导入与清除

    /// 导入粘贴的 JWT；成功后立即加载余额与账单。返回是否导入成功。
    @discardableResult
    func importToken(_ raw: String) -> Bool {
        do {
            tokenExpiry = try EcardTokenStore.importToken(raw)
            errorMessage = nil
            startCountdown()
            Task { await reloadAll() }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 手动清除令牌与已加载数据，并清小组件余额快照。
    func clearToken() {
        EcardTokenStore.clear()
        tokenExpiry = nil
        tokenRemaining = 0
        account = nil
        bills = []
        billTotals = [:]
        billPageNo = 0
        billTotalPage = 1
        stopPaymentCode()
        countdownTask?.cancel()
        countdownTask = nil
        writeWidgetSnapshot(balance: nil)
    }

    /// 从 Keychain 恢复令牌状态（页面出现时调用）。
    func refreshTokenState() {
        tokenExpiry = EcardTokenStore.currentExpiry
        if tokenExpiry != nil {
            startCountdown()
        } else {
            tokenRemaining = 0
        }
    }

    private func startCountdown() {
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let expiry = self.tokenExpiry else { return }
                let remaining = expiry.timeIntervalSinceNow
                if remaining <= 0 {
                    self.handleTokenExpired()
                    return
                }
                self.tokenRemaining = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func handleTokenExpired() {
        clearToken()
        errorMessage = "令牌已过期，请在科港 ecard 小程序刷新后重新导入"
    }

    /// 请求层已清令牌（retcode=8 / 403）时同步 UI 状态。
    private func syncAfterAuthFailure() {
        tokenExpiry = nil
        tokenRemaining = 0
        account = nil
        bills = []
        billTotals = [:]
        billPageNo = 0
        billTotalPage = 1
        stopPaymentCode()
        countdownTask?.cancel()
        countdownTask = nil
        writeWidgetSnapshot(balance: nil)
        errorMessage = "登录已失效，请在科港 ecard 小程序刷新后重新导入令牌"
    }

    // MARK: - 余额与账单

    func reloadAll() async {
        guard hasToken else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            account = try await client.fetchAccount()
            writeWidgetSnapshot(balance: account?.balance)
            try await loadBills(pageNo: 1, replace: true)
            errorMessage = nil
        } catch ServiceError.notLoggedIn {
            syncAfterAuthFailure()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadBills() async {
        guard hasToken else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await loadBills(pageNo: 1, replace: true)
            errorMessage = nil
        } catch ServiceError.notLoggedIn {
            syncAfterAuthFailure()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadMoreBills() async {
        guard hasToken, hasMoreBills, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await loadBills(pageNo: billPageNo + 1, replace: false)
        } catch ServiceError.notLoggedIn {
            syncAfterAuthFailure()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadBills(pageNo: Int, replace: Bool) async throws {
        let page = try await client.fetchBills(
            startDate: billStartDate,
            endDate: billEndDate,
            pageNo: pageNo
        )
        bills = replace ? page.bills : bills + page.bills
        billTotals = page.totals
        billPageNo = page.pageNo
        billTotalPage = page.totalPage
    }

    // MARK: - 付款码

    /// Face ID（或设备密码）验证通过后才请求并显示付款码。
    /// 返回是否已进入显示状态。
    func startPaymentCode() async -> Bool {
        guard hasToken else {
            errorMessage = "请先导入令牌"
            return false
        }
        let verified = await EcardBiometricGate.authenticate(
            reason: "验证身份后显示校园卡付款码")
        guard verified else {
            errorMessage = "身份验证未通过，付款码未显示"
            return false
        }
        paymentNotifyMessage = nil
        paymentTask?.cancel()
        paymentTask = Task { [weak self] in
            await self?.paymentLoop()
        }
        return true
    }

    /// 显示中手动换码（已通过本次身份验证，不再重复验证）。
    func refreshPaymentCodeNow() {
        guard paymentCode != nil || isPaymentLoading else { return }
        paymentTask?.cancel()
        paymentTask = Task { [weak self] in
            await self?.paymentLoop()
        }
    }

    /// 立即失效付款码：关页面、切后台、令牌清除时调用。
    func stopPaymentCode() {
        paymentTask?.cancel()
        paymentTask = nil
        paymentCode = nil
        paymentCodeRemaining = 0
        paymentNotifyMessage = nil
        isPaymentLoading = false
    }

    /// 60 秒刷新一轮：取码后每秒轮询消费通知并倒计时，
    /// 到期自动换新码；收到通知文案时提示并立即换码。
    private func paymentLoop() async {
        while !Task.isCancelled {
            isPaymentLoading = true
            let code: String
            do {
                code = try await client.fetchPaymentCode()
            } catch ServiceError.notLoggedIn {
                isPaymentLoading = false
                syncAfterAuthFailure()
                return
            } catch {
                isPaymentLoading = false
                errorMessage = error.localizedDescription
                return
            }
            guard !Task.isCancelled else { return }
            paymentCode = code
            paymentCodeRemaining = 60
            isPaymentLoading = false

            var notified = false
            while !Task.isCancelled, paymentCodeRemaining > 0, !notified {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                paymentCodeRemaining -= 1
                if let notify = try? await client.queryPaymentNotify(code: code),
                   let content = notify.content, !content.isEmpty {
                    paymentNotifyMessage = content
                    notified = true
                }
            }
        }
    }

    // MARK: - 小组件快照（非敏感：只有余额展示值）

    private func writeWidgetSnapshot(balance: Decimal?) {
        var snapshot = WidgetSharedStore.read()
        snapshot.ecardBalance = balance.map { EcardFormat.yuan($0) }
        snapshot.updatedAt = Date()
        WidgetSharedStore.write(snapshot)
        Self.log.info("ecard widget snapshot updated")
    }
}
