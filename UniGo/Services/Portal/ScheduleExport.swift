import Foundation

/// 课表导出分享（ICS / 文本）与文件导入兜底（ICS / WakeUp JSON）。
///
/// 借鉴 Sleepy 轻课表「导入先预览、ICS/JSON 兜底」的思路自写，
/// 未抄代码。ICS 导出按周次逐次展开 VEVENT（兼容性最好），
/// 时刻由参考作息表推导（待实测，与课表页口径一致）。
enum ScheduleExport {

    // MARK: - ICS 导出

    static func icsText(
        courses: [Course], term: AcademicTerm, semesterStart: Date
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        stampFormatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = stampFormatter.string(from: Date())

        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//UniGo//Schedule//CN",
            "X-WR-CALNAME:UniGo 课表（\(term.label)）",
        ]
        let calendar = Calendar.current
        for course in courses {
            let weeks = course.weeks.isEmpty ? Array(1...20) : course.weeks
            for week in weeks {
                let monday = AcademicCalendar.mondayOfWeek(week, start: semesterStart)
                guard let day = calendar.date(
                    byAdding: .day, value: course.weekday - 1, to: monday
                ),
                let start = PeriodSchedule.startDate(period: course.startPeriod, on: day),
                let end = PeriodSchedule.endDate(period: course.endPeriod, on: day)
                else { continue }
                lines.append("BEGIN:VEVENT")
                lines.append("UID:unigo-\(course.id.hashValue)-w\(week)@unigo")
                lines.append("DTSTAMP:\(stamp)")
                lines.append("DTSTART:\(formatter.string(from: start))")
                lines.append("DTEND:\(formatter.string(from: end))")
                lines.append("SUMMARY:\(escape(course.name))")
                if !course.location.isEmpty {
                    lines.append("LOCATION:\(escape(course.location))")
                }
                var descriptionParts = ["第 \(week) 周", course.periodLabel]
                if !course.teacher.isEmpty { descriptionParts.append(course.teacher) }
                if course.isManual == true { descriptionParts.append("手动添加") }
                lines.append("DESCRIPTION:\(escape(descriptionParts.joined(separator: " · ")))")
                lines.append("END:VEVENT")
            }
        }
        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// 写 ICS 到临时文件供 ShareLink 分享，失败返回 nil。
    static func icsFileURL(
        courses: [Course], term: AcademicTerm, semesterStart: Date
    ) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("UniGo课表-\(term.id).ics")
        do {
            try icsText(courses: courses, term: term, semesterStart: semesterStart)
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    // MARK: - 文本分享

    static func plainText(courses: [Course], term: AcademicTerm) -> String {
        let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        var lines = ["UniGo 课表 · \(term.label)"]
        for weekday in 1...7 {
            let dayCourses = courses
                .filter { $0.weekday == weekday }
                .sorted { $0.startPeriod < $1.startPeriod }
            guard !dayCourses.isEmpty else { continue }
            lines.append("")
            lines.append(weekdayNames[weekday - 1])
            for course in dayCourses {
                var parts = ["\(course.periodLabel) \(course.name)"]
                if !course.location.isEmpty { parts.append(course.location) }
                if !course.teacher.isEmpty { parts.append(course.teacher) }
                if let weeksText = course.weeksText { parts.append(weeksText) }
                if course.isManual == true { parts.append("手动") }
                lines.append(parts.joined(separator: " · "))
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// ICS / WakeUp 分享 JSON / 文本导入解析（兜底路线，预览后保存）。
/// WakeUp 分享口令需联网兑换，本机只解析其 JSON 形态与 ICS，
/// 字段名按常见导出结构容错（name/day/startNode/endNode/weeks…）。
enum ScheduleFileImport {

    static func parse(text: String, semesterStart: Date) -> [Course] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("BEGIN:VCALENDAR") || trimmed.contains("BEGIN:VEVENT") {
            return parseICS(trimmed, semesterStart: semesterStart)
        }
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            let fromJSON = parseWakeUpJSON(object)
            if !fromJSON.isEmpty { return fromJSON }
            // 也兼容正方 kbList JSON 直接粘贴导入。
            if let courses = try? ZhengfangScheduleParser.parse(data: data) {
                return courses
            }
        }
        return []
    }

    // MARK: ICS

    private static func parseICS(_ text: String, semesterStart: Date) -> [Course] {
        // 展开折行（以空格/Tab 开头的续行）
        var unfolded: [String] = []
        for line in text.components(separatedBy: .newlines) {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += line.dropFirst()
            } else {
                unfolded.append(line)
            }
        }

        var courses: [Course] = []
        var fields: [String: String] = [:]
        var inEvent = false
        for line in unfolded {
            if line.hasPrefix("BEGIN:VEVENT") {
                inEvent = true
                fields = [:]
            } else if line.hasPrefix("END:VEVENT"), inEvent {
                inEvent = false
                if let course = course(fromICSFields: fields, semesterStart: semesterStart) {
                    courses.append(course)
                }
            } else if inEvent, let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon])
                    .split(separator: ";").first.map(String.init) ?? ""
                fields[key.uppercased()] = String(line[line.index(after: colon)...])
            }
        }
        // 同名同时段多周次事件合并周次
        var merged: [String: Course] = [:]
        for course in courses {
            if var existing = merged[course.mergeKey] {
                existing.weeks = Array(Set(existing.weeks + course.weeks)).sorted()
                merged[course.mergeKey] = existing
            } else {
                merged[course.mergeKey] = course
            }
        }
        return merged.values.sorted {
            ($0.weekday, $0.startPeriod) < ($1.weekday, $1.startPeriod)
        }
    }

    private static func course(
        fromICSFields fields: [String: String], semesterStart: Date
    ) -> Course? {
        guard let name = fields["SUMMARY"]?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty,
              let start = parseICSDate(fields["DTSTART"] ?? "")
        else { return nil }
        let end = parseICSDate(fields["DTEND"] ?? "") ?? start.addingTimeInterval(5400)
        let calendar = Calendar.current
        let weekday = AcademicCalendar.weekday(for: start)
        let week = AcademicCalendar.weekNumber(for: start, start: semesterStart)
        let startClock = calendar.dateComponents([.hour, .minute], from: start)
        let endClock = calendar.dateComponents([.hour, .minute], from: end)
        let clockText = "\(startClock.hour ?? 8):\(startClock.minute ?? 0)"
            + "-\(endClock.hour ?? 9):\(endClock.minute ?? 40)"
        let period = SchedulePageCapture.periods(fromClockText: clockText) ?? (1, 2)
        let location = (fields["LOCATION"] ?? "")
            .replacingOccurrences(of: "\\,", with: ",")
        return Course(
            id: "ics|\(name)|\(weekday)|\(period.start)-\(period.end)",
            name: name, teacher: "", location: location,
            weekday: weekday,
            startPeriod: period.start, endPeriod: period.end,
            weeks: [week], weeksText: nil, courseCode: nil, className: nil
        )
    }

    private static func parseICSDate(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyyMMdd'T'HHmmss'Z'", "yyyyMMdd'T'HHmmss", "yyyyMMdd'T'HHmm", "yyyyMMdd"] {
            formatter.dateFormat = format
            formatter.timeZone = format.hasSuffix("'Z'")
                ? TimeZone(secondsFromGMT: 0) : Calendar.current.timeZone
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    // MARK: WakeUp JSON

    private static func parseWakeUpJSON(_ object: Any) -> [Course] {
        let rows = extractCourseRows(object, depth: 0)
        return rows.compactMap { row in
            guard let name = ZhengfangScheduleParser.string(
                row, ["courseName", "name", "kcmc", "title"]
            ) else { return nil }
            let weekday = ZhengfangScheduleParser.string(row, ["day", "weekday", "xqj"])
                .flatMap(Int.init) ?? 1
            let start = ZhengfangScheduleParser.string(
                row, ["startNode", "startPeriod", "start", "jc"]
            ).flatMap(Int.init) ?? 1
            let step = ZhengfangScheduleParser.string(row, ["step", "length"])
                .flatMap(Int.init)
            let end = ZhengfangScheduleParser.string(
                row, ["endNode", "endPeriod", "end"]
            ).flatMap(Int.init) ?? (step.map { start + $0 - 1 } ?? start)
            var weeks: [Int] = []
            if let rawWeeks = row["weeks"] as? [Any] {
                weeks = rawWeeks.compactMap { ($0 as? NSNumber)?.intValue }
            }
            let weeksText = ZhengfangScheduleParser.string(row, ["weeksText", "zcd", "weekText"])
            if weeks.isEmpty, let weeksText {
                weeks = ZhengfangScheduleParser.parseWeeks(weeksText)
            }
            if weeks.isEmpty {
                let startWeek = ZhengfangScheduleParser.string(row, ["startWeek"])
                    .flatMap(Int.init) ?? 1
                let endWeek = ZhengfangScheduleParser.string(row, ["endWeek"])
                    .flatMap(Int.init) ?? 20
                let type = ZhengfangScheduleParser.string(row, ["type", "weekType"])
                    .flatMap(Int.init) ?? 0
                weeks = (startWeek...max(startWeek, endWeek)).filter {
                    type == 1 ? $0 % 2 == 1 : (type == 2 ? $0 % 2 == 0 : true)
                }
            }
            return Course(
                id: "wakeup|\(name)|\(weekday)|\(start)-\(max(start, end))",
                name: name,
                teacher: ZhengfangScheduleParser.string(row, ["teacher", "xm"]) ?? "",
                location: ZhengfangScheduleParser.string(row, ["room", "location", "cdmc"]) ?? "",
                weekday: min(max(weekday, 1), 7),
                startPeriod: max(1, start), endPeriod: max(start, end),
                weeks: weeks, weeksText: weeksText,
                courseCode: nil, className: nil
            )
        }
    }

    /// 递归收集含课程名字段的对象行。
    private static func extractCourseRows(_ object: Any, depth: Int) -> [[String: Any]] {
        guard depth <= 5 else { return [] }
        if let array = object as? [Any] {
            return array.flatMap { extractCourseRows($0, depth: depth + 1) }
        }
        guard let dict = object as? [String: Any] else { return [] }
        let hasName = ["courseName", "name", "kcmc"].contains { dict[$0] is String }
        let hasDay = ["day", "weekday", "xqj", "startNode"].contains { dict[$0] != nil }
        if hasName && hasDay { return [dict] }
        return dict.values.flatMap { extractCourseRows($0, depth: depth + 1) }
    }
}
