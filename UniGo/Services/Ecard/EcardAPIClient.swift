import Foundation
import os

/// 科港 ecard 请求层。
///
/// 依据《科港ecard逆向分析文档》v2.0 第 2、5、7 节：
/// POST JSON 到 https://ykt.justsit.edu.cn/openservice，
/// 必备头 sw-Authorization / xweb_xhr / charset / content-type，
/// 另加小程序 UA 与 Referer，缺失时网关返回 HTTP 403（实测）。
/// 响应外壳 { retcode, retmsg, data }；retcode=8 或 HTTP 403 清令牌，
/// 502/503/504 按网络错误处理。日志只记路径与状态码，
/// 令牌、校园码、privateKey 永不进日志。
struct EcardAPIClient {
    private static let log = Logger(subsystem: "com.wzyzy0v0.unigo", category: "ecard")

    private static let baseURL = "https://ykt.justsit.edu.cn/openservice"
    /// 小程序 UA 全文（逆向文档第 2 节，缺失返回 403）。
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36 "
        + "MicroMessenger/7.0.20.1781(0x6700143B) WindowsWechat(0x63090a13) "
        + "XWEB/9115 Flue"
    /// Referer 中的 AppID 与版本号与样本一致（版本目录 6）。
    private static let referer =
        "https://servicewechat.com/wx7f2ccbf6c76408c1/6/page-frame.html"

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: - 接口

    /// 账户信息：余额/补助（分）、卡状态、有效期。
    /// 响应有时平铺、有时包在 data 里，两种形态都兼容；
    /// 只解需要的字段，privateKey 等敏感字段不读不存。
    func fetchAccount() async throws -> EcardAccount {
        let payload = try await post("/miniprogram/accountinfo", body: [:])
        guard let balance = EcardJSON.yuanFromFen(payload, "balance") else {
            throw ServiceError.transport("accountinfo 缺少 balance")
        }
        return EcardAccount(
            balance: balance,
            subsidyBalance: EcardJSON.yuanFromFen(payload, "subsidybal"),
            cardStatus: EcardJSON.string(payload, "cardstatus"),
            expireDate: EcardJSON.string(payload, "expiredate"),
            name: EcardJSON.string(payload, "name"),
            stuempno: EcardJSON.string(payload, "stuempno")
        )
    }

    /// 证件照（/miniprogram/getphoto，data.photo 为 base64）。
    /// 只在内存持有展示，不落盘、不进日志。
    func fetchPhoto() async throws -> Data? {
        let payload = try await post("/miniprogram/getphoto", body: [:])
        guard var raw = EcardJSON.string(payload, "photo"), !raw.isEmpty else { return nil }
        if let comma = raw.firstIndex(of: ","), raw.hasPrefix("data:") {
            raw = String(raw[raw.index(after: comma)...])
        }
        return Data(base64Encoded: raw)
    }

    /// 账单：金额为元，paytime 为 yyyyMMddHHmmss。
    /// 日期参数格式按 paytime 推定为 yyyyMMdd，页码从 1 起，均待真机核对；
    /// tradetype 不传（全部），其取值语义未实测，不猜。
    func fetchBills(startDate: Date, endDate: Date, pageNo: Int, pageSize: Int = 20)
        async throws -> EcardBillPage
    {
        let payload = try await post("/miniprogram/getbilldata", body: [
            "startdate": Self.dayString(startDate),
            "enddate": Self.dayString(endDate),
            "pageno": pageNo,
            "pagesize": pageSize,
        ])
        let rawList = payload["list"] as? [[String: Any]] ?? []
        let bills = rawList.enumerated().map { index, item in
            EcardBill(
                id: [
                    EcardJSON.string(item, "paytime") ?? "",
                    EcardJSON.string(item, "amount") ?? "",
                    EcardJSON.string(item, "routeinfo") ?? "",
                    "\(pageNo)-\(index)",
                ].joined(separator: "|"),
                title: EcardJSON.string(item, "routeinfo") ?? "校园卡交易",
                amount: EcardJSON.decimal(item, "amount") ?? 0,
                date: EcardJSON.string(item, "paytime").flatMap(Self.parsePaytime),
                tradeType: EcardJSON.int(item, "tradetype")
            )
        }
        var totals: [Int: Decimal] = [:]
        for item in payload["totlist"] as? [[String: Any]] ?? [] {
            if let type = EcardJSON.int(item, "tradetype"),
               let total = EcardJSON.decimal(item, "tot") {
                totals[type] = total
            }
        }
        return EcardBillPage(
            bills: bills,
            pageNo: pageNo,
            totalPage: EcardJSON.int(payload, "totalPage") ?? 1,
            totals: totals
        )
    }

