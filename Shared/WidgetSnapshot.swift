import Foundation
import WidgetKit

/// 主 App 与小组件扩展共享的快照数据（经 App Group 传递）。
/// 只放展示所需的非敏感数据：不放 loginCode、会话等凭证。
struct WidgetSnapshot: Codable {
    /// 下一节课名称（无课或未登录时为空）
    var nextCourseName: String?
    var nextCourseTime: String?
    /// 今日课程门数（WakeUp 式今日概览；可选字段兼容旧快照）
    var todayCourseCount: Int? = nil
    /// 最近一场考试名称与开考时间（考试倒计时；可选字段兼容旧快照）
    var nextExamName: String? = nil
    var nextExamDate: Date? = nil
    /// 热水钱包余额（元，可选兼容旧快照）
    var balanceYuan: Double? = nil
    /// 热水是否使用中
    var waterRunning: Bool
    var updatedAt: Date

    static let placeholder = WidgetSnapshot(
        nextCourseName: nil,
        nextCourseTime: nil,
        waterRunning: false,
        updatedAt: Date(timeIntervalSince1970: 0)
    )
}

enum WidgetSharedStore {
    static let appGroupId = "group.com.wzyzy0v0.unigo"
    private static let snapshotKey = "widget.snapshot"

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: appGroupId)
    }

    static func read() -> WidgetSnapshot {
        guard let data = defaults?.data(forKey: snapshotKey),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        else { return .placeholder }
        return snapshot
    }

    static func write(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
        defaults?.synchronize()
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }

    static func clear() {
        defaults?.removeObject(forKey: snapshotKey)
    }
}

/// 控制中心开关的待执行请求：扩展只写标记，主 App 回到前台后执行开/关水。
enum WaterControlRequest {
    private static let key = "water.controlRequestAt"

    static func post() {
        UserDefaults(suiteName: WidgetSharedStore.appGroupId)?
            .set(Date().timeIntervalSince1970, forKey: key)
        UserDefaults(suiteName: WidgetSharedStore.appGroupId)?.synchronize()
    }

    /// 取出并清除 5 分钟内的请求，过期请求丢弃，避免误开阀。
    static func consume() -> Bool {
        guard let defaults = UserDefaults(suiteName: WidgetSharedStore.appGroupId) else { return false }
        let at = defaults.double(forKey: key)
        defaults.removeObject(forKey: key)
        return at > 0 && Date().timeIntervalSince1970 - at < 300
    }
}
