import Foundation

/// 教务 / 门户页面抓取的数据结构与解析（WakeUp 式导入的核心）。
///
/// 导入容器注入 JS 后回传两类数据，解析依次尝试、命中即用：
/// 1. 接口响应 JSON（fetch/XHR hook 拦截）：正方 kbList 直取最可靠；
/// 2. 列表视图 DOM：kblist_table 的 tbody#xq_N，课块带周数/教师/地点；
/// 3. 网格 DOM：#table1 等课表表格，表头星期、首列节次启发式兜底。
/// 成绩/考试/空教室读 DOM 表格（表头关键词映射列）。
/// 门户首页日程：拦截 JSON 里递归找课程形态的数组，或 DOM 文本行，
/// 只取课程字段，姓名学号不落日志、不展示。
///
/// 抓取脚本只读页面数据，不读密码框、不回传 Cookie 值。
/// DOM 结构为正方常见形态假设，待真机校准；解析失败时
/// 诊断带页面域名路径与 DOM 特征摘要（脱敏）。

/// 注入 JS 回传的页面快照（evaluateJavaScript 返回 JSON 字符串解码）。
struct PageCapturePayload: Codable {
    var url: String
    var title: String?
    /// DOM 特征摘要（计数类，不含个人信息）
    var features: Features
    /// 课表网格单元格（#table1 / .kbcontent 等）
    var gridCells: [GridCell]
    /// 列表视图课块（kblist_table tbody#xq_N）
    var listBlocks: [ListBlock]
    /// 页面所有表格的行文本（成绩/考试/空教室/门户日程兜底）
    var tables: [[[String]]]

    struct Features: Codable {
        var tableCount: Int
        var hasTable1: Bool
        var hasKblistTable: Bool
        var kbcontentCount: Int
        var bodyTextLength: Int
    }

    struct GridCell: Codable {
        /// 所在行（0 起，含表头行）
        var row: Int
        /// 所在列（0 起，首列通常为节次）
        var column: Int
        /// 首列文本（节次提示，如 "1" / "第1-2节"）
        var rowHeader: String
        /// 表头文本（星期提示，如 "星期一"）
        var columnHeader: String
        var text: String
    }

    struct ListBlock: Codable {
        /// tbody#xq_N 的 N（星期几）
        var weekday: Int
        var text: String
    }
}

/// fetch/XHR hook 拦截到的一条接口响应（只留路径与响应体）。
struct CapturedResponse: Identifiable {
    var id = UUID()
    /// 请求 URL 的域名+路径（不含查询串）
    var hostPath: String
    var body: String
}

enum SchedulePageCapture {

    // MARK: - 课表三段式解析

    /// 依次尝试：拦截 JSON → 列表视图 → 网格启发式。命中即返回。
    static func parseSchedule(
        payload: PageCapturePayload, captured: [CapturedResponse]
    ) -> [Course] {
        for response in captured {
            if let data = response.body.data(using: .utf8),
               let courses = try? ZhengfangScheduleParser.parse(data: data),
               !courses.isEmpty {
                return courses
            }
        }
        let fromList = parseListBlocks(payload.listBlocks)
        if !fromList.isEmpty { return fromList }
        return parseGridCells(payload.gridCells)
    }

