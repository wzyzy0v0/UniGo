import Foundation
import WebKit

/// 门户会话 Cookie 的持久化与复用。
///
/// 取舍说明：
/// - WKWebView 使用 WKWebsiteDataStore.default()（持久化），官方 CAS
///   页的登录态在 App 重启后仍在，会话未过期时重开登录页可直接跳过。
/// - 同时把 *.just.edu.cn 的 Cookie 提取一份存 Keychain，供原生
///   URLSession 请求教务接口时注入；WebView 的数据存储无法被
///   URLSession 直接读取，所以需要这份副本。副本只含会话 Cookie，
///   不含密码；退出登录时两处一并清除。
/// - 原生请求成功后会把 URLSession 里刷新的 Cookie 回写 Keychain，
///   让教务子系统的 JSESSIONID 等会话随使用续期。
enum PortalSessionStore {

    /// 可序列化的一条 Cookie（Keychain 里存 JSON 数组）。
    struct StoredCookie: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expiresAt: TimeInterval?
        var isSecure: Bool
        var isHTTPOnly: Bool

        init(_ cookie: HTTPCookie) {
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            path = cookie.path
            // 会话 Cookie 无过期时间，WebKit 重启即丢；保存时给 30 天
            // 有效期，恢复注入后登录态可跨重启保留（服务端失效仍以
            // 服务端判定为准，过期自动重新登录）。
            expiresAt = cookie.expiresDate?.timeIntervalSince1970
                ?? Date().addingTimeInterval(30 * 24 * 3600).timeIntervalSince1970
            isSecure = cookie.isSecure
            isHTTPOnly = cookie.isHTTPOnly
        }

        var httpCookie: HTTPCookie? {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: path.isEmpty ? "/" : path,
            ]
            if let expiresAt {
                properties[.expires] = Date(timeIntervalSince1970: expiresAt)
            }
            if isSecure { properties[.secure] = "TRUE" }
            return HTTPCookie(properties: properties)
        }

        var isExpired: Bool {
            guard let expiresAt else { return false }
            return Date(timeIntervalSince1970: expiresAt) <= Date()
        }
    }

    // MARK: - Keychain 副本

    static var hasSession: Bool {
        !loadCookies().isEmpty
    }

    static func loadCookies() -> [StoredCookie] {
        guard let raw = KeychainStore.get(CredentialKey.portalSessionCookies),
              let data = raw.data(using: .utf8),
              let cookies = try? JSONDecoder().decode([StoredCookie].self, from: data)
        else { return [] }
        return cookies.filter { !$0.isExpired && isSchoolDomain($0.domain) }
    }

    @discardableResult
    static func save(cookies: [HTTPCookie]) -> Bool {
        let stored = cookies
            .filter { isSchoolDomain($0.domain) }
            .map(StoredCookie.init)
            .filter { !$0.isExpired }
        guard !stored.isEmpty,
              let data = try? JSONEncoder().encode(stored),
              let raw = String(data: data, encoding: .utf8)
        else { return false }
        return KeychainStore.set(raw, forKey: CredentialKey.portalSessionCookies)
    }

    /// 把原生请求后刷新到的 Cookie 合并回 Keychain（同名同域同路径覆盖）。
    static func merge(cookies: [HTTPCookie]) {
        var merged = loadCookies()
        for cookie in cookies where isSchoolDomain(cookie.domain) {
            merged.removeAll {
                $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
            }
            let stored = StoredCookie(cookie)
            if !stored.isExpired { merged.append(stored) }
        }
        guard let data = try? JSONEncoder().encode(merged),
              let raw = String(data: data, encoding: .utf8)
        else { return }
        KeychainStore.set(raw, forKey: CredentialKey.portalSessionCookies)
    }

    static func clearKeychainCookies() {
        KeychainStore.delete(CredentialKey.portalSessionCookies)
    }

    // MARK: - WebView 数据存储

    /// WebView 当前全部 Cookie（用经典 completion API 包一层，
    /// 不依赖 async 桥接的生成命名）。
    @MainActor
    static func webViewCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    /// 从持久化 WKWebsiteDataStore 提取学校域名的 Cookie 并存入 Keychain。
    /// 返回提取到的条数；0 表示尚未建立任何会话。
    @MainActor
    static func harvestFromWebView() async -> Int {
        let school = await webViewCookies().filter { isSchoolDomain($0.domain) }
        if !school.isEmpty { save(cookies: school) }
        return school.count
    }

    /// 打开容器前把 Keychain 副本恢复注入 WebView 数据存储：
    /// 会话 Cookie 在 WebKit 持久存储里重启即失，靠这份副本续上。
    @MainActor
    static func restoreToWebView() async {
        let cookieStore = WKWebsiteDataStore.default().httpCookieStore
        for stored in loadCookies() {
            guard let cookie = stored.httpCookie else { continue }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                cookieStore.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    /// 清除 WebView 中学校域名的 Cookie 与网站数据（退出登录时调用）。
    /// 只清 just.edu.cn 相关记录，不动其他站点。
    @MainActor
    static func clearWebViewData() async {
        let dataStore = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records: [WKWebsiteDataRecord] = await withCheckedContinuation { continuation in
            dataStore.fetchDataRecords(ofTypes: types) { records in
                continuation.resume(returning: records)
            }
        }
        let schoolRecords = records.filter { isSchoolDomain($0.displayName) }
        if !schoolRecords.isEmpty {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                dataStore.removeData(ofTypes: types, for: schoolRecords) {
                    continuation.resume()
                }
            }
        }
        // dataRecords 的 displayName 可能只含注册域，再按 Cookie 逐条兜底清一遍。
        let cookieStore = dataStore.httpCookieStore
        for cookie in await webViewCookies() where isSchoolDomain(cookie.domain) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                cookieStore.delete(cookie) { continuation.resume() }
            }
        }
    }

    // MARK: - 域名判断

    /// 只认学校域名，避免把第三方 Cookie 存进 Keychain 或带到教务请求。
    static func isSchoolDomain(_ domain: String) -> Bool {
        let host = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host == "just.edu.cn" || host.hasSuffix(".just.edu.cn")
    }

    /// Cookie 是否应发往目标主机（按 RFC 6265 的域匹配简化实现）。
    static func cookie(_ cookie: StoredCookie, matchesHost host: String) -> Bool {
        let domain = cookie.domain.lowercased()
        let target = host.lowercased()
        if domain.hasPrefix(".") {
            let suffix = String(domain.dropFirst())
            return target == suffix || target.hasSuffix("." + suffix)
        }
        return target == domain
    }
}
