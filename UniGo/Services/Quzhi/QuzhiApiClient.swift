import Foundation
import os

// 趣智校园接口客户端。后端 https://v3-api.china-qzxy.cn，
// GET 走 query，POST 走 application/x-www-form-urlencoded，无全局 sign。
// 鉴权五件套 + telPhone 老拼写随每个已登录请求带上；
// Config-Project / Config-Keys 头缺了部分接口报配置类错误。
// 日志只记方法、路径、状态码、耗时、业务码，永不记请求/响应体。
// 结构借鉴 LinYu iOS（MIT）的 ApiClient。

enum QuzhiLog {
    private static let logger = Logger(subsystem: "com.wzyzy0v0.unigo", category: "quzhi")

    static func info(_ message: String) {
        logger.info("\(LogRedactor.mask(message), privacy: .public)")
    }

    static func warn(_ message: String) {
        logger.warning("\(LogRedactor.mask(message), privacy: .public)")
    }
}

final class QuzhiApiClient {
    static let baseURL = "https://v3-api.china-qzxy.cn"

    private static let configKeys =
        "module_list,advertise_type,question_list,service_phone_list," +
        "banner_list_app,activity_list_app,aliCard_popup_config"

    /// 服务端拦截旧版蓝牙接口的 android 平台参数，仅放行 iOS 高版本；
    /// 签名字段不含 phoneSystem/version，故仅针对蓝牙三接口覆写。
    private static let bleCompatPaths: Set<String> = [
        "/order/downRate/bluetooth/rateOrder",
        "/order/upload/bluetooth/data",
        "/order/upload/bluetooth/fail",
    ]

    /// 当前会话快照（由 QuzhiService 注入，nil = 未登录）。
    var sessionProvider: () -> QuzhiSession? = { nil }
    /// errorCode 8 / HTTP 401 时回调（被挤号处理，保留订单恢复态）。
    var onSessionExpired: () -> Void = {}

    private let urlSession: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        urlSession = URLSession(configuration: cfg)
    }

    // MARK: - 请求

    /// POST form-urlencoded。withAuth 时自动拼鉴权字段（调用方字段优先被覆盖为会话值）。
    func post(_ path: String, form: [String: String] = [:],
              withAuth: Bool = true) async throws -> Data {
        var fields = form
        var session: QuzhiSession?
        if withAuth {
            guard let current = sessionProvider(), current.isValid else {
                throw QuzhiError.notLoggedIn
            }
            session = current
            for (k, v) in current.authFields { fields[k] = v }
            if Self.bleCompatPaths.contains(path) {
                fields["phoneSystem"] = "ios"
                fields["version"] = "6.5.34"
            }
        }
        guard let url = URL(string: Self.baseURL + path) else {
            throw QuzhiError.transport("请求地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8",
                     forHTTPHeaderField: "Content-Type")
        applyCommonHeaders(&req, projectId: session?.projectId)
        req.httpBody = FormEncoding.encode(fields)
        return try await perform(req, path: path, method: "POST", authenticated: withAuth)
    }

    /// GET，自动拼鉴权 query（验证码接口除外，withAuth 传 false）。
    func get(_ path: String, query: [String: String] = [:],
             withAuth: Bool = true) async throws -> Data {
        guard var comps = URLComponents(string: Self.baseURL + path) else {
            throw QuzhiError.transport("请求地址无效")
        }
        var fields = query
        var session: QuzhiSession?
        if withAuth {
            guard let current = sessionProvider(), current.isValid else {
                throw QuzhiError.notLoggedIn
            }
            session = current
            for (k, v) in current.authFields { fields[k] = v }
        }
        comps.queryItems = fields.keys.sorted().map {
            URLQueryItem(name: $0, value: fields[$0])
        }
        guard let url = comps.url else { throw QuzhiError.transport("请求地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        applyCommonHeaders(&req, projectId: session?.projectId)
        return try await perform(req, path: path, method: "GET", authenticated: withAuth)
    }

    private func perform(_ req: URLRequest, path: String, method: String,
                         authenticated: Bool) async throws -> Data {
        let started = Date()
        let data: Data
        let status: Int
        do {
            let (body, resp) = try await urlSession.data(for: req)
            data = body
            status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            QuzhiLog.warn("HTTP FAIL \(method) \(path) (\(ms)ms)")
            throw QuzhiError.transport("网络连接失败，请检查网络")
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let shell = try? JSONDecoder().decode(ShellProbe.self, from: data)
        let codeText = shell?.errorCode.map { "，业务码 \($0)" } ?? ""
        QuzhiLog.info("HTTP \(status) \(method) \(path) (\(ms)ms)\(codeText)")

        if authenticated, shell?.errorCode == QuzhiShell.sessionExpiredCode || status == 401 {
            onSessionExpired()
            throw QuzhiError.sessionExpired
        }
        guard (200..<300).contains(status) else {
            throw QuzhiError.transport("服务暂不可用，请稍后重试")
        }
        return data
    }

    private struct ShellProbe: Decodable {
        let success: Bool?
        let errorCode: Int?
    }

    private func applyCommonHeaders(_ req: inout URLRequest, projectId: String?) {
        guard let projectId, !projectId.isEmpty, projectId != "0" else { return }
        req.setValue(projectId, forHTTPHeaderField: "Config-Project")
        req.setValue(Self.configKeys, forHTTPHeaderField: "Config-Keys")
    }

    // MARK: - 响应解码

    /// 严格解码：非 `success && errorCode == 0` 抛业务错误。
    /// 只适用于「失败就该中断」的接口。
    func decode<T: Decodable>(_ type: T.Type, from data: Data, path: String) throws -> QuzhiResponse<T> {
        let resp = try decodeShell(type, from: data, path: path)
        guard resp.isSuccess else {
            if resp.errorCode == QuzhiShell.useCodeQuotaCode {
                throw QuzhiError.useCodeQuotaExhausted
            }
            throw QuzhiError.business(code: resp.errorCode ?? -1,
                                      message: resp.displayMessage ?? "请求失败")
        }
        return resp
    }

    /// 只解外壳、不因业务失败抛错：306/307/206/209 等业务码是正常流程语义，
    /// 调用方要能看到 errorCode 分支。
    func decodeShell<T: Decodable>(_ type: T.Type, from data: Data, path: String) throws -> QuzhiResponse<T> {
        do {
            return try JSONDecoder().decode(QuzhiResponse<T>.self, from: data)
        } catch {
            QuzhiLog.warn("解析失败 \(path)（响应大小 \(data.count)B）")
            throw QuzhiError.transport("服务响应异常，请重试")
        }
    }
}