    /// 列表视图：每块文本形如
    /// "高等数学\n1-16周\n教师：张三\n地点：教1-101\n节次：1-2节"
    /// 各校标签文案不同，按关键词行启发式拆分（待真机校准）。
    static func parseListBlocks(_ blocks: [PageCapturePayload.ListBlock]) -> [Course] {
        blocks.compactMap { block in
            let lines = block.text
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let name = lines.first, name.count >= 2 else { return nil }
            var teacher = ""
            var location = ""
            var weeksText = ""
            var periods: (start: Int, end: Int)?
            for line in lines.dropFirst() {
                if line.contains("周"), weeksText.isEmpty,
                   !ZhengfangScheduleParser.parseWeeks(line).isEmpty {
                    weeksText = line
                } else if line.contains("节"), periods == nil {
                    periods = ZhengfangScheduleParser.parsePeriodText(line)
                } else if line.hasPrefix("教师") || line.hasPrefix("老师") {
                    teacher = valueAfterColon(line)
                } else if line.hasPrefix("地点") || line.hasPrefix("教室") {
                    location = valueAfterColon(line)
                } else if location.isEmpty, line.contains("-"), line.count <= 20,
                          line.first?.isNumber == false {
                    // 无标签的地点行（如 "教1-101"）弱启发式
                    location = line
                }
            }
            let period = periods ?? (1, 2)
            return Course(
                id: "page|\(name)|\(block.weekday)|\(period.start)-\(period.end)|\(weeksText)",
                name: name, teacher: teacher, location: location,
                weekday: min(max(block.weekday, 1), 7),
                startPeriod: period.start, endPeriod: period.end,
                weeks: ZhengfangScheduleParser.parseWeeks(weeksText),
                weeksText: weeksText.isEmpty ? nil : weeksText,
                courseCode: nil, className: nil
            )
        }
    }

    /// 网格视图：列 → 星期（表头优先，列号兜底），首列/行号 → 节次，
    /// 单元格多行文本拆课程名/周次/教师/地点。一个格子可能多门课，
    /// 按空行或周次行切分（启发式，待真机校准）。
    static func parseGridCells(_ cells: [PageCapturePayload.GridCell]) -> [Course] {
        var courses: [Course] = []
        for cell in cells {
            let text = cell.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2 else { continue }
            guard let weekday = weekday(fromHeader: cell.columnHeader)
                ?? (cell.column >= 1 && cell.column <= 7 ? cell.column : nil)
            else { continue }
            let periods = ZhengfangScheduleParser.parsePeriodText(cell.rowHeader)
                ?? (max(1, cell.row), max(1, cell.row))
            for chunk in splitCellChunks(text) {
                if let course = courseFromChunk(
                    chunk, weekday: weekday, periods: periods
                ) {
                    courses.append(course)
                }
            }
        }
        // 同名同时段去重（合并单元格可能重复回传）
        var seen = Set<String>()
        return courses.filter { seen.insert($0.mergeKey + "|" + ($0.weeksText ?? "")).inserted }
    }

    private static func splitCellChunks(_ text: String) -> [[String]] {
        // 以空行为界切多门课；无空行则整格一门。
        let groups = text.components(separatedBy: "\n\n")
        return groups.map { group in
            group.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }.filter { !$0.isEmpty }
    }

    private static func courseFromChunk(
        _ lines: [String], weekday: Int, periods: (start: Int, end: Int)
    ) -> Course? {
        guard let name = lines.first, name.count >= 2,
              !name.contains("星期"), ZhengfangScheduleParser.parseWeeks(name).isEmpty
        else { return nil }
        var teacher = ""
        var location = ""
        var weeksText = ""
        for line in lines.dropFirst() {
            if line.contains("周"), weeksText.isEmpty,
               !ZhengfangScheduleParser.parseWeeks(line).isEmpty {
                weeksText = line
            } else if line.hasPrefix("教师") || line.hasPrefix("老师") {
                teacher = valueAfterColon(line)
            } else if line.hasPrefix("地点") || line.hasPrefix("教室") {
                location = valueAfterColon(line)
            } else if location.isEmpty {
                location = line
            } else if teacher.isEmpty {
                teacher = line
            }
        }
        return Course(
            id: "page|\(name)|\(weekday)|\(periods.start)-\(periods.end)|\(weeksText)",
            name: name, teacher: teacher, location: location,
            weekday: weekday,
            startPeriod: periods.start, endPeriod: periods.end,
            weeks: ZhengfangScheduleParser.parseWeeks(weeksText),
            weeksText: weeksText.isEmpty ? nil : weeksText,
            courseCode: nil, className: nil
        )
    }

    private static func weekday(fromHeader header: String) -> Int? {
        let map: [(String, Int)] = [
            ("一", 1), ("二", 2), ("三", 3), ("四", 4),
            ("五", 5), ("六", 6), ("日", 7), ("天", 7),
        ]
        guard header.contains("周") || header.contains("星期") else { return nil }
        return map.first { header.contains($0.0) }?.1
    }

