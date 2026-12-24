import Foundation

/// 课表本地缓存：JSON 落 App Group 容器（取不到时回退 Documents），
/// 离线 / 会话过期时仍可看上次同步的课表。
/// 缓存只含课程展示信息，不含任何凭证。
enum ScheduleCache {

    struct Envelope: Codable {
        var term: AcademicTerm
        var fetchedAt: Date
        var courses: [Course]
    }

    private static let fileName = "portal-schedule-cache.json"

    private static var fileURL: URL? {
        let fileManager = FileManager.default
        if let group = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: WidgetSharedStore.appGroupId
        ) {
            return group.appendingPathComponent(fileName)
        }
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent(fileName)
    }

    static func save(courses: [Course], term: AcademicTerm, fetchedAt: Date = Date()) {
        guard let url = fileURL else { return }
        let envelope = Envelope(term: term, fetchedAt: fetchedAt, courses: courses)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    static func load() -> Envelope? {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        else { return nil }
        return envelope
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// 下一节课推算与小组件快照回写。
enum NextCourseFinder {

    struct NextCourse {
        var course: Course
        /// 上课日期（当天或未来某天）
        var date: Date
        /// 是否正在上课
        var isOngoing: Bool
    }

    /// 从现在起往后找 14 天内最近的一节课（按当前教学周与周次过滤）。
    /// 节次时钟用 PeriodSchedule 的参考作息（待实测），只影响
    /// 「正在上 / 下一节」的边界判断。
    static func next(
        in courses: [Course],
        from now: Date = Date(),
        semesterStart: Date = AcademicCalendar.semesterStartDate
    ) -> NextCourse? {
        let calendar = Calendar.current
        var best: NextCourse?
        var bestStart = Date.distantFuture

        for dayOffset in 0...14 {
            guard let day = calendar.date(
                byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: now)
            ) else { continue }
            let week = AcademicCalendar.weekNumber(for: day, start: semesterStart)
            let weekday = AcademicCalendar.weekday(for: day)
            for course in courses
            where course.weekday == weekday && course.isActive(inWeek: week) {
                guard let start = PeriodSchedule.startDate(period: course.startPeriod, on: day),
                      let end = PeriodSchedule.endDate(period: course.endPeriod, on: day),
                      end > now, start < bestStart
                else { continue }
                bestStart = start
                best = NextCourse(course: course, date: day, isOngoing: start <= now)
            }
            if best != nil && dayOffset > 0 { break }
        }
        return best
    }

    /// 把下一节课写入小组件共享快照（保留热水 / 校园卡字段不动）。
    static func updateWidget(courses: [Course]) {
        var snapshot = WidgetSharedStore.read()
        if let next = next(in: courses) {
            let course = next.course
            snapshot.nextCourseName = course.name
            snapshot.nextCourseTime = timeLabel(for: next)
        } else {
            snapshot.nextCourseName = nil
            snapshot.nextCourseTime = nil
        }
        let todayWeekday = AcademicCalendar.weekday()
        let currentWeek = AcademicCalendar.weekNumber()
        snapshot.todayCourseCount = courses.filter {
            $0.weekday == todayWeekday && $0.isActive(inWeek: currentWeek)
        }.count
        snapshot.updatedAt = Date()
        WidgetSharedStore.write(snapshot)
    }

    static func timeLabel(for next: NextCourse) -> String {
        let course = next.course
        let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let weekday = weekdayNames[min(max(course.weekday, 1), 7) - 1]
        let periods = course.startPeriod == course.endPeriod
            ? "第\(course.startPeriod)节"
            : "第\(course.startPeriod)-\(course.endPeriod)节"
        var parts = [weekday, periods]
        if !course.location.isEmpty { parts.append(course.location) }
        return parts.joined(separator: " · ")
    }
}
