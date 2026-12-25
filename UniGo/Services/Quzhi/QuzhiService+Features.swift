import Foundation
import UserNotifications

// 趣智校园扩展功能：充值、公告、公共浴室、低余额提醒。
// 接口口径：《趣智校园逆向分析文档》第 7 节清单、8.3 签名、8.5 单位、9.4 流程。
// 金额单位再强调：充值套餐 amount/givenMoney 是元（字符串），
// 钱包余额 accountRealMoney 是厘（模型层已换算成元），账单是元。严禁混用。
// orderInfo / loginCode / 手机号不进日志、不落盘。

extension QuzhiService {

    // MARK: - 充值

    /// 充值套餐列表（amount/givenMoney 单位：元）。
    func fetchRechargePackages() async throws -> [RechargePackage] {
        let data = try await api.get("/settlement/recharge/package/list")
        let resp = try api.decode(FlexibleList<RechargePackage>.self,
                                  from: data, path: "rechargePackages")
        return (resp.data?.items ?? [])
            .filter { $0.normalizedAmount != nil }
            .sorted { ($0.amountYuan ?? 0) < ($1.amountYuan ?? 0) }
    }

    /// 当前项目开通的支付方式代码（payWay 拆段，如 ["1"] / ["1","2"]）。
    /// 代码本身非敏感，UI 展示供真机校准 1=微信推定。
    func fetchRechargePayWays() async throws -> [String] {
        let data = try await api.get("/settlement/recharge/pay/mode")
        let resp = try api.decode(PayModeData.self, from: data, path: "rechargePayMode")
        return RechargePolicy.payWayTokens(resp.data?.payWay)
    }

    /// 当前项目是否开通支付宝充值（payWay 含 "2"）。
    func fetchAlipayRechargeAllowed() async throws -> Bool {
        try await fetchRechargePayWays().contains(RechargePolicy.alipayPayWay)
    }

    /// 支付宝充值下单，返回已校验的 App Pay orderInfo。
    /// 真实花钱操作：调用方（UI）必须先二次确认金额。
    /// 下单前复查 payWay；签名四字段见文档 8.3，rechargeMoney 先规整（元）。
    func createAlipayRecharge(amountText: String) async throws -> String {
        guard let session else { throw QuzhiError.notLoggedIn }
        guard let amount = RechargePolicy.normalizeAmount(amountText) else {
            throw QuzhiError.invalidInput("充值金额须在 0.01~10000 元之间，最多两位小数")
        }
        guard try await fetchAlipayRechargeAllowed() else {
            throw QuzhiError.business(code: -1, message: "当前项目未开通支付宝充值")
        }
        let signature = RechargeSign.signature(
            loginCode: session.loginCode,
            payWay: RechargePolicy.alipayPayWay,
            rechargeMoney: amount,
            telPhone: session.telephone)
        let data = try await api.post("/settlement/alipay/recharge/balance", form: [
            "payWay": RechargePolicy.alipayPayWay,
            "rechargeMoney": amount,
            "signature": signature,
        ])
        let resp = try api.decode(AlipayOrderData.self, from: data, path: "alipayRecharge")
        let orderInfo = resp.data?.orderInfo?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard RechargePolicy.isAlipayOrderInfo(orderInfo), let orderInfo else {
            // 返回网页支付链接或空串：不跳转，避免把用户送去错误页面。
            throw QuzhiError.transport("下单返回的不是支付宝 App 订单，请稍后重试")
        }
        QuzhiLog.info("趣智充值下单成功（金额元 \(amount)）")
        return orderInfo
    }

    // MARK: - 公告消息

    /// 公告/消息列表。空列表返回 []，UI 走空态。
    func fetchPushMessages() async throws -> [QuzhiPushMessage] {
        let data = try await api.get("/project/push/list")
        let resp = try api.decode(FlexibleList<QuzhiPushMessage>.self,
                                  from: data, path: "pushList")
        return (resp.data?.items ?? [])
            .filter { !$0.titleText.isEmpty || !$0.contentText.isEmpty }
            .sorted { $0.timeText > $1.timeText }
    }

    // MARK: - 公共浴室排队/空闲（未实测，优雅降级）

