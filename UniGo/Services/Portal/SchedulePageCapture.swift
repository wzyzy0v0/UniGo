import Foundation

/// 教务 / 门户页面抓取的数据结构与解析（WakeUp 式导入的核心）。
///
/// 导入容器注入 JS 后回传两类数据，解析依次尝试、命中即用：
/// 1. 接口响应 JSON（fetch/XHR hook 拦截）：正方 kbList 直取最可靠；
/// 2. 列表视图 DOM：kblist_table 的 tbody#xq_N，课块带周数/教师/地点；
/// 3. 网格 DOM：#table1 等课表表格，表头星期、首列节次启发式兜底。
/// 成绩/考试/空教室读 DOM 表格（表头关键词映射列）。
/// 门户个人日程（#/schedule，系统日历事件聚合，接口字段未抓到
/// 待真机校准）：拦截 JSON 里递归找课程形态的数组，或 DOM 条目文本，
/// 只取课程字段，姓名学号不落日志、不展示。
///
/// 抓取脚本只读页面数据，不读密码框、不回传 Cookie 值。
/// 课表页结构已真机截图校准（2026-12-25）：个人课表查询页，
/// 学年下拉（如 2026-2027）、学期下拉显示 1/2、查询按钮、
/// 「列表」视图切换；网格表头为时间段/节次/星期一至星期日，
/// 红色斜体课块为待筛选、蓝色为已选上，课块含课程名/
/// 节次范围/周次范围/教师。页面默认第二学期，导入前自动
/// 切到当前学年学期（见 AcademicImportView）。
/// 解析失败时诊断带页面域名路径（WebVPN 编码段打码）与
/// DOM 特征摘要（脱敏）。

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
    /// 页面学年/学期下拉当前选中项的显示文本（如 "2026-2027" / "1"）。
    /// 可选字段：旧版脚本回传或页面无下拉时为 nil，解码兼容。
    var termSelection: TermSelection? = nil
    /// 门户日程条目文本（SPA 列表卡片；接口字段未抓到，待真机校准）。
    /// 可选字段：旧版脚本回传时为 nil，解码兼容。
    var scheduleItems: [String]? = nil

    struct Features: Codable {
        var tableCount: Int
        var hasTable1: Bool
        var hasKblistTable: Bool
        var kbcontentCount: Int
        var bodyTextLength: Int
        /// 页面是否有学年/学期下拉（可选，旧回传兼容）
        var hasTermSelects: Bool? = nil
    }

    /// 学年/学期下拉的选中显示文本（不含个人信息）。
    struct TermSelection: Codable {
        var yearText: String?
        var semesterText: String?

        /// 显示文本 → 学期（学年取起始年、学期取显示序数 1/2/3）。
        var term: AcademicTerm? {
            guard let yearText, let semesterText else { return nil }
            let years = ZhengfangScheduleParser.integers(in: yearText)
                .filter { (2000...2100).contains($0) }
            guard let xnm = years.first,
                  let ordinal = Int(semesterText
                    .trimmingCharacters(in: .whitespaces))
                    ?? Self.ordinal(fromDisplay: semesterText)
            else { return nil }
            return AcademicTerm(xnm: xnm, semesterOrdinal: ordinal)
        }

        private static func ordinal(fromDisplay text: String) -> Int? {
            if text.contains("第一") { return 1 }
            if text.contains("第二") { return 2 }
            if text.contains("第三") { return 3 }
            return nil
        }
    }

    /// 课块样式特征（区分待筛选/已选上）：脚本带回计算样式，
    /// 原生层判定，不把整页样式塞进载荷。
    struct BlockStyle: Codable {
        /// 课块及子元素的 class 名（截断）
        var className: String?
        /// 子树里饱和度最高的文字颜色，如 "rgb(255, 0, 0)"
        var color: String?
        /// 子树里是否出现斜体（italic/oblique）
        var isItalic: Bool?
    }

    struct GridCell: Codable {
        /// 所在行（0 起，含表头行）
        var row: Int
        /// 有效列（0 起，已按 rowspan/colspan 展开；
        /// 时间段/节次占前两列时星期一为第 2 列）
        var column: Int
        /// 行首文本（时间段+节次，如 "上午 1-2" / "第1-2节"）
        var rowHeader: String
        /// 表头文本（星期提示，如 "星期一"）
        var columnHeader: String
        var text: String
        /// 格内课块（一格可多门课，各带样式特征；可选，旧回传兼容）
        var blocks: [CellBlock]? = nil
    }

    struct CellBlock: Codable {
        var text: String
        var style: BlockStyle?
    }

    struct ListBlock: Codable {
        /// tbody#xq_N 的 N（星期几）
        var weekday: Int
        var text: String
        /// 课块样式特征（可选，旧回传兼容）
        var style: BlockStyle? = nil
    }
}

