import Foundation

// 会话与本地记录存储。会话五件套进 Keychain（AfterFirstUnlock，
// 后台/小组件可读）；记住密码 WhenUnlockedThisDeviceOnly；
// 订单恢复态、常用设备、待对账是非敏感记录，进 UserDefaults。
// 模型借鉴 LinYu iOS（MIT）的 Session / SavedCredential / ActiveOrderStore。

enum QuzhiSessionStore {
    private static let displayNameKey = "quzhi.displayName"
    private static let rememberedPhoneKey = "quzhi.rememberedPhone"
    private static let rememberedPasswordKey = "quzhi.rememberedPassword"

    static func load() -> QuzhiSession? {
        guard let loginCode = KeychainStore.get(CredentialKey.quzhiLoginCode),
              let userId = KeychainStore.get(CredentialKey.quzhiUserId),
              let accountId = KeychainStore.get(CredentialKey.quzhiAccountId),
              let projectId = KeychainStore.get(CredentialKey.quzhiProjectId),
              let telephone = KeychainStore.get(CredentialKey.quzhiTelephone)
        else { return nil }
        let session = QuzhiSession(
            loginCode: loginCode, userId: userId, accountId: accountId,
            projectId: projectId, telephone: telephone,
            displayName: KeychainStore.get(displayNameKey) ?? "")
        return session.isValid ? session : nil
    }

    static func save(_ session: QuzhiSession) {
        KeychainStore.set(session.loginCode, forKey: CredentialKey.quzhiLoginCode)
        KeychainStore.set(session.userId, forKey: CredentialKey.quzhiUserId)
        KeychainStore.set(session.accountId, forKey: CredentialKey.quzhiAccountId)
        KeychainStore.set(session.projectId, forKey: CredentialKey.quzhiProjectId)
        KeychainStore.set(session.telephone, forKey: CredentialKey.quzhiTelephone)
        KeychainStore.set(session.displayName, forKey: displayNameKey)
    }

    static func clear() {
        for key in [CredentialKey.quzhiLoginCode, CredentialKey.quzhiUserId,
                    CredentialKey.quzhiAccountId, CredentialKey.quzhiProjectId,
                    CredentialKey.quzhiTelephone, displayNameKey] {
            KeychainStore.delete(key)
        }
    }

    // MARK: 记住密码（与会话分离，退出登录后仍可回填）

    static func rememberedCredential() -> (phone: String, password: String)? {
        guard let phone = KeychainStore.get(rememberedPhoneKey),
              let password = KeychainStore.get(rememberedPasswordKey),
              phone.count == 11, !password.isEmpty
        else { return nil }
        return (phone, password)
    }

    static func saveRemembered(phone: String, password: String) {
        KeychainStore.set(phone, forKey: rememberedPhoneKey,
                          accessibility: .whenUnlockedThisDeviceOnly)
        KeychainStore.set(password, forKey: rememberedPasswordKey,
                          accessibility: .whenUnlockedThisDeviceOnly)
    }

    static func clearRemembered() {
        KeychainStore.delete(rememberedPhoneKey)
        KeychainStore.delete(rememberedPasswordKey)
    }
}

/// UserDefaults JSON 记录的通用读写（带锁，避免并发整份覆盖）。
enum QuzhiRecordStore {
    private static let lock = NSLock()

    static func read<T: Decodable>(_ type: T.Type, key: String) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write<T: Encodable>(_ value: T, key: String) {
        lock.lock(); defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func remove(key: String) {
        lock.lock(); defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key)
    }
}

enum SavedDeviceStore {
    private static let key = "quzhi.savedDevices"

    static func all() -> [SavedDevice] {
        (QuzhiRecordStore.read([SavedDevice].self, key: key) ?? [])
            .sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    static func upsert(_ device: SavedDevice) {
        var list = all().filter { $0.snCode != device.snCode }
        list.append(device)
        QuzhiRecordStore.write(list, key: key)
    }

    static func remove(snCode: String) {
        QuzhiRecordStore.write(all().filter { $0.snCode != snCode }, key: key)
    }

    static func clear() { QuzhiRecordStore.remove(key: key) }
}

enum ActiveOrderStore {
    private static let key = "quzhi.activeOrder"

    static func load() -> ActiveWaterOrder? {
        QuzhiRecordStore.read(ActiveWaterOrder.self, key: key)
    }

    static func save(_ order: ActiveWaterOrder) {
        QuzhiRecordStore.write(order, key: key)
    }

    static func clear() { QuzhiRecordStore.remove(key: key) }
}

enum PendingSettlementStore {
    private static let key = "quzhi.pendingSettlements"

    static func all() -> [PendingSettlement] {
        QuzhiRecordStore.read([PendingSettlement].self, key: key) ?? []
    }

    static func record(_ item: PendingSettlement) {
        var list = all().filter { !$0.isSameOrder(as: item) }
        list.append(item)
        QuzhiRecordStore.write(list, key: key)
    }

    static func clear(_ item: PendingSettlement) {
        QuzhiRecordStore.write(all().filter { !$0.isSameOrder(as: item) }, key: key)
    }

    static func clearAll() { QuzhiRecordStore.remove(key: key) }
}

/// 蓝牙会话恢复字段（protocolType/randomNumber/consumeDate），
/// 不含凭证与费率包。借鉴 LinYu BleRecoveryStore。
struct BleRecoveryRecord: Codable, Equatable {
    var ownerKey: String
    var snCode: String
    var orderNo: String
    var startedAt: Date
    var protocolType: String
    var randomNumber: String
    var consumeDate: String
}

enum BleRecoveryStore {
    private static let key = "quzhi.bleRecovery"

    static func save(_ record: BleRecoveryRecord) {
        QuzhiRecordStore.write(record, key: key)
    }

    static func load(snCode: String) -> BleRecoveryRecord? {
        guard let record = QuzhiRecordStore.read(BleRecoveryRecord.self, key: key),
              record.snCode == snCode
        else { return nil }
        return record
    }

    static func clear() { QuzhiRecordStore.remove(key: key) }
}
