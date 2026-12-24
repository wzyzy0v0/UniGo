import AppIntents
import Foundation

/// 快捷指令：下一节课、校园卡余额、热水开关。
struct NextCourseIntent: AppIntent {
    static var title: LocalizedStringResource = "下一节课"
    static var description = IntentDescription("查看下一节课的名称与时间")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = WidgetSharedStore.read()
        if let name = snapshot.nextCourseName {
            let time = snapshot.nextCourseTime.map { "，\($0)" } ?? ""
            return .result(dialog: "下一节课是\(name)\(time)")
        }
        return .result(dialog: "暂无下一节课，登录信息门户同步课表后可用")
    }
}

struct EcardBalanceIntent: AppIntent {
    static var title: LocalizedStringResource = "校园卡余额"
    static var description = IntentDescription("查看科港 ecard 校园卡余额")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let balance = WidgetSharedStore.read().ecardBalance {
            return .result(dialog: "校园卡余额 ¥\(balance)")
        }
        return .result(dialog: "暂无余额数据，在 UniGo 导入令牌后可用")
    }
}

/// 热水开关：用水进行中则关水，否则用第一台已保存设备开水。
/// 开阀涉及扣费，执行前请求用户确认。
struct WaterToggleShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "热水开关"
    static var description = IntentDescription("开启或关闭宿舍热水")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let service = QuzhiService.shared
        guard service.isLoggedIn else {
            return .result(dialog: "请先在 UniGo 登录趣智校园")
        }
        if service.isWaterRunning {
            let amount = try await service.stopWater()
            if let amount {
                return .result(dialog: IntentDialog(String(format: "已关水，本次用水 ¥%.2f", amount)))
            }
            return .result(dialog: "已关水，金额待对账")
        }
        guard let device = service.devices.first else {
            return .result(dialog: "还没有保存的热水设备，先在 UniGo 里添加")
        }
        try await requestConfirmation(
            result: .result(dialog: IntentDialog("确认开启\(device.deviceName)的热水？")),
            confirmationActionName: .continue
        )
        try await service.startWater(device: device)
        return .result(dialog: "热水已开启")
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
        AppShortcut(
            intent: WaterToggleShortcutIntent(),
            phrases: ["用 \(.applicationName) 开热水", "用 \(.applicationName) 关热水"],
            shortTitle: "热水开关",
            systemImageName: "drop.fill"
        )
    }
}
