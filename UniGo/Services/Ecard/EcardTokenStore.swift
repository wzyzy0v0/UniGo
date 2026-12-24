import Foundation
import os

/// 科港 ecard 令牌导入与保管。
///
/// 登录只有 wx.login code 换 JWT 一条路，TTL 7200 秒、无 refresh token，
/// UniGo 不做登录：用户粘贴导入 JWT，2 小时窗口内临时查询，
/// 到期或服务端 retcode=8 / HTTP 403 时清除并提示重新导入。
/// 令牌只进 Keychain（WhenUnlockedThisDeviceOnly），不进日志、不进小组件。
enum EcardTokenStore {
    private static let log = Logger(subsystem: "com.wzyzy0v0.unigo", category: "ecard")

    enum ImportError: LocalizedError {
        case empty
        case malformed
        case missingExpiry
        case alreadyExpired
        case keychainFailed

        var errorDescription: String? {
            switch self {
            case .empty:
                return "请先粘贴令牌"
            case .malformed:
                return "令牌格式不对，应为三段式 JWT"
            case .missingExpiry:
                return "令牌里没有过期时间（exp），无法导入"
            case .alreadyExpired:
                return "令牌已过期，请在小程序刷新后重新导入"
            case .keychainFailed:
                return "令牌保存失败，请重试"
            }
        }
    }

    /// 当前令牌；已过期则顺手清除并返回 nil。
    static var currentToken: String? {
        guard let token = KeychainStore.get(CredentialKey.ecardSession) else {
            return nil
        }
        if let expiry = expiryDate(of: token), expiry <= Date() {
            clear()
            return nil
        }
        return token
    }

    /// 当前令牌的过期时间（无令牌或已过期为 nil）。
    static var currentExpiry: Date? {
        guard currentToken != nil,
              let token = KeychainStore.get(CredentialKey.ecardSession)
        else { return nil }
        return expiryDate(of: token)
    }

    static var hasValidToken: Bool { currentToken != nil }

    /// 导入用户粘贴的 JWT：清洗常见粘贴形态，校验结构与 exp 后存 Keychain。
    /// 返回过期时间，供 UI 倒计时。
    @discardableResult
    static func importToken(_ raw: String) throws -> Date {
        let token = sanitized(raw)
        guard !token.isEmpty else { throw ImportError.empty }
        guard let payload = jwtPayload(of: token) else {
            throw ImportError.malformed
        }
        guard let expiry = expiryDate(fromPayload: payload) else {
            throw ImportError.missingExpiry
        }
        guard expiry > Date() else { throw ImportError.alreadyExpired }
        guard KeychainStore.set(
            token,
            forKey: CredentialKey.ecardSession,
            accessibility: .whenUnlockedThisDeviceOnly
        ) else {
            throw ImportError.keychainFailed
        }
        log.info("ecard token imported")
        return expiry
    }

    static func clear() {
        KeychainStore.delete(CredentialKey.ecardSession)
        log.info("ecard token cleared")
    }

    // MARK: - JWT 解析（只读 payload，不验签；有效性以服务端 retcode 为准）

    /// 去掉粘贴时常见的多余部分：空白、引号、请求头名、Bearer 前缀。
    static func sanitized(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["sw-Authorization:", "sw-authorization:", "Authorization:"] {
            if text.lowercased().hasPrefix(prefix.lowercased()) {
                text = String(text.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if text.lowercased().hasPrefix("bearer ") {
            text = String(text.dropFirst("bearer ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        // JWT 本身不含空白，取第一段连续非空白串，容忍粘贴带尾注。
        return text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
    }

    static func expiryDate(of token: String) -> Date? {
        guard let payload = jwtPayload(of: token) else { return nil }
        return expiryDate(fromPayload: payload)
    }

    private static func expiryDate(fromPayload payload: [String: Any]) -> Date? {
        switch payload["exp"] {
        case let value as NSNumber:
            return Date(timeIntervalSince1970: value.doubleValue)
        case let value as String:
            guard let seconds = Double(value) else { return nil }
            return Date(timeIntervalSince1970: seconds)
        default:
            return nil
        }
    }

    private static func jwtPayload(of token: String) -> [String: Any]? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }
        guard let data = base64URLDecoded(String(segments[1])),
              let object = try? JSONSerialization.jsonObject(with: data),
              let payload = object as? [String: Any]
        else { return nil }
        return payload
    }

    private static func base64URLDecoded(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
