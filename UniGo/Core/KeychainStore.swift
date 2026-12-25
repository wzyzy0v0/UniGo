import Foundation
import Security

/// Keychain 凭证存储封装。
///
/// 所有账号凭证（趣智 loginCode、门户会话 Cookie）
/// 只进 Keychain，绝不进 UserDefaults、文件或日志。
/// 借鉴 LinYu iOS（MIT）的 Session / SavedCredential 做法：
/// 会话类凭证用 AfterFirstUnlock（后台与小组件需要读取），
/// 记住密码类用 WhenUnlockedThisDeviceOnly。
enum KeychainStore {
    private static let service = "com.wzyzy0v0.unigo"

    enum Accessibility {
        case afterFirstUnlock
        case whenUnlockedThisDeviceOnly

        var value: CFString {
            switch self {
            case .afterFirstUnlock:
                return kSecAttrAccessibleAfterFirstUnlock
            case .whenUnlockedThisDeviceOnly:
                return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
        }
    }

    @discardableResult
    static func set(
        _ value: String,
        forKey key: String,
        accessibility: Accessibility = .afterFirstUnlock
    ) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query = baseQuery(key)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.value,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            }
        }
        return status == errSecSuccess
    }

    static func get(_ key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(_ key: String) -> Bool {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }
}

/// 凭证键名集中定义，避免散落字符串。
enum CredentialKey {
    // 趣智校园
    static let quzhiLoginCode = "quzhi.loginCode"
    static let quzhiUserId = "quzhi.userId"
    static let quzhiAccountId = "quzhi.accountId"
    static let quzhiProjectId = "quzhi.projectId"
    static let quzhiTelephone = "quzhi.telephone"
    // 信息门户（只存会话 Cookie，不存密码）
    static let portalSessionCookies = "portal.sessionCookies"
    // 校园码（令牌与三件套密钥，WhenUnlockedThisDeviceOnly）
    static let campusCodeToken = "campuscode.token"
    static let campusCodePrivateKey = "campuscode.privateKey"
    static let campusCodeKey = "campuscode.key"
    static let campusCodeEncrypted = "campuscode.encrypted"
    static let campusCodeStuempno = "campuscode.stuempno"
    static let campusCodeUsername = "campuscode.username"
    static let campusCodeKeysFetchedAt = "campuscode.keysFetchedAt"
}