    private static func valueAfterColon(_ line: String) -> String {
        for separator in ["：", ":"] {
            if let range = line.range(of: separator) {
                return String(line[range.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return line
    }

    // MARK: - 成绩 / 考试 / 空教室：拦截 JSON 优先，DOM 表格兜底

    static func parseGrades(
        payload: PageCapturePayload, captured: [CapturedResponse]
    ) -> [GradeRecord] {
        for response in captured {
            if let data = response.body.data(using: .utf8),
               let grades = try? AcademicParsers.parseGrades(data: data),
               !grades.isEmpty {
                return grades
            }
        }
        return tableRows(payload).compactMap { row -> Course? in
            guard let name = row.value(for: ["课程名称", "课程名", "课程"]) else { return nil }
            let score = row.value(for: ["成绩", "总评", "分数"]) ?? ""
            return GradeRecord(
                id: "page|\(name)|\(score)",
                courseName: name,
                courseCode: row.value(for: ["课程代码", "课程编号"]),
                credit: row.value(for: ["学分"]).flatMap(Double.init),
                scoreText: score.isEmpty ? "—" : score,
                scoreValue: Double(score),
                gradePoint: row.value(for: ["绩点"]).flatMap(Double.init),
                courseNature: row.value(for: ["课程性质", "课程类别"]),
                examNature: row.value(for: ["考试性质"])
            )
        }
    }

    static func parseExams(
        payload: PageCapturePayload, captured: [CapturedResponse]
    ) -> [ExamRecord] {
        for response in captured {
            if let data = response.body.data(using: .utf8),
               let exams = try? AcademicParsers.parseExams(data: data),
               !exams.isEmpty {
                return exams
            }
        }
        return tableRows(payload).compactMap { row -> Course? in
            guard let name = row.value(for: ["课程名称", "课程名", "课程"]) else { return nil }
            let time = row.value(for: ["考试时间", "时间", "日期"]) ?? ""
            let dates = AcademicParsers.parseExamDates(time)
            return ExamRecord(
                id: "page|\(name)|\(time)",
                courseName: name,
                timeText: time,
                startDate: dates.start,
                endDate: dates.end,
                location: row.value(for: ["考试地点", "地点", "教室"]) ?? "",
                seat: row.value(for: ["座位号", "座位"]),
                examName: row.value(for: ["考试名称", "考试场次"])
            )
        }.sorted {
            ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture)
        }
    }

    static func parseEmptyRooms(
        payload: PageCapturePayload, captured: [CapturedResponse]
    ) -> [EmptyRoom] {
        for response in captured {
            if let data = response.body.data(using: .utf8),
               let rooms = try? AcademicParsers.parseEmptyRooms(data: data),
               !rooms.isEmpty {
                return rooms
            }
        }
        return tableRows(payload).compactMap { row -> Course? in
            guard let name = row.value(for: ["教室名称", "教室", "场地名称", "场地"])
            else { return nil }
            return EmptyRoom(
                id: "page|\(name)",
                roomName: name,
                building: row.value(for: ["教学楼", "楼宇"]),
                campus: row.value(for: ["校区"]),
                seats: row.value(for: ["座位数", "座位"]).flatMap { Int($0) },
                roomType: row.value(for: ["教室类型", "场地类别", "类型"])
            )
        }
    }

    /// 把页面表格拍平成「表头 → 单元格」字典行：
    /// 每张表第一行作表头（无表头关键词命中的表跳过）。
    private static func tableRows(
        _ payload: PageCapturePayload
    ) -> [[String: String]] {
        var result: [[String: String]] = []
        for table in payload.tables where table.count >= 2 {
            let header = table[0].map { $0.trimmingCharacters(in: .whitespaces) }
            guard header.contains(where: { $0.contains("课程") || $0.contains("教室") || $0.contains("场地") })
            else { continue }
            for cells in table.dropFirst() {
                var row: [String: String] = [:]
                for (index, key) in header.enumerated() where index < cells.count {
                    row[key] = cells[index].trimmingCharacters(in: .whitespaces)
                }
                result.append(row)
            }
        }
        return result
    }

    // MARK: - 门户首页日程（轻量兜底 / 今日课程数据源）

    /// 门户日程覆盖范围（预览标注用，无法判定时按当天）。
    enum PortalCoverage: String {
        case today = "当天"
        case week = "本周"
    }

    /// 从门户首页拦截 JSON / DOM 提取课程。
    /// 门户字段不如教务全：周次范围可能缺失（weeks 为空按每周处理
    /// 会误报，故合并时只补缺、不覆盖完整课表，见导入预览）。
    /// 只取课程字段；姓名学号不解析、不落日志。
    static func parsePortalSchedule(
        payload: PageCapturePayload, captured: [CapturedResponse]
    ) -> (courses: [Course], coverage: PortalCoverage) {
        var courses: [Course] = []
        for response in captured {
            guard let data = response.body.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            courses.append(contentsOf: portalCourses(in: object, depth: 0))
        }
        if courses.isEmpty {
            courses = portalCoursesFromTables(payload)
        }
        var seen = Set<String>()
        let unique = courses.filter { seen.insert($0.mergeKey).inserted }
        let weekdays = Set(unique.map(\.weekday))
        return (unique, weekdays.count > 1 ? .week : .today)
    }

    /// 递归找课程形态的对象：含课程名键 + 时间/星期/节次键之一。
    private static func portalCourses(in object: Any, depth: Int) -> [Course] {
        guard depth <= 6 else { return [] }
        if let array = object as? [Any] {
            return array.flatMap { portalCourses(in: $0, depth: depth + 1) }
        }
        guard let dict = object as? [String: Any] else { return [] }
        if let course = portalCourse(from: dict) {
            return [course]
        }
        return dict.values.flatMap { portalCourses(in: $0, depth: depth + 1) }
    }

    private static func portalCourse(from row: [String: Any]) -> Course? {
        guard let name = ZhengfangScheduleParser.string(
            row, ["kcmc", "courseName", "kcName", "title", "name", "content"]
        ), name.count >= 2, name.count <= 40 else { return nil }
        // 必须带时间类字段，避免把菜单/通知标题误认成课程。
        let timeText = ZhengfangScheduleParser.string(
            row, ["kssj", "sj", "time", "startTime", "sksj", "jcs", "jc", "period"]
        )
        let weekdayText = ZhengfangScheduleParser.string(row, ["xqj", "weekday", "xq"])
        guard timeText != nil || weekdayText != nil else { return nil }

        let weekday = weekdayText.flatMap(Int.init)
            ?? weekday(fromHeader: weekdayText ?? "")
            ?? AcademicCalendar.weekday()
        var parsedPeriods = timeText.flatMap { ZhengfangScheduleParser.parsePeriodText($0) }
        if parsedPeriods == nil, let timeText {
            // "08:00-09:40" 形态按作息表就近映射节次。
            parsedPeriods = periods(fromClockText: timeText)
        }
        let period = parsedPeriods ?? (1, 2)
        let weeksText = ZhengfangScheduleParser.string(row, ["zcd", "weeks", "zc"]) ?? ""
        return Course(
            id: "portal|\(name)|\(weekday)|\(period.start)-\(period.end)",
            name: name,
            teacher: ZhengfangScheduleParser.string(row, ["xm", "teacher", "jsxm"]) ?? "",
            location: ZhengfangScheduleParser.string(
                row, ["cdmc", "location", "jxdd", "room", "dd"]
            ) ?? "",
            weekday: min(max(weekday, 1), 7),
            startPeriod: period.start, endPeriod: period.end,
            weeks: ZhengfangScheduleParser.parseWeeks(weeksText),
            weeksText: weeksText.isEmpty ? nil : weeksText,
            courseCode: nil, className: nil
        )
    }

    private static func portalCoursesFromTables(
        _ payload: PageCapturePayload
    ) -> [Course] {
        tableRows(payload).compactMap { row -> Course? in
            guard let name = row.value(for: ["课程名称", "课程名", "课程"]) else { return nil }
            let time = row.value(for: ["时间", "节次", "上课时间"]) ?? ""
            let period = ZhengfangScheduleParser.parsePeriodText(time)
                ?? periods(fromClockText: time) ?? (1, 2)
            let weekday = row.value(for: ["星期", "周几"])
                .flatMap { weekday(fromHeader: $0) } ?? AcademicCalendar.weekday()
            return Course(
                id: "portal|\(name)|\(weekday)|\(period.start)-\(period.end)",
                name: name,
                teacher: row.value(for: ["教师", "老师"]) ?? "",
                location: row.value(for: ["地点", "教室"]) ?? "",
                weekday: weekday,
                startPeriod: period.start, endPeriod: period.end,
                weeks: [], weeksText: nil, courseCode: nil, className: nil
            )
        }
    }

    /// "08:00-09:40" → 按参考作息表映射起止节次。
    static func periods(fromClockText text: String) -> (start: Int, end: Int)? {
        let numbers = ZhengfangScheduleParser.integers(in: text)
        guard numbers.count >= 2 else { return nil }
        func nearestPeriod(hour: Int, minute: Int) -> Int {
            let target = hour * 60 + minute
            var best = 1
            var bestDiff = Int.max
            for (index, start) in PeriodSchedule.startTimes.enumerated() {
                let diff = abs(start.hour * 60 + start.minute - target)
                if diff < bestDiff { bestDiff = diff; best = index + 1 }
            }
            return best
        }
        let start = nearestPeriod(hour: numbers[0], minute: numbers[1])
        var end = start
        if numbers.count >= 4 {
            // 结束时刻落在某节课内：取开始时刻不晚于结束时刻的最后一节。
            let endMinutes = numbers[2] * 60 + numbers[3]
            for (index, startTime) in PeriodSchedule.startTimes.enumerated()
            where startTime.hour * 60 + startTime.minute < endMinutes {
                end = max(end, index + 1)
            }
        }
        return (start, max(start, end))
    }

    // MARK: - 诊断

    /// 页面抓取失败的脱敏诊断：页面域名路径、DOM 特征、
    /// 拦截响应条数与大小、响应摘要（脱敏）。
    static func diagnosticText(
        feature: String, payload: PageCapturePayload?, captured: [CapturedResponse]
    ) -> String {
        var lines = ["[\(feature)·页面抓取]"]
        if let payload {
            lines.append("页面：\(PortalDiagnostic.hostPath(of: URL(string: payload.url)) ?? "未知")")
            let f = payload.features
            lines.append(
                "DOM：表格 \(f.tableCount) 个，#table1 \(f.hasTable1 ? "有" : "无")，"
                    + "kblist_table \(f.hasKblistTable ? "有" : "无")，"
                    + "kbcontent \(f.kbcontentCount) 个，正文 \(f.bodyTextLength) 字"
            )
            lines.append(
                "抓取：网格单元格 \(payload.gridCells.count) 个，"
                    + "列表课块 \(payload.listBlocks.count) 个，表格 \(payload.tables.count) 张"
            )
        } else {
            lines.append("页面：未能读取（页面可能未加载完）")
        }
        lines.append("拦截响应：\(captured.count) 条")
        for response in captured.prefix(5) {
            lines.append("- \(response.hostPath)（\(response.body.utf8.count) 字节）")
            if let data = response.body.data(using: .utf8) {
                lines.append("  摘要（脱敏）：\(PortalDiagnostic.redactedSnippet(from: data, limit: 200))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

private extension Dictionary where Key == String, Value == String {
    /// 按候选表头名取第一个非空值（表头含关键词即命中）。
    func value(for candidates: [String]) -> String? {
        for candidate in candidates {
            if let exact = self[candidate], !exact.isEmpty { return exact }
        }
        for candidate in candidates {
            for (key, value) in self where key.contains(candidate) && !value.isEmpty {
                return value
            }
        }
        return nil
    }
}
