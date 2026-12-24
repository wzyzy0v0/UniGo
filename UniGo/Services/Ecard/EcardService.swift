import Foundation

/// 科港 ecard 校园卡服务。
///
/// 张家港校区校园卡与镇江不互通，独立走微信小程序「科港 ecard」。
/// 范围（已定版）：余额/账单只读 + 充值 + 付款码全做，
/// 落地以小程序解包后的接口为准。付款码按支付凭证规格：
/// Face ID 保护、短时有效、切后台自动失效、不落盘、不进日志。
///
/// 当前状态：小程序 appid 与接口未知，待用户在电脑微信打开一次
/// 留下小程序包后解包分析。此处为占位协议。
protocol EcardService {
    var isLoggedIn: Bool { get }
    /// 校园卡余额（元）。
    func fetchBalance() async throws -> Decimal
    /// 消费账单。
    func fetchBills() async throws -> [EcardBill]
    /// 充值。支付通道以解包结果为准，可能需拉起官方支付。
    func recharge(amount: Decimal) async throws
    /// 获取付款码内容（实时向服务器请求，不缓存、不落盘）。
    func fetchPaymentCode() async throws -> String
    func logout()
}

struct EcardBill: Identifiable, Codable {
    var id: String
    var title: String
    /// 金额（元）
    var amount: Decimal
    var date: Date
}

/// 占位实现：待科港 ecard 解包后接入。
final class EcardServicePlaceholder: EcardService {
    var isLoggedIn: Bool {
        KeychainStore.get(CredentialKey.ecardSession) != nil
    }

    func fetchBalance() async throws -> Decimal {
        throw ServiceError.notImplemented("校园卡余额")
    }

    func fetchBills() async throws -> [EcardBill] {
        throw ServiceError.notImplemented("校园卡账单")
    }

    func recharge(amount: Decimal) async throws {
        throw ServiceError.notImplemented("校园卡充值")
    }

    func fetchPaymentCode() async throws -> String {
        throw ServiceError.notImplemented("校园卡付款码")
    }

    func logout() {
        KeychainStore.delete(CredentialKey.ecardSession)
    }
}
