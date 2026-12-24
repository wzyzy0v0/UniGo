import Foundation

/// 数据源服务的统一错误类型。
enum ServiceError: LocalizedError {
    /// 接口尚未接入（占位实现）
    case notImplemented(String)
    /// 未登录或登录失效，需要重新走官方登录流程
    case notLoggedIn
    /// 网络或解码失败
    case transport(String)
    /// 服务端业务错误
    case business(code: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .notImplemented(let what):
            return "\(what)尚未接入"
        case .notLoggedIn:
            return "未登录或登录已失效，请重新登录"
        case .transport(let detail):
            // 保留具体原因（域名、状态码等），只报「网络失败」无法定位。
            return detail.isEmpty ? "网络连接失败，请检查网络" : detail
        case .business(_, let message):
            return message
        }
    }
}