/// 自动切学期脚本的回传（AcademicImportView 注入，见该文件）。
struct PageTermSwitchResult: Codable {
    /// 页面找到了学年/学期下拉且目标学年学期在 option 里
    var found: Bool
    /// 选中项被改动过（原本不是目标学期）
    var changed: Bool
    /// 已点击「查询」按钮刷新数据
    var clickedQuery: Bool
    /// 切换后下拉的显示文本（核对/回填预览学期用）
    var yearText: String?
    var semesterText: String?

    var selection: PageCapturePayload.TermSelection {
        .init(yearText: yearText, semesterText: semesterText)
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

    /// 依次尝试：拦截 JSON → 列表视图 → 网格启发式。
    /// 拦截响应按最新优先：自动切学期重新查询后，旧学期的
    /// 响应也在列表里，绝不能先命中旧的。
    /// JSON 命中的课表再用 DOM 课块样式补待筛选标记
    /// （接口本身不区分待筛选/已选上，以页面红/蓝为准）；
    /// DOM 里有、JSON 里没有的待筛选课块一并补入并标记，
    /// 已选上的 DOM 课块不重复补（与 JSON 同源）。
    static func parseSchedule(
        payload: PageCapturePayload, captured: [CapturedResponse]
    ) -> [Course] {
        let domCourses = domScheduleCourses(payload)
        for response in captured.reversed() {
            if let data = response.body.data(using: .utf8),
               let courses = try? ZhengfangScheduleParser.parse(data: data),
               !courses.isEmpty {
                return mergingPendingMarks(into: courses, from: domCourses)
            }
        }
        return domCourses
    }

    /// DOM 两段：列表视图优先（课块字段更全），无则网格。
    private static func domScheduleCourses(
        _ payload: PageCapturePayload
    ) -> [Course] {
        let fromList = parseListBlocks(payload.listBlocks)
        if !fromList.isEmpty { return fromList }
        return parseGridCells(payload.gridCells)
    }

    private static func mergingPendingMarks(
        into courses: [Course], from domCourses: [Course]
    ) -> [Course] {
        guard !domCourses.isEmpty else { return courses }
        var result = courses
        var knownKeys = Set(result.map(\.mergeKey))
        for index in result.indices {
            if let dom = domCourses.first(
                where: { $0.mergeKey == result[index].mergeKey }
            ), let pending = dom.isPendingSelection {
                result[index].isPendingSelection = pending
            }
        }
        for dom in domCourses
        where dom.isPendingSelection == true && !knownKeys.contains(dom.mergeKey) {
            result.append(dom)
            knownKeys.insert(dom.mergeKey)
        }
        return result
    }

    /// 列表视图（「列表」切换后的 kblist_table）：tbody#xq_N 按星期
    /// 分组，课块含课程名/节次范围/周次范围/教师（地点可选），
    /// 样式特征区分待筛选（红斜体）与已选上（蓝）。
    static func parseListBlocks(_ blocks: [PageCapturePayload.ListBlock]) -> [Course] {
        blocks.compactMap { block in
            courseFromLines(
                lines(from: block.text),
                weekday: min(max(block.weekday, 1), 7),
                fallbackPeriods: nil,
                isPending: pendingMark(style: block.style, text: block.text)
            )
        }
    }

    /// 网格视图：表头星期定列（时间段/节次两列在前），
    /// 行首节次或课块内节次范围定节次；一格多门课按课块拆，
    /// 无课块回传时按空行切分兜底。
    static func parseGridCells(_ cells: [PageCapturePayload.GridCell]) -> [Course] {
        var courses: [Course] = []
        for cell in cells {
            guard let weekdayValue = weekday(fromHeader: cell.columnHeader)
                ?? (cell.columnHeader.isEmpty && (1...7).contains(cell.column)
                    ? cell.column : nil)
            else { continue }
            let rowPeriods = ZhengfangScheduleParser.parsePeriodText(cell.rowHeader)
            if let blocks = cell.blocks, !blocks.isEmpty {
                for block in blocks {
                    if let course = courseFromLines(
                        lines(from: block.text),
                        weekday: weekdayValue,
                        fallbackPeriods: rowPeriods,
                        isPending: pendingMark(style: block.style, text: block.text)
                    ) {
                        courses.append(course)
                    }
                }
            } else {
                let text = cell.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.count >= 2 else { continue }
                for chunk in splitCellChunks(text) {
                    if let course = courseFromLines(
                        chunk,
                        weekday: weekdayValue,
                        fallbackPeriods: rowPeriods,
                        isPending: pendingMark(style: nil, text: text)
                    ) {
                        courses.append(course)
                    }
                }
            }
        }
        // 同名同时段去重（合并单元格可能重复回传）；待筛选与已选上
        // 同名同时段视为两条，不互相吞掉。
        var seen = Set<String>()
        return courses.filter {
            seen.insert(
                $0.mergeKey + "|" + ($0.weeksText ?? "")
                    + "|" + ($0.isPendingSelection == true ? "pending" : "selected")
            ).inserted
        }
    }

    /// 待筛选判定（页面图例：红色斜体为待筛选、蓝色为已选上）：
    /// 文本/class 明示待筛选，或文字颜色红占优 → 待筛选；
    /// 蓝占优 → 已选上；无特征 → nil（未区分）。
    /// 斜体单独出现不判（可能是其他强调），只作红色的佐证记录。
    static func pendingMark(
        style: PageCapturePayload.BlockStyle?, text: String
    ) -> Bool? {
        if text.contains("待筛选") { return true }
        let className = (style?.className ?? "").lowercased()
        if className.contains("待筛选") || className.contains("pending")
            || className.contains("unselected") {
            return true
        }
        guard let color = style?.color,
              let rgb = rgbComponents(color)
        else { return nil }
        if rgb.red >= 150, rgb.red - rgb.green >= 60, rgb.red - rgb.blue >= 60 {
            return true
        }
        if rgb.blue >= 100, rgb.blue - rgb.red >= 40, rgb.blue - rgb.green >= 20 {
            return false
        }
        return nil
    }

    /// "rgb(255, 0, 0)" / "rgba(0, 0, 255, 1)" → 分量。
    private static func rgbComponents(
        _ color: String
    ) -> (red: Int, green: Int, blue: Int)? {
        let numbers = ZhengfangScheduleParser.integers(in: color)
        guard numbers.count >= 3 else { return nil }
        return (numbers[0], numbers[1], numbers[2])
    }

    private static func lines(from text: String) -> [String] {
        let raw = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // 单行课块（如以「；」「 / 」「 · 」分隔）再拆一层。
        if raw.count == 1, let only = raw.first,
           only.contains("；") || only.contains(" / ")
            || only.contains(" · ") || only.contains(" | ") {
            return only
                .components(separatedBy: CharacterSet(charactersIn: "；"))
                .flatMap { $0.components(separatedBy: " / ") }
                .flatMap { $0.components(separatedBy: " · ") }
                .flatMap { $0.components(separatedBy: " | ") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return raw
    }

    private static func splitCellChunks(_ text: String) -> [[String]] {
        // 以空行为界切多门课；无空行则整格一门。
        let groups = text.components(separatedBy: "\n\n")
        return groups.map { lines(from: $0) }.filter { !$0.isEmpty }
    }

    /// 课块行解析（列表/网格共用）：课程名/节次范围/周次范围/
    /// 教师/地点，标签行与无标签行都认；节次优先课块内范围，
    /// 其次行首节次，最后兜底 1-2 节。
    private static func courseFromLines(
        _ lines: [String], weekday: Int,
        fallbackPeriods: (start: Int, end: Int)?,
        isPending: Bool?
    ) -> Course? {
        // 课程名：第一行非节次/周次/星期/标签的行。
        var name: String?
        var teacher = ""
        var location = ""
        var weeksText = ""
        var periods: (start: Int, end: Int)?
        for line in lines {
            let cleaned = line
                .replacingOccurrences(of: "待筛选", with: "")
                .trimmingCharacters(in: .whitespaces)
            if cleaned.isEmpty { continue }
            if isHeaderLine(cleaned) {
                continue
            } else if cleaned.hasPrefix("周次") || cleaned.hasPrefix("节次") {
                let value = valueAfterColon(cleaned)
                if weeksText.isEmpty,
                   !ZhengfangScheduleParser.parseWeeks(value).isEmpty {
                    weeksText = value
                } else if periods == nil {
                    periods = ZhengfangScheduleParser.parsePeriodText(value)
                }
            } else if cleaned.contains("周"), !cleaned.contains("星期"),
               weeksText.isEmpty,
               !ZhengfangScheduleParser.parseWeeks(cleaned).isEmpty,
               ZhengfangScheduleParser.integers(in: cleaned).count >= 1,
               cleaned.count <= 30 {
                weeksText = cleaned
            } else if cleaned.contains("节"), periods == nil,
                      let parsed = ZhengfangScheduleParser.parsePeriodText(cleaned),
                      cleaned.count <= 16 {
                periods = parsed
            } else if cleaned.hasPrefix("课程名") || cleaned.hasPrefix("课程：")
                || cleaned.hasPrefix("课程:") {
                if name == nil { name = valueAfterColon(cleaned) }
            } else if cleaned.hasPrefix("教师") || cleaned.hasPrefix("老师") {
                teacher = valueAfterColon(cleaned)
            } else if cleaned.hasPrefix("地点") || cleaned.hasPrefix("教室")
                || cleaned.hasPrefix("上课地点") {
                location = valueAfterColon(cleaned)
            } else if name == nil {
                // 课程名行可能带节次后缀，如「高等数学(1-2节)」。
                name = stripPeriodSuffix(cleaned)
                if periods == nil, cleaned.contains("节") {
                    periods = ZhengfangScheduleParser.parsePeriodText(cleaned)
                }
            } else if location.isEmpty, looksLikeLocation(cleaned) {
                location = cleaned
            } else if teacher.isEmpty, looksLikeTeacher(cleaned) {
                teacher = cleaned
            } else if location.isEmpty {
                location = cleaned
            } else if teacher.isEmpty {
                teacher = cleaned
            }
        }
        guard let name, name.count >= 2, !name.contains("星期"),
              ZhengfangScheduleParser.parseWeeks(name).isEmpty
        else { return nil }
        let period = periods ?? fallbackPeriods ?? (1, 2)
        return Course(
            id: "page|\(name)|\(weekday)|\(period.start)-\(period.end)|\(weeksText)"
                + (isPending == true ? "|pending" : ""),
            name: name, teacher: teacher, location: location,
            weekday: weekday,
            startPeriod: period.start, endPeriod: period.end,
            weeks: ZhengfangScheduleParser.parseWeeks(weeksText),
            weeksText: weeksText.isEmpty ? nil : weeksText,
            courseCode: nil, className: nil,
            isPendingSelection: isPending
        )
    }

    /// 表头/分组行（星期、时间段、上午/下午/晚上），不是课程内容。
    private static func isHeaderLine(_ line: String) -> Bool {
        if ["时间段", "上午", "下午", "晚上", "中午"].contains(line) {
            return true
        }
        if line.count <= 14, line.contains("月"), line.contains("日"),
           ZhengfangScheduleParser.integers(in: line).count >= 2 {
            return true
        }
        return line.count <= 5
            && (line.hasPrefix("星期") || line.hasPrefix("周"))
            && weekday(fromHeader: line) != nil
    }

    /// 去掉课程名尾部的节次标注，如「高等数学（1-2节）」→「高等数学」。
    private static func stripPeriodSuffix(_ line: String) -> String {
        for opener in ["(", "（"] {
            if let range = line.range(of: opener),
               line[range.lowerBound...].contains("节") {
                let head = String(line[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                if head.count >= 2 { return head }
            }
        }
        return line
    }

    /// 无标签地点行启发式：含数字/连字符或楼宇关键词。
    private static func looksLikeLocation(_ line: String) -> Bool {
        if line.count > 24 { return false }
        let keywords = ["楼", "室", "教", "实验", "机房", "体育", "操场", "校区", "馆"]
        if keywords.contains(where: { line.contains($0) }) { return true }
        return line.contains("-") && line.contains(where: \.isNumber)
    }

    /// 无标签教师行启发式：短、无数字（姓名或「张三等」）。
    private static func looksLikeTeacher(_ line: String) -> Bool {
        line.count <= 8 && !line.contains(where: \.isNumber)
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
        // 最新响应优先（自动切学期重新查询后旧响应也在列表里）。
        for response in captured.reversed() {
            if let data = response.body.data(using: .utf8),
               let grades = try? AcademicParsers.parseGrades(data: data),
               !grades.isEmpty {
                return grades
            }
        }
        return tableRows(payload).compactMap { row -> GradeRecord? in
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
        for response in captured.reversed() {
            if let data = response.body.data(using: .utf8),
               let exams = try? AcademicParsers.parseExams(data: data),
               !exams.isEmpty {
                return exams
            }
        }
        return tableRows(payload).compactMap { row -> ExamRecord? in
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
        for response in captured.reversed() {
            if let data = response.body.data(using: .utf8),
               let rooms = try? AcademicParsers.parseEmptyRooms(data: data),
               !rooms.isEmpty {
                return rooms
            }
        }
        return tableRows(payload).compactMap { row -> EmptyRoom? in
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

    // MARK: - 门户个人日程（轻量兜底 / 今日课程数据源）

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
        for response in captured.reversed() {
            guard let data = response.body.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data)
            else { continue }
            courses.append(contentsOf: portalCourses(in: object, depth: 0))
        }
        if courses.isEmpty {
            courses = portalCoursesFromTables(payload)
        }
        if courses.isEmpty {
            courses = portalCoursesFromScheduleItems(payload)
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

        let weekdayValue = weekdayText.flatMap(Int.init)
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
            id: "portal|\(name)|\(weekdayValue)|\(period.start)-\(period.end)",
            name: name,
            teacher: ZhengfangScheduleParser.string(row, ["xm", "teacher", "jsxm"]) ?? "",
            location: ZhengfangScheduleParser.string(
                row, ["cdmc", "location", "jxdd", "room", "dd"]
            ) ?? "",
            weekday: min(max(weekdayValue, 1), 7),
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
            let weekdayValue = row.value(for: ["星期", "周几"])
                .flatMap { weekday(fromHeader: $0) } ?? AcademicCalendar.weekday()
            return Course(
                id: "portal|\(name)|\(weekdayValue)|\(period.start)-\(period.end)",
                name: name,
                teacher: row.value(for: ["教师", "老师"]) ?? "",
                location: row.value(for: ["地点", "教室"]) ?? "",
                weekday: weekdayValue,
                startPeriod: period.start, endPeriod: period.end,
                weeks: [], weeksText: nil, courseCode: nil, className: nil
            )
        }
    }

    /// 门户日程条目文本（课程名/地点/节次/教师，标签或分隔符形态）。
    /// 门户把课表建模为系统日历事件、接口字段未抓到（待真机校准），
    /// 这里只认带明确节次的条目，避免把日程页其他卡片误认成课程。
    private static func portalCoursesFromScheduleItems(
        _ payload: PageCapturePayload
    ) -> [Course] {
        (payload.scheduleItems ?? []).compactMap { item in
            let itemLines = lines(from: item)
            guard itemLines.contains(where: {
                $0.contains("节")
                    && ZhengfangScheduleParser.parsePeriodText($0) != nil
            }) else { return nil }
            let weekdayValue = itemLines
                .compactMap { weekday(fromHeader: $0) }
                .first ?? AcademicCalendar.weekday()
            guard var course = courseFromLines(
                itemLines, weekday: weekdayValue,
                fallbackPeriods: nil, isPending: nil
            ) else { return nil }
            course.id = "portal|\(course.name)|\(weekdayValue)"
                + "|\(course.startPeriod)-\(course.endPeriod)"
            course.weeks = []
            course.weeksText = nil
            return course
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
            // WebVPN 改写 URL 的编码段打码后再进诊断。
            let pagePath = PortalDiagnostic.hostPath(of: URL(string: payload.url))
                .map { PortalConfig.redactingWebVPNEncoding(in: $0) } ?? "未知"
            lines.append("页面：\(pagePath)")
            if let selection = payload.termSelection,
               selection.yearText != nil || selection.semesterText != nil {
                lines.append(
                    "页面学期：\(selection.yearText ?? "?") 学年"
                        + "第 \(selection.semesterText ?? "?") 学期"
                )
            }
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
        for response in captured.suffix(5) {
            let path = PortalConfig.redactingWebVPNEncoding(in: response.hostPath)
            lines.append("- \(path)（\(response.body.utf8.count) 字节）")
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