    /// 服务端校园码字符串（/miniprogram/offline，60 秒刷新）。
    /// 码内容只在内存中短时持有，不缓存、不落盘、不进日志。
    /// onlinecode（认证码）与 qrcodeOnecode 的码型选择细节未确认，本版不接。
    func fetchPaymentCode() async throws -> String {
        let payload = try await post("/miniprogram/offline", body: [:])
        guard let code = EcardJSON.string(payload, "qrcode"), !code.isEmpty else {
            throw ServiceError.transport("offline 缺少 qrcode")
        }
        return code
    }

    /// 校园码消费通知轮询（小程序为 1 秒轮询）。
    /// notifyStatus 的取值语义未实测，只透传原文，
    /// 是否已消费以 notifyContent 非空为提示信号，不编造状态码含义。
    func queryPaymentNotify(code: String) async throws -> (status: String?, content: String?) {
        let payload = try await post(
            "/miniprogram/queryQrcodeNotify",
            body: ["qrcode": code]
        )
        return (
            EcardJSON.string(payload, "notifyStatus"),
            EcardJSON.string(payload, "notifyContent")
        )
    }

    // MARK: - 请求与响应外壳

    /// 发 POST 并解外壳，返回业务 payload（data 字典或平铺的顶层字典）。
    private func post(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        guard let token = EcardTokenStore.currentToken else {
            throw ServiceError.notLoggedIn
        }
        guard let url = URL(string: Self.baseURL + path) else {
            throw ServiceError.transport("接口地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "sw-Authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("utf-8", forHTTPHeaderField: "charset")
        request.setValue("1", forHTTPHeaderField: "xweb_xhr")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            Self.log.error("ecard request failed path=\(path, privacy: .public)")
            throw ServiceError.transport("网络连接失败")
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 {
            // 网关拒绝：按文档清令牌，提示重新导入。
            EcardTokenStore.clear()
            Self.log.error("ecard http 403 path=\(path, privacy: .public), token cleared")
            throw ServiceError.notLoggedIn
        }
        if [502, 503, 504].contains(status) || status >= 400 {
            Self.log.error(
                "ecard http \(status, privacy: .public) path=\(path, privacy: .public)")
            throw ServiceError.transport("服务器暂时不可用（HTTP \(status)）")
        }

        guard let object = try? JSONSerialization.jsonObject(with: data),
              let envelope = object as? [String: Any]
        else {
            throw ServiceError.transport("响应格式无法解析")
        }

        // retcode 可能为数字或字符串；缺失时按平铺成功响应处理
        // （accountinfo 平铺形态未实测到 retcode 位置，保守兼容）。
        if let retcode = EcardJSON.int(envelope, "retcode") {
            if retcode == 8 {
                EcardTokenStore.clear()
                Self.log.error("ecard retcode 8 path=\(path, privacy: .public), token cleared")
                throw ServiceError.notLoggedIn
            }
            if retcode != 0 {
                let message = EcardJSON.string(envelope, "retmsg")
                    ?? "校园卡服务返回错误（\(retcode)）"
                Self.log.error(
                    "ecard retcode \(retcode, privacy: .public) path=\(path, privacy: .public)")
                throw ServiceError.business(code: retcode, message: message)
            }
        }

        if let payload = envelope["data"] as? [String: Any] {
            return payload
        }
        return envelope
    }

    // MARK: - 日期

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }

    private static func parsePaytime(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: string)
    }
}
