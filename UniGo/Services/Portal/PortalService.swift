import Foundation

/// 信息门户 / 教务服务。
///
/// 登录方式（已定版）：混合登录——App 内打开官方 CAS 页面，
/// 用户自己输入账密并处理验证码；App 只复用登录后的会话 Cookie
/// 原生查询课表等数据，不接触、不保存门户密码。会话过期重新弹官方页。
///
/// 已知线索（待真机验证）：门户 my.just.edu.cn，
/// 统一身份认证 ids2.just.edu.cn/cas/login，教务疑似正方 jwglxt。
/// 张家港与镇江共用同一门户。
protocol PortalService {
    var isLoggedIn: Bool { get }
    /// 拉取指定学期的课表。
    func fetchSchedule(term: String) async throws -> [Course]
    /// 退出登录：清除会话 Cookie。
    func logout()
}

struct Course: Identifiable, Codable {
    var id: String
    var name: String
    var teacher: String
    var location: String
    /// 星期几，1 = 周一 … 7 = 周日
    var weekday: Int
    /// 起止节次
    var startPeriod: Int
    var endPeriod: Int
    /// 上课周次
    var weeks: [Int]
}

/// 占位实现：接口待接（需用户在官方页登录一次后验证会话与教务接口）。
final class PortalServicePlaceholder: PortalService {
    var isLoggedIn: Bool {
        KeychainStore.get(CredentialKey.portalSessionCookies) != nil
    }

    func fetchSchedule(term: String) async throws -> [Course] {
        throw ServiceError.notImplemented("信息门户课表")
    }

    func logout() {
        KeychainStore.delete(CredentialKey.portalSessionCookies)
    }
}
