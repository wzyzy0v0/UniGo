import Foundation

/// 主 App 与小组件扩展共享的快照数据（经 App Group 传递）。
/// 只放展示所需的非敏感数据：不放 loginCode、会话、付款码等凭证。
struct WidgetSnapshot: Codable {
    /// 下一节课名称（无课或未登录时为空）
    var nextCourseName: String?
    var nextCourseTime: String?
    /// 热水是否使用中
    var waterRunning: Bool
    /// 校园卡余额（元，展示用）
    var ecardBalance: String?
    var updatedAt: Date

    static let placeholder = WidgetSnapshot(
        nextCourseName: nil,
        nextCourseTime: nil,
        waterRunning: false,
        ecardBalance: nil,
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
    }
}
