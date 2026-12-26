import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// 课程实时活动（灵动岛 / 锁屏）：快上课与快下课提醒。
struct CourseLiveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 阶段文案：即将上课 / 上课中 / 即将下课
        var phase: String
        /// 目标时刻（上课或下课），灵动岛倒计时到此为止
        var targetDate: Date
        var location: String
    }

    var courseName: String
    /// 活动标识：课程 + 上课日期
    var activityId: String
}
#endif
