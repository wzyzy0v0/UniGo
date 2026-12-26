import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// 课程灵动岛提醒：上课前 10 分钟起活动，下课前 5 分钟
/// 切「即将下课」，下课结束。我的页可关闭（默认开）。
///
/// iOS 不允许后台定时新建实时活动（无 APNs 推送），活动在
/// App 前台时按窗口建立/更新；课前本地通知作兜底提醒，
/// 点通知进 App 即补建灵动岛。
@MainActor
final class CourseLiveActivityManager {
    static let shared = CourseLiveActivityManager()
    static let enabledKey = "portal.courseLiveActivityEnabled"
    static let leadMinutes = 10
    static let endLeadMinutes = 5

    private init() {}

    static var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: enabledKey) == nil
                || UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// 按当前课表刷新课程活动：窗口内建/更新，窗口外结束。
    func refresh(courses: [Course], now: Date = Date()) {
        #if canImport(ActivityKit)
        guard Self.isEnabled else {
            endAll()
            return
        }
        guard let hit = Self.windowHit(courses: courses, now: now) else {
            // 已有活动且课程进行中（非快下课窗口）则保留更新阶段，
            // 否则结束过期活动。
            if let ongoing = Self.ongoingHit(courses: courses, now: now),
               !Activity<CourseLiveActivityAttributes>.activities.isEmpty {
                update(hit: ongoing)
            } else {
                endAll()
            }
            return
        }
        startOrUpdate(hit: hit)
        #endif
    }

    func endAll() {
        #if canImport(ActivityKit)
        for activity in Activity<CourseLiveActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
    }

    // MARK: - 窗口判定

    struct Hit {
        var course: Course
        var start: Date
        var end: Date
        var phase: String
        var targetDate: Date
        var activityId: String {
            "\(course.id)-\(Int(start.timeIntervalSince1970))"
        }
    }

    /// 快上课（前 10 分钟）或快下课（前 5 分钟）窗口命中。
    static func windowHit(courses: [Course], now: Date) -> Hit? {
        for hit in todaysHits(courses: courses, now: now) {
            let leadStart = hit.start.addingTimeInterval(
                -TimeInterval(leadMinutes * 60))
            if now >= leadStart && now < hit.start {
                return Hit(course: hit.course, start: hit.start, end: hit.end,
                           phase: "即将上课", targetDate: hit.start)
            }
            let endLeadStart = hit.end.addingTimeInterval(
                -TimeInterval(endLeadMinutes * 60))
            if now >= endLeadStart && now < hit.end {
                return Hit(course: hit.course, start: hit.start, end: hit.end,
                           phase: "即将下课", targetDate: hit.end)
            }
        }
        return nil
    }

    static func ongoingHit(courses: [Course], now: Date) -> Hit? {
        for hit in todaysHits(courses: courses, now: now)
        where now >= hit.start && now < hit.end {
            return Hit(course: hit.course, start: hit.start, end: hit.end,
                       phase: "上课中", targetDate: hit.end)
        }
        return nil
    }

    private static func todaysHits(courses: [Course], now: Date) -> [Hit] {
        let week = AcademicCalendar.weekNumber(for: now)
        let weekday = AcademicCalendar.weekday(for: now)
        return courses
            .filter { $0.weekday == weekday && $0.isActive(inWeek: week) }
            .compactMap { course in
                guard let start = PeriodSchedule.startDate(
                        period: course.startPeriod, on: now),
                      let end = PeriodSchedule.endDate(
                        period: course.endPeriod, on: now)
                else { return nil }
                return Hit(course: course, start: start, end: end,
                           phase: "", targetDate: start)
            }
            .sorted { $0.start < $1.start }
    }

    // MARK: - 活动操作

    #if canImport(ActivityKit)
    private func startOrUpdate(hit: Hit) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = CourseLiveActivityAttributes.ContentState(
            phase: hit.phase, targetDate: hit.targetDate,
            location: hit.course.location)
        let content = ActivityContent(state: state, staleDate: hit.end)
        let existing = Activity<CourseLiveActivityAttributes>.activities
        if let match = existing.first(where: {
            $0.attributes.activityId == hit.activityId
                && ($0.activityState == .active || $0.activityState == .stale)
        }) {
            Task { await match.update(content) }
            return
        }
        for activity in existing {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        _ = try? Activity<CourseLiveActivityAttributes>.request(
            attributes: CourseLiveActivityAttributes(
                courseName: hit.course.name, activityId: hit.activityId),
            content: content,
            pushType: nil)
    }

    private func update(hit: Hit) {
        let state = CourseLiveActivityAttributes.ContentState(
            phase: hit.phase, targetDate: hit.targetDate,
            location: hit.course.location)
        let content = ActivityContent(state: state, staleDate: hit.end)
        for activity in Activity<CourseLiveActivityAttributes>.activities
        where activity.attributes.activityId == hit.activityId {
            Task { await activity.update(content) }
        }
    }
    #endif
}