    /// 公共浴室列表 + 排队状态。
    /// areaId 来源文档未给：先不带 areaId 查区域列表，
    /// 返回区域则逐个带 areaId 查浴室，返回浴室则直接用；
    /// 再逐个查 rank 合并空闲/排队。任一步查不到就降级，
    /// 最终无数据返回 []（UI 显示「暂无浴室数据」），不抛错崩溃；
    /// 仅未登录/会话过期照常抛出，UI 引导重新登录。
    func fetchBathrooms() async throws -> [QuzhiBathroom] {
        do {
            let top = try await fetchBathArea(areaId: nil)
            var bathrooms: [QuzhiBathroom] = []
            for item in top.prefix(20) {
                if let children = item.children, !children.isEmpty {
                    bathrooms += children.map { child in
                        var merged = child
                        if merged.areaName == nil { merged.areaName = item.areaName ?? item.name }
                        return merged
                    }
                } else if item.resolvedBathroomId != nil {
                    bathrooms.append(item)
                } else if let areaId = item.resolvedAreaId {
                    let nested = (try? await fetchBathArea(areaId: areaId)) ?? []
                    for sub in nested {
                        if let children = sub.children, !children.isEmpty {
                            bathrooms += children
                        } else if sub.resolvedBathroomId != nil {
                            var merged = sub
                            if merged.areaName == nil {
                                merged.areaName = item.areaName ?? item.name
                            }
                            bathrooms.append(merged)
                        }
                    }
                }
            }
            // 去重（同一浴室可能在多个区域下重复出现）。
            var seen = Set<String>()
            bathrooms = bathrooms.filter { seen.insert($0.id).inserted }
            // 逐个补排队/空闲，查不到保留列表项本身。
            var result: [QuzhiBathroom] = []
            for var bathroom in bathrooms.prefix(20) {
                if let bathroomId = bathroom.resolvedBathroomId,
                   let rank = try? await fetchBathRank(bathroomId: bathroomId) {
                    if bathroom.free == nil, let free = rank.free {
                        bathroom.freeCount = FlexibleText(String(free))
                    }
                    if bathroom.total == nil, let total = rank.total {
                        bathroom.totalCount = FlexibleText(String(total))
                    }
                    if bathroom.queue == nil, let queue = rank.queue {
                        bathroom.queueCount = FlexibleText(String(queue))
                    }
                    if bathroom.myRankValue == nil, let myRank = rank.myRankValue {
                        bathroom.myRank = FlexibleText(String(myRank))
                    }
                }
                result.append(bathroom)
            }
            return result
        } catch let error as QuzhiError {
            if case .sessionExpired = error { throw error }
            if case .notLoggedIn = error { throw error }
            QuzhiLog.warn("浴室数据查询失败，降级为空")
            return []
        }
    }

    private func fetchBathArea(areaId: String?) async throws -> [QuzhiBathroom] {
        var query: [String: String] = [:]
        if let areaId { query["areaId"] = areaId }
        let data = try await api.get("/device/bath/list/area", query: query)
        let resp = try api.decode(FlexibleList<QuzhiBathroom>.self,
                                  from: data, path: "bathAreaList")
        return resp.data?.items ?? []
    }

    private func fetchBathRank(bathroomId: String) async throws -> BathRankData {
        let data = try await api.get("/device/reservation/bath/rank", query: [
            "bathroomId": bathroomId,
            "myRankFlag": "1",
        ])
        let resp = try api.decode(BathRankData.self, from: data, path: "bathRank")
        guard let rank = resp.data else {
            throw QuzhiError.transport("排队数据暂不可用")
        }
        return rank
    }

    // MARK: - 低余额提醒

    private static var lowBalanceThresholdKey: String { "quzhi.lowBalanceThresholdYuan" }
    private static var lowBalanceNotifiedDayKey: String { "quzhi.lowBalanceNotifiedDay" }

    /// 低余额提醒阈值（元，默认 5）。非敏感，存 UserDefaults。
    var lowBalanceThresholdYuan: Double {
        let stored = UserDefaults.standard.double(forKey: Self.lowBalanceThresholdKey)
        return stored > 0 ? stored : LowBalancePolicy.defaultThresholdYuan
    }

    func setLowBalanceThreshold(_ yuan: Double) {
        guard yuan > 0, yuan.isFinite else { return }
        UserDefaults.standard.set(yuan, forKey: Self.lowBalanceThresholdKey)
        objectWillChange.send()
        // 阈值变了立刻按当前余额重判一次。
        if let balanceYuan { checkLowBalance(balanceYuan: balanceYuan) }
    }

    /// 钱包余额刷新后调用（balanceYuan 单位：元，厘已换算）。
    /// 低于阈值发本地通知，同一天只提醒一次，余额回升后重置。
    /// 通知授权复用「我的」页入口：未授权时不发、也不记已提醒，
    /// 用户开启通知后下次刷新仍会提醒。
    func checkLowBalance(balanceYuan: Double) {
        let defaults = UserDefaults.standard
        let today = Self.dayString(Date())
        let lastDay = defaults.string(forKey: Self.lowBalanceNotifiedDayKey)
        switch LowBalancePolicy.decide(
            balanceYuan: balanceYuan,
            thresholdYuan: lowBalanceThresholdYuan,
            lastNotifiedDay: lastDay, today: today) {
        case .reset:
            defaults.removeObject(forKey: Self.lowBalanceNotifiedDayKey)
        case .none:
            break
        case .notify:
            let threshold = lowBalanceThresholdYuan
            Task { @MainActor in
                let center = UNUserNotificationCenter.current()
                let settings = await center.notificationSettings()
                guard settings.authorizationStatus == .authorized
                        || settings.authorizationStatus == .provisional
                        || settings.authorizationStatus == .ephemeral
                else { return }
                // 异步期间余额可能已回升，发送前复核。
                guard let current = self.balanceYuan,
                      current < threshold else { return }
                let content = UNMutableNotificationContent()
                content.title = "趣智钱包余额不足"
                content.body = "当前余额 \(MoneyFormat.withSymbol(current))，"
                    + "低于提醒阈值 \(MoneyFormat.withSymbol(threshold))，请及时充值。"
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: "quzhi.lowBalance",
                    content: content, trigger: nil)
                do {
                    try await center.add(request)
                    defaults.set(today, forKey: Self.lowBalanceNotifiedDayKey)
                } catch {
                    QuzhiLog.warn("低余额通知发送失败")
                }
            }
        }
    }

    private static func dayString(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }
}
