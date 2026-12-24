import AppIntents
import Foundation

/// 快捷指令：查下一节课、查校园卡余额等。
/// 当前为占位，数据接入后返回真实结果。
struct NextCourseIntent: AppIntent {
    static var title: LocalizedStringResource = "下一节课"
    static var description = IntentDescription("查看下一节课的名称与时间")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "课表尚未接入，登录信息门户后可用")
    }
}

struct EcardBalanceIntent: AppIntent {
    static var title: LocalizedStringResource = "校园卡余额"
    static var description = IntentDescription("查看科港 ecard 校园卡余额")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "校园卡尚未接入，登录科港 ecard 后可用")
    }
}

struct UniGoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NextCourseIntent(),
            phrases: ["用 \(.applicationName) 查下一节课"],
            shortTitle: "下一节课",
            systemImageName: "calendar"
        )
        AppShortcut(
            intent: EcardBalanceIntent(),
            phrases: ["用 \(.applicationName) 查校园卡余额"],
            shortTitle: "校园卡余额",
            systemImageName: "creditcard"
        )
    }
}
