import Foundation
import UserNotifications
import WebKit

/// 使用声明与数据告知（与 README「声明」口径一致）。
///
/// 首次启动合理提示并取得同意后再进入（民法典第 496 条格式条款
/// 合理提示、个人信息保护法第 17 条处理前告知）；我的页可重看
/// 并一键清除本地数据。
enum AppNotice {
    static let title = "使用声明"

    static let paragraphs: [String] = [
        "UniGo 是个人开发的非官方开源工具，与江苏科技大学及趣智校园、科港 ecard 等系统运营方无隶属、合作或授权关系；文中出现的学校与系统名称仅用于说明适用对象与数据来源。",
        "本应用仅供你以本人账号查询、操作本人数据。校园码功能需你自备导入算法文件，该文件不随本应用分发；请遵守学校及各系统运营方的使用规则，不得用于获取他人数据、绕过计费或认证、干扰系统正常运行等用途。",
        "账号凭证与课表、余额等数据仅保存在你的设备本地（凭证存于系统钥匙串），不上传至开发者服务器，本应用不含统计与追踪。",
        "本应用按现状提供，不保证接口可用性与数据准确性，重要信息请以官方系统为准；因接口变更、数据延迟等造成的一般损失，开发者不承担责任。本声明不排除法律规定不得排除的责任。",
        "本应用以 AGPL-3.0 许可发布，其中第 15、16 条为无担保与责任限制条款。",
    ]

    private static let consentKey = "app.noticeConsentVersion"
    private static let currentVersion = 2

    static var hasConsented: Bool {
        UserDefaults.standard.integer(forKey: consentKey) >= currentVersion
    }

    static func recordConsent() {
        UserDefaults.standard.set(currentVersion, forKey: consentKey)
    }

    /// 一键清除本地数据：凭证、课表缓存、手动课程、小组件快照、
    /// 网页登录态与待发通知。清除后保留已同意状态，不重复弹窗。
    @MainActor
    static func clearLocalData() async {
        let credentialKeys = [
            CredentialKey.quzhiLoginCode,
            CredentialKey.quzhiUserId,
            CredentialKey.quzhiAccountId,
            CredentialKey.quzhiProjectId,
            CredentialKey.quzhiTelephone,
            CredentialKey.portalSessionCookies,
            "quzhi.displayName",
            "quzhi.rememberedPhone",
            "quzhi.rememberedPassword",
        ]
        credentialKeys.forEach { KeychainStore.delete($0) }
        await CampusCodeService.shared.clearAll()

        ScheduleCache.clear()
        ManualCourseStore.clear()
        WidgetSharedStore.clear()

        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
        }
        UserDefaults(suiteName: WidgetSharedStore.appGroupId)?
            .removePersistentDomain(forName: WidgetSharedStore.appGroupId)
        recordConsent()

        await WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }
}
