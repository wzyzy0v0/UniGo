import Foundation

// 订单结算：三态探询 + 零确认 + 账单列表回退。
// 移植自 LinYu iOS（MIT）的 SettlementEngine，去掉多项目隔离。
// 金额：结算接口 consumeMoney 是厘，账单列表 consumeMoney 是元。

enum SettlementEngine {
    /// 查本次消费金额（元）。0 = 确实没花钱，nil = 还没查出来。
    static func settleAmount(api: QuzhiApiClient, order: PendingSettlement,
                             fetchBills: (String) async throws -> [QuzhiBill]) async -> Double? {
        var sawDefiniteZero = false

        if !order.orderNo.isEmpty {
            // ① 快速探测：命中正数立刻收工。
            probe: for attempt in 0..<2 {
                switch await queryConsumeResult(api: api, order: order) {
                case .found(let v):
                    return v
                case .knownZero:
                    sawDefiniteZero = true
                    break probe
                case .unknown:
                    break
                }
                if attempt < 1 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            }
            // ② 零确认：结算完成前 consumeMoney 也是 0，多观察几轮再认，
            // 避免把「还没算完」当「没花钱」。
            if sawDefiniteZero {
                for _ in 0..<2 {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if case .found(let v) = await queryConsumeResult(api: api, order: order) {
                        return v
                    }
                }
            }
        }

        // ③ 回退账单列表匹配（订单号优先，其次设备 + 时间窗）。
        var probe = BillProbe()
        let months = monthsCovering(order)
        for attempt in 0..<3 {
            var bills: [QuzhiBill] = []
            var succeeded = true
            for month in months {
                do {
                    bills += try await fetchBills(month)
                } catch {
                    succeeded = false
                }
            }
            let matched = matchBill(bills, order: order)
            if !succeeded && order.orderNo.isEmpty {
                if matched != nil { probe.sawBill = true }
                probe.lookupFailed = true
            } else {
                probe.observe(matchedAmount: matched?.amountYuan,
                              sawBill: matched != nil, succeeded: succeeded)
            }
            if let amount = probe.amount { return amount }
            if attempt < 2 { try? await Task.sleep(nanoseconds: 1_200_000_000) }
        }
        return probe.resolvedAmount(directZero: sawDefiniteZero)
    }

    private static func queryConsumeResult(api: QuzhiApiClient,
                                           order: PendingSettlement) async -> MoneyProbe {
        do {
            let data = try await api.post("/order/consumeOrder/result/query",
                                          form: ["snCode": order.snCode, "orderNo": order.orderNo])
            return SettlementProbe.probeMoney(String(data: data, encoding: .utf8) ?? "")
        } catch {
            return .unknown
        }
    }

    static func monthsCovering(_ order: PendingSettlement) -> [String] {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM"
        let start = fmt.string(from: order.startedAt)
        let end = fmt.string(from: order.createdAt)
        return start == end ? [end] : [start, end]
    }

    /// 账单匹配：orderNo 精确命中优先；否则同设备且账单时间落在
    /// [开始-5分钟, 结束+5分钟] 窗内取最近一条。账单时间解析失败时
    /// 只认 orderNo，不靠猜。
    static func matchBill(_ bills: [QuzhiBill], order: PendingSettlement) -> QuzhiBill? {
        if !order.orderNo.isEmpty,
           let hit = bills.first(where: { $0.orderNo == order.orderNo }) {
            return hit
        }
        guard !order.snCode.isEmpty else { return nil }
        let windowStart = order.startedAt.addingTimeInterval(-300)
        let windowEnd = order.createdAt.addingTimeInterval(300)
        let candidates = bills.compactMap { bill -> (QuzhiBill, Date)? in
            guard bill.deviceSnCode?.caseInsensitiveCompare(order.snCode) == .orderedSame,
                  let date = parseBillDate(bill.dateText),
                  date >= windowStart, date <= windowEnd
            else { return nil }
            return (bill, date)
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    static func parseBillDate(_ text: String) -> Date? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        for pattern in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            fmt.dateFormat = pattern
            if let date = fmt.date(from: text) { return date }
        }
        return nil
    }
}
