import Foundation

/// 趣智校园热水服务。
///
/// 接口依据用户提供的《趣智校园逆向分析文档》：
/// 后端 https://v3-api.china-qzxy.cn，鉴权五件套
/// projectId / userId / accountId / loginCode / telephone，
/// loginCode 等价于账号密码，只进 Keychain。
/// 钱包金额单位为厘，账单金额单位为元，严禁混用。
/// 洗澡码打开页面不得自动生成（消耗当日额度）。
///
/// 热水核心（接口客户端、BLE 帧协议、订单结算、灵动岛）
/// 移植自 LinYu iOS（MIT，见 NOTICE），当前为占位协议。
/// 开阀双通道：云端 4G + BLE 蓝牙，按设备 communicationTypeId
/// 自动识别、互为兜底。只操作本人账号与宿舍设备，不绕计费。
protocol QuzhiService {
    var isLoggedIn: Bool { get }
    /// 钱包余额（元）。
    func fetchBalance() async throws -> Decimal
    /// 账单列表。
    func fetchBills() async throws -> [QuzhiBill]
    /// 开阀。涉及真实扣费，接入时先只读验证，最后真机开阀。
    func openValve(deviceId: String) async throws
    /// 关阀并等待结算。
    func closeValve(deviceId: String) async throws
    func logout()
}

struct QuzhiBill: Identifiable, Codable {
    var id: String
    var title: String
    /// 金额（元）
    var amount: Decimal
    var date: Date
}

/// 占位实现：待移植 LinYu 热水核心后接入。
final class QuzhiServicePlaceholder: QuzhiService {
    var isLoggedIn: Bool {
        KeychainStore.get(CredentialKey.quzhiLoginCode) != nil
    }

    func fetchBalance() async throws -> Decimal {
        throw ServiceError.notImplemented("趣智校园余额")
    }

    func fetchBills() async throws -> [QuzhiBill] {
        throw ServiceError.notImplemented("趣智校园账单")
    }

    func openValve(deviceId: String) async throws {
        throw ServiceError.notImplemented("热水开阀")
    }

    func closeValve(deviceId: String) async throws {
        throw ServiceError.notImplemented("热水关阀")
    }

    func logout() {
        for key in [
            CredentialKey.quzhiLoginCode,
            CredentialKey.quzhiUserId,
            CredentialKey.quzhiAccountId,
            CredentialKey.quzhiProjectId,
            CredentialKey.quzhiTelephone,
        ] {
            KeychainStore.delete(key)
        }
    }
}
