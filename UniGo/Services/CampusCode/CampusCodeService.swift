import Foundation
import Network
import UserNotifications

/// 校园码（离线版）服务：只做门禁刷码一条最小链路。
///
/// 链路：导入本人令牌（2 小时有效）→ 拉三件套密钥
/// （accountinfo 的 privateKey 与学工号、userKeyConfig 的 key、
/// offlineUserKeyMeta 的 encrypted）缓存进 Keychain →
/// 本地 WASM 生成码，断网可用，密钥 14 天刷新一次。
/// 令牌失效只清令牌，不清缓存密钥，码页照常出离线码。
/// 算法文件由使用者自备导入，不随应用分发（见 WasmCodeGenerator）。
@MainActor
final class CampusCodeService: ObservableObject {
    static let shared = CampusCodeService()

    /// 密钥有效期：14 天（与小程序 App 级刷新口径一致）。
    static let keyLifetime: TimeInterval = 14 * 24 * 3600

    @Published private(set) var username: String?
    @Published private(set) var stuempno: String?
    @Published private(set) var keysFetchedAt: Date?
    @Published private(set) var tokenExpiresAt: Date?
    @Published private(set) var hasWasmFile = false
    @Published private(set) var wasmFileSize: Int?
    @Published private(set) var isBusy = false
    @Published var lastError: String?

    private let pathMonitor = NWPathMonitor()
    @Published private(set) var isOnline = true

