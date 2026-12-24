import Foundation

// 云端（4G）开阀/关阀。移植自 LinYu iOS（MIT）的 CloudShower，
// 去掉多项目隔离层。开阀路径用 LinYu 实测的
// /order/tcpDevice/downRate/rateOrder（逆向文档记的 /order/ali/ 前缀
// 为支付宝渠道标记，两条疑为别名，未真机验证，见交付报告）。

enum CloudShower {
    enum OpenOutcome {
        case opened(orderNo: String, consumeDate: String, autoDisCon: Int, preDeduct: Double?)
        case resumed(orderNo: String, preDeduct: Double?)
        case inUseByOthers
        case deviceOffline // 306，上层兜底蓝牙
        case rejected(String)
        case failed(String)
        case unconfirmed(String)
    }

    static func open(api: QuzhiApiClient, snCode: String) async -> OpenOutcome {
        guard !snCode.isEmpty else { return .failed("设备信息不完整") }

        // ① 已有自己的订单直接恢复，不重复下发。
        do {
            let using = try await queryUsing(api: api, snCode: snCode)
            if using.deviceInUse == true {
                guard let orderNo = using.ownedOrderNo(snCode: snCode) else {
                    return .inUseByOthers
                }
                return .resumed(orderNo: orderNo, preDeduct: using.data?.preDeductMoney?.value)
            }
            guard using.deviceInUse == false else {
                return .failed(using.displayMessage ?? "查询设备状态失败，请重试")
            }
        } catch let error as QuzhiError {
            return .failed(error.errorDescription ?? "查询设备状态失败")
        } catch {
            return .failed("查询设备状态失败，请重试")
        }

        // ② 下发开阀。必须 decodeShell：306 是正常语义分支。
        let rateResp: QuzhiResponse<DownRateData>
        do {
            let data = try await api.post("/order/tcpDevice/downRate/rateOrder",
                                          form: ["xfModel": "0", "snCode": snCode,
                                                 "orderAuthCode": ""])
            rateResp = try api.decodeShell(DownRateData.self, from: data, path: "downRate")
        } catch let error as QuzhiError {
            if case .sessionExpired = error { return .failed("登录已失效，请重新登录") }
            return .failed(error.errorDescription ?? "开阀请求失败")
        } catch {
            return .failed("开阀请求失败")
        }
        guard rateResp.isSuccess else {
            if rateResp.errorCode == QuzhiShell.deviceOfflineCode { return .deviceOffline }
            return .rejected(rateResp.displayMessage ?? "开始失败")
        }

        // ③ 轮询确认（约 12 秒预算）。
        var autoDisCon = rateResp.data?.autoDisConTime ?? 0
        var confirmedOrderNo = rateResp.data?.orderNo ?? ""
        let consumeDate = rateResp.data?.consumeDate ?? ""
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return .unconfirmed("开启结果未确认，请检查是否出水") }
            guard let r = try? await downRateResult(api: api, snCode: snCode) else { continue }
            if r.isSuccess, let d = r.data, d.looksOpened,
               d.snCode?.isEmpty != false || d.snCode?.caseInsensitiveCompare(snCode) == .orderedSame {
                if let no = d.orderNo, !no.isEmpty { confirmedOrderNo = no }
                if let t = d.autoDisConTime, t > 0 { autoDisCon = t }
                return .opened(orderNo: confirmedOrderNo, consumeDate: consumeDate,
                               autoDisCon: autoDisCon, preDeduct: rateResp.data?.preDeductYuan)
            }
        }
        // 兜底：查进行中订单确认。
        if let using = try? await queryUsing(api: api, snCode: snCode),
           using.deviceInUse == true,
           let fallback = using.ownedOrderNo(snCode: snCode) {
            return .opened(orderNo: fallback, consumeDate: consumeDate,
                           autoDisCon: autoDisCon,
                           preDeduct: using.data?.preDeductMoney?.value ?? rateResp.data?.preDeductYuan)
        }
        return .unconfirmed("开启结果未确认，请检查是否出水")
    }

    enum CloseOutcome {
        case closed
        case replaced(ownedByCurrentAccount: Bool)
        case failed(String)
        case unconfirmed(String)
    }

    enum OrderPresence {
        case original(String)
        case idle
        case differentOrder(ownedByCurrentAccount: Bool)
        case unknown

        var ended: CloseOutcome? {
            switch self {
            case .idle: return .closed
            case .differentOrder(let owner): return .replaced(ownedByCurrentAccount: owner)
            case .original, .unknown: return nil
            }
        }
    }

    static func isAlreadyClosedMessage(_ message: String?) -> Bool {
        let text = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return ["已结束", "已关闭", "不存在", "已完成", "未在使用", "无订单", "已结算"]
            .contains { text.contains($0) }
    }

    static func close(api: QuzhiApiClient, snCode: String, orderNo: String) async -> CloseOutcome {
        guard !snCode.isEmpty else { return .failed("设备信息不完整") }
        let initial = await orderPresence(api: api, snCode: snCode, orderNo: orderNo)
        let no: String
        let preCheckWasIdle: Bool
        switch initial {
        case .differentOrder(let owner):
            return .replaced(ownedByCurrentAccount: owner)
        case .idle:
            guard !orderNo.isEmpty else { return .closed }
            no = orderNo
            preCheckWasIdle = true
        case .original(let activeNo):
            no = activeNo
            preCheckWasIdle = false
        case .unknown:
            return .unconfirmed("当前订单未确认，请稍后重试")
        }

        let resp: QuzhiResponse<EmptyData>
        do {
            let data = try await api.post("/order/tcpDevice/closeOrder",
                                          form: ["snCode": snCode, "orderNo": no])
            resp = try api.decodeShell(EmptyData.self, from: data, path: "closeOrder")
        } catch {
            if preCheckWasIdle { return .unconfirmed("关闭结果未确认，设备可能仍在出水") }
            let status = await orderPresence(api: api, snCode: snCode, orderNo: no)
            if let ended = status.ended { return ended }
            return .unconfirmed("关闭结果未确认，设备可能仍在出水")
        }

        if !resp.isSuccess, resp.errorCode != QuzhiShell.alreadyOrderCode,
           resp.displayMessage?.contains("已在") != true {
            if preCheckWasIdle && isAlreadyClosedMessage(resp.displayMessage) {
                return .closed
            }
            return .failed(resp.displayMessage ?? "关闭失败，请重试")
        }

        // 受理后复核原订单已结束（约 9 秒）。
        for attempt in 0...8 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            let status = await orderPresence(api: api, snCode: snCode, orderNo: no)
            if let ended = status.ended { return ended }
        }
        return .unconfirmed("关闭结果未确认，设备可能仍在出水")
    }

    // MARK: - 单接口

    static func queryUsing(api: QuzhiApiClient, snCode: String) async throws -> QuzhiResponse<UsingOrderData> {
        let data = try await api.post("/order/tcpDevice/query/rateOrder/using",
                                      form: ["xfModel": "0", "snCode": snCode])
        return try api.decodeShell(UsingOrderData.self, from: data, path: "queryUsing")
    }

    static func downRateResult(api: QuzhiApiClient, snCode: String) async throws -> QuzhiResponse<DownRateResultData> {
        let data = try await api.post("/order/tcpDevice/query/downRateResult",
                                      form: ["snCode": snCode])
        return try api.decodeShell(DownRateResultData.self, from: data, path: "downRateResult")
    }

    static func orderPresence(api: QuzhiApiClient, snCode: String, orderNo: String) async -> OrderPresence {
        guard let response = try? await queryUsing(api: api, snCode: snCode),
              let occupied = response.deviceInUse else { return .unknown }
        if let responseSN = response.data?.snCode, !responseSN.isEmpty,
           responseSN.caseInsensitiveCompare(snCode) != .orderedSame { return .unknown }
        if !occupied { return .idle }
        if response.data?.isOwner == false { return .differentOrder(ownedByCurrentAccount: false) }
        guard let active = response.ownedOrderNo(snCode: snCode) else { return .unknown }
        if !orderNo.isEmpty && active != orderNo {
            return .differentOrder(ownedByCurrentAccount: true)
        }
        return .original(active)
    }
}
