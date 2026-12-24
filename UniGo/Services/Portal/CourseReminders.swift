import Foundation
import UserNotifications

/// 提醒包：课前提醒（提前分钟数可设）+ 每日 07:00 今日课程摘要
/// + 考试双提醒（前一天 19:00 与开考前 2 小时）。
/// 总开关默认关闭，开启时才请求通知权限（复用「我的」页授权）。
/// 课前排未来 14 天、总量最多 60 条（系统上限 64 条/应用），
/// 课表刷新/导入/手动课程/考试变更后重排，旧提醒先清后排。
enum CourseReminderScheduler {
    static let enabledKey = "portal.remindersEnabled"
    static let minutesKey = "portal.reminderMinutes"
    private static let identifierPrefix = "unigo.course."

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var minutesBefore: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: minutesKey)
            return stored > 0 ? stored : 15
        }
        set { UserDefaults.standard.set(newValue, forKey: minutesKey) }
    }

    /// 请求通知授权（与「我的」页同一授权，已授权直接返回 true）。
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        default:
            return (try? await center.requestAuthorization(
                options: [.alert, .sound, .badge]
            )) ?? false
        }
    }

    /// 按当前课表重排提醒；关闭时只清旧提醒。
    /// 节假日不跳过：调休补课日同样有课，宁可多提醒一次，
    /// 也不因节假日标注待核对而漏提醒。
    static func reschedule(
        courses: [Course], semesterStart: Date, exams: [ExamRecord] = []
    ) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let stale = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(identifierPrefix) }
        if !stale.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: stale)
        }
        guard isEnabled else { return }

        let now = Date()
        let calendar = Calendar.current
        let lead = TimeInterval(minutesBefore * 60)
        var scheduled = 0

        for dayOffset in 0...14 where scheduled < 40 {
            guard let day = calendar.date(
                byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now)
            ) else { continue }
            let week = AcademicCalendar.weekNumber(for: day, start: semesterStart)
            let weekday = AcademicCalendar.weekday(for: day)
            let todays = courses
                .filter { $0.weekday == weekday && $0.isActive(inWeek: week) }
                .sorted { $0.startPeriod < $1.startPeriod }
            for course in todays where scheduled < 40 {
                guard let start = PeriodSchedule.startDate(
                    period: course.startPeriod, on: day
                ) else { continue }
                let fireDate = start.addingTimeInterval(-lead)
                guard fireDate > now else { continue }

                let content = UNMutableNotificationContent()
                content.title = course.name
                var bodyParts = ["\(course.periodLabel)"]
                if !course.location.isEmpty { bodyParts.append(course.location) }
                bodyParts.append("\(minutesBefore) 分钟后上课")
                content.body = bodyParts.joined(separator: " · ")
                content.sound = .default

                let components = calendar.dateComponents(
                    [.year, .month, .day, .hour, .minute], from: fireDate
                )
                let trigger = UNCalendarNotificationTrigger(
                    dateMatching: components, repeats: false
                )
                let identifier = identifierPrefix
                    + "\(Int(start.timeIntervalSince1970)).\(course.id.hashValue)"
                let request = UNNotificationRequest(
                    identifier: identifier, content: content, trigger: trigger
                )
                do {
                    try await center.add(request)
                    scheduled += 1
                } catch {
                    return
                }
            }
        }

        // 每日摘要：未来 7 天每天 07:00，有课才发。
        for dayOffset in 0...7 where scheduled < 52 {
            guard let day = calendar.date(
                byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now)
            ),
            let fireDate = calendar.date(
                bySettingHour: 7, minute: 0, second: 0, of: day
            ), fireDate > now else { continue }
            let week = AcademicCalendar.weekNumber(for: day, start: semesterStart)
            let weekday = AcademicCalendar.weekday(for: day)
            let todays = courses
                .filter { $0.weekday == weekday && $0.isActive(inWeek: week) }
                .sorted { $0.startPeriod < $1.startPeriod }
            guard let first = todays.first,
                  let firstStart = PeriodSchedule.startDate(
                      period: first.startPeriod, on: day
                  ) else { continue }
            let timeFormatter = DateFormatter()
            timeFormatter.locale = Locale(identifier: "zh_CN")
            timeFormatter.dateFormat = "HH:mm"
            let content = UNMutableNotificationContent()
            content.title = "今日 \(todays.count) 节课"
            content.body = "第一节 \(first.name) \(timeFormatter.string(from: firstStart))"
                + (first.location.isEmpty ? "" : " · \(first.location)")
            content.sound = .default
            if await add(
                center: center, content: content, fireDate: fireDate,
                identifier: identifierPrefix + "summary.\(Int(day.timeIntervalSince1970))"
            ) { scheduled += 1 }
        }

        // 考试双提醒：前一天 19:00 + 开考前 2 小时。
        for exam in exams where scheduled < 60 {
            guard let start = exam.startDate, start > now else { continue }
            let dayBefore = calendar.date(
                byAdding: .day, value: -1, to: calendar.startOfDay(for: start)
            ).flatMap {
                calendar.date(bySettingHour: 19, minute: 0, second: 0, of: $0)
            }
            let twoHoursBefore = start.addingTimeInterval(-2 * 3600)
            for (suffix, fireDate) in [("exam-eve", dayBefore), ("exam-day", twoHoursBefore)] {
                guard scheduled < 60, let fireDate, fireDate > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = "考试提醒：\(exam.courseName)"
                var parts: [String] = []
                if !exam.timeText.isEmpty { parts.append(exam.timeText) }
                if !exam.location.isEmpty { parts.append(exam.location) }
                if let seat = exam.seat { parts.append("座位 \(seat)") }
                content.body = parts.joined(separator: " · ")
                content.sound = .default
                if await add(
                    center: center, content: content, fireDate: fireDate,
                    identifier: identifierPrefix + "\(suffix).\(exam.id.hashValue)"
                ) { scheduled += 1 }
            }
        }
    }

    private static func add(
        center: UNUserNotificationCenter,
        content: UNMutableNotificationContent,
        fireDate: Date,
        identifier: String
    ) async -> Bool {
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute], from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: components, repeats: false
        )
        let request = UNNotificationRequest(
            identifier: identifier, content: content, trigger: trigger
        )
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}