    private init() {
        reloadState()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.isOnline = path.status == .satisfied
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "unigo.campuscode.path"))
    }

    // MARK: - 状态

    var hasKeys: Bool {
        KeychainStore.get(CredentialKey.campusCodePrivateKey) != nil
            && KeychainStore.get(CredentialKey.campusCodeKey) != nil
            && KeychainStore.get(CredentialKey.campusCodeEncrypted) != nil
            && stuempno != nil
    }

    var keysExpireAt: Date? {
        keysFetchedAt.map { $0.addingTimeInterval(Self.keyLifetime) }
    }

    var keysDaysLeft: Int? {
        guard let expire = keysExpireAt else { return nil }
        return Int(ceil(expire.timeIntervalSinceNow / 86400))
    }

    var keysExpired: Bool {
        guard let expire = keysExpireAt else { return true }
        return expire <= Date()
    }

    var tokenValid: Bool {
        guard KeychainStore.get(CredentialKey.campusCodeToken) != nil,
              let exp = tokenExpiresAt
        else { return false }
        return exp > Date()
    }

    var maskedStuempno: String {
        guard let no = stuempno, no.count > 3 else { return "***" }
        return "***" + String(no.suffix(3))
    }

    func reloadState() {
        username = KeychainStore.get(CredentialKey.campusCodeUsername)
        stuempno = KeychainStore.get(CredentialKey.campusCodeStuempno)
        keysFetchedAt = KeychainStore.get(CredentialKey.campusCodeKeysFetchedAt)
            .flatMap { TimeInterval($0) }
            .map { Date(timeIntervalSince1970: $0) }
        tokenExpiresAt = KeychainStore.get(CredentialKey.campusCodeToken)
            .flatMap { Self.jwtExpiry($0) }
        let size = Self.wasmFileSizeOnDisk()
        hasWasmFile = size != nil
        wasmFileSize = size
    }

    // MARK: - 令牌导入与密钥拉取

    /// 粘贴导入本人令牌并立即拉三件套密钥。
    /// 令牌只进 Keychain；拉取失败不清已有缓存密钥。
    func importTokenAndFetchKeys(_ rawToken: String) async {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.split(separator: ".").count == 3 else {
            lastError = "令牌格式不对，请粘贴完整的本人登录会话令牌"
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let account = try await Self.post(
                path: "/miniprogram/accountinfo", token: token, body: [:])
            guard let privateKey = account["privateKey"] as? String,
                  !privateKey.isEmpty,
                  let no = Self.stringValue(account["stuempno"]), !no.isEmpty
            else {
                throw ServiceError.transport("账户信息缺少出码所需字段，请重新导入令牌")
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMddHHmmss"
            let keyConfig = try await Self.post(
                path: "/miniprogram/userKeyConfig", token: token,
                body: ["systime": formatter.string(from: Date())])
            guard let key = keyConfig["key"] as? String, !key.isEmpty else {
                throw ServiceError.transport("未拿到离线码密钥，请稍后重试")
            }
            let meta = try await Self.post(
                path: "/miniprogram/offlineUserKeyMeta", token: token, body: [:])
            guard let encrypted = meta["encrypted"] as? String,
                  !encrypted.isEmpty
            else {
                throw ServiceError.transport("未拿到离线码材料，请稍后重试")
            }
            // 三件套齐了才落盘，避免半套覆盖旧缓存。
            let access = KeychainStore.Accessibility.whenUnlockedThisDeviceOnly
            KeychainStore.set(token, forKey: CredentialKey.campusCodeToken,
                              accessibility: access)
            KeychainStore.set(privateKey,
                              forKey: CredentialKey.campusCodePrivateKey,
                              accessibility: access)
            KeychainStore.set(key, forKey: CredentialKey.campusCodeKey,
                              accessibility: access)
            KeychainStore.set(encrypted,
                              forKey: CredentialKey.campusCodeEncrypted,
                              accessibility: access)
            KeychainStore.set(no, forKey: CredentialKey.campusCodeStuempno,
                              accessibility: access)
            if let name = account["username"] as? String, !name.isEmpty {
                KeychainStore.set(name,
                                  forKey: CredentialKey.campusCodeUsername,
                                  accessibility: access)
            }
            KeychainStore.set(String(Date().timeIntervalSince1970),
                              forKey: CredentialKey.campusCodeKeysFetchedAt,
                              accessibility: access)
            lastError = nil
            reloadState()
            scheduleExpiryReminder()
            await fetchPhoto(token: token)
        } catch let error as CampusCodeAPIError where error.isTokenInvalid {
            // 令牌失效只清令牌，缓存密钥保留，离线码照常可用。
            KeychainStore.delete(CredentialKey.campusCodeToken)
            lastError = "令牌已失效，请重新导入；已缓存的离线码不受影响"
            reloadState()
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription
                ?? "拉取密钥失败，请检查网络后重试"
        }
    }

    /// 有网且令牌有效时拉新鲜 encrypted 出在线码；失败返回 nil，
    /// 调用方回退缓存 encrypted 出离线码。不做扣款轮询。
    func fetchOnlineEncrypted() async -> String? {
        guard isOnline, tokenValid,
              let token = KeychainStore.get(CredentialKey.campusCodeToken)
        else { return nil }
        do {
            let meta = try await Self.post(
                path: "/miniprogram/onlineUserKeyMeta", token: token, body: [:])
            let encrypted = meta["encrypted"] as? String
            return (encrypted?.isEmpty == false) ? encrypted : nil
        } catch let error as CampusCodeAPIError where error.isTokenInvalid {
            KeychainStore.delete(CredentialKey.campusCodeToken)
            reloadState()
            return nil
        } catch {
            return nil
        }
    }

    /// 证件照：data.photo 可能是图片地址或 base64，存沙盒文件，
    /// 失败不影响出码。
    private func fetchPhoto(token: String) async {
        guard let result = try? await Self.post(
            path: "/miniprogram/getphoto", token: token, body: [:]),
            let photo = result["photo"] as? String, !photo.isEmpty
        else { return }
        let data: Data?
        if photo.hasPrefix("http"), let url = URL(string: photo) {
            data = try? await URLSession.shared.data(from: url).0
        } else {
            let base64 = photo.components(separatedBy: ",").last ?? photo
            data = Data(base64Encoded: base64)
        }
        guard let data, !data.isEmpty else { return }
        try? FileManager.default.createDirectory(
            at: Self.supportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.photoFileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: Self.photoFileURL.path)
    }

    var photoData: Data? {
        try? Data(contentsOf: Self.photoFileURL)
    }

    // MARK: - 算法文件自备导入

    /// 从文件导入使用者自备的算法文件，校验魔数与大小后存沙盒。
    func importWasmFile(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard data.count > 8, data.count < 5 * 1024 * 1024,
                  data.prefix(4) == Data([0x00, 0x61, 0x73, 0x6D])
            else {
                lastError = "文件不是有效的算法文件，请重新选择"
                return
            }
            try FileManager.default.createDirectory(
                at: Self.supportDirectory, withIntermediateDirectories: true)
            try data.write(to: Self.wasmFileURL, options: .atomic)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: Self.wasmFileURL.path)
            lastError = nil
            reloadState()
        } catch {
            lastError = "导入算法文件失败，请重试"
        }
    }

    func removeWasmFile() {
        try? FileManager.default.removeItem(at: Self.wasmFileURL)
        reloadState()
    }

    /// 清除校园码全部本地数据（令牌、密钥、算法文件、证件照）。
    func clearAll() {
        [
            CredentialKey.campusCodeToken,
            CredentialKey.campusCodePrivateKey,
            CredentialKey.campusCodeKey,
            CredentialKey.campusCodeEncrypted,
            CredentialKey.campusCodeStuempno,
            CredentialKey.campusCodeUsername,
            CredentialKey.campusCodeKeysFetchedAt,
        ].forEach { KeychainStore.delete($0) }
        try? FileManager.default.removeItem(at: Self.supportDirectory)
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [Self.reminderId])
        reloadState()
    }

    // MARK: - 到期提醒

    private static let reminderId = "unigo.campuscode.keyExpiry"

    private func scheduleExpiryReminder() {
        guard let expire = keysExpireAt else { return }
        let fireDate = expire.addingTimeInterval(-86400)
        guard fireDate > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = "校园码密钥即将到期"
        content.body = "离线码密钥明天到期，请打开 UniGo 重新导入令牌刷新。"
        content.sound = .default
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: Self.reminderId, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 文件位置

    static var supportDirectory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CampusCode", isDirectory: true)
    }

    static var wasmFileURL: URL {
        supportDirectory.appendingPathComponent("unicore_wasm_bg.wasm")
    }

    static var photoFileURL: URL {
        supportDirectory.appendingPathComponent("photo.bin")
    }

    private static func wasmFileSizeOnDisk() -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(
            atPath: wasmFileURL.path)
        guard let size = attrs?[.size] as? Int, size > 8 else { return nil }
        return size
    }

    // MARK: - 接口

    enum CampusCodeAPIError: Error {
        case tokenInvalid
        case business(String)
        case transport(String)

        var isTokenInvalid: Bool {
            if case .tokenInvalid = self { return true }
            return false
        }
    }

    /// POST JSON，响应外壳 {retcode, retmsg, data}；
    /// accountinfo 有时平铺，兼容两种形态。只返回需要的字典层，
    /// 敏感字段不进日志。
    private static func post(
        path: String, token: String, body: [String: String]
    ) async throws -> [String: Any] {
        guard let url = URL(
            string: "https://ykt.justsit.edu.cn/openservice" + path)
        else { throw CampusCodeAPIError.transport("接口地址无效") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue(token, forHTTPHeaderField: "sw-Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("utf-8", forHTTPHeaderField: "charset")
        request.setValue("1", forHTTPHeaderField: "xweb_xhr")
        request.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                + "(KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36 "
                + "MicroMessenger/7.0.20.1781(0x6700143B) "
                + "WindowsWechat(0x63090a13) XWEB/9115 Flue",
            forHTTPHeaderField: "User-Agent")
        request.setValue(
            "https://servicewechat.com/wx7f2ccbf6c76408c1/6/page-frame.html",
            forHTTPHeaderField: "Referer")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw CampusCodeAPIError.transport("网络连接失败，请检查网络")
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 403 {
            throw CampusCodeAPIError.tokenInvalid
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any]
        else {
            throw CampusCodeAPIError.transport("接口返回无法解析，请稍后重试")
        }
        let retcode = (root["retcode"] as? Int)
            ?? Int(root["retcode"] as? String ?? "")
        if retcode == 8 {
            throw CampusCodeAPIError.tokenInvalid
        }
        guard retcode == 0 else {
            let message = (root["retmsg"] as? String) ?? "接口返回错误"
            throw CampusCodeAPIError.business(message)
        }
        if let nested = root["data"] as? [String: Any] {
            return nested
        }
        return root
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// 解析 JWT exp（只读过期时间，不验签，失效以服务端为准）。
    static func jwtExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let exp = (dict["exp"] as? NSNumber)?.doubleValue
        else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

extension CampusCodeService.CampusCodeAPIError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .tokenInvalid:
            return "令牌已失效，请重新导入"
        case .business(let message), .transport(let message):
            return message
        }
    }
}
