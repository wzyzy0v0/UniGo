import Foundation

/// 成绩 / 考试 / 空教室响应解析（容错优先，字段名为正方常见假设）。
///
/// 待真机校准：以下字段别名按正方 jwglxt 常见返回编写——
/// 成绩 cjcx_cxXsgrcj 常见 items[]（kcmc/xf/cj/jd…），
/// 考试 kscx 常见 items[]（kcmc/kssj/cdmc/zwh…），
/// 空教室 cdjy 常见 items[]（cdmc/jxlmc/zws…）。
/// 顶层兼容 items/list/data/rows 与直接数组；实测字段不符时
/// 只需在此增补别名。页面抓取的 DOM 表格解析见
/// SchedulePageCapture，产出同一批模型。
enum AcademicParsers {

    enum ParseError: Error {
        case htmlResponse
        case unrecognized
    }

    // MARK: - 成绩

    static func parseGrades(data: Data) throws -> [GradeRecord] {
        let rows = try rows(from: data)
        let grades = rows.compactMap(parseGrade)
        if !rows.isEmpty && grades.isEmpty { throw ParseError.unrecognized }
        return grades
    }

    static func parseGrade(_ row: [String: Any]) -> GradeRecord? {
        guard let name = ZhengfangScheduleParser.string(
            row, ["kcmc", "courseName", "name"]
        ) else { return nil }
        let scoreText = ZhengfangScheduleParser.string(
            row, ["cj", "zcj", "bfzcj", "score", "xscj"]
        ) ?? ""
        let code = ZhengfangScheduleParser.string(row, ["kch", "kchId", "courseCode"])
        return GradeRecord(
            id: [code ?? name, scoreText,
                 ZhengfangScheduleParser.string(row, ["ksxz", "examNature"]) ?? ""]
                .joined(separator: "|"),
            courseName: name,
            courseCode: code,
            credit: double(row, ["xf", "credit", "xuefen"]),
            scoreText: scoreText.isEmpty ? "—" : scoreText,
            scoreValue: Double(scoreText),
            gradePoint: double(row, ["jd", "gradePoint", "gpa", "xfjd"]),
            courseNature: ZhengfangScheduleParser.string(row, ["kcxzmc", "kcxz", "courseNature"]),
            examNature: ZhengfangScheduleParser.string(row, ["ksxz", "examNature"])
        )
    }

    // MARK: - 考试

    static func parseExams(data: Data) throws -> [ExamRecord] {
        let rows = try rows(from: data)
        let exams = rows.compactMap(parseExam)
        if !rows.isEmpty && exams.isEmpty { throw ParseError.unrecognized }
        return exams.sorted {
            ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture)
        }
    }

    static func parseExam(_ row: [String: Any]) -> ExamRecord? {
        guard let name = ZhengfangScheduleParser.string(
            row, ["kcmc", "courseName", "name"]
        ) else { return nil }
        let timeText = ZhengfangScheduleParser.string(
            row, ["kssj", "ksrq", "examTime", "sj"]
        ) ?? ""
        let dates = parseExamDates(timeText)
        let location = ZhengfangScheduleParser.string(
            row, ["cdmc", "jxdd", "location", "ksdd"]
        ) ?? ""
        return ExamRecord(
            id: [name, timeText, location].joined(separator: "|"),
            courseName: name,
            timeText: timeText,
            startDate: dates.start,
            endDate: dates.end,
            location: location,
            seat: ZhengfangScheduleParser.string(row, ["zwh", "seat", "zw"]),
            examName: ZhengfangScheduleParser.string(row, ["ksmc", "examName"])
        )
    }

    /// 考试时间文本解析，兼容常见形态：
    /// "2027-01-08(09:00-11:00)"、"2027-01-08 09:00-11:00"、
    /// "2027年1月8日 9:00"、"2027/01/08 09:00"。
    static func parseExamDates(_ text: String) -> (start: Date?, end: Date?) {
        let numbers = ZhengfangScheduleParser.integers(in: text)
        guard numbers.count >= 3 else { return (nil, nil) }
        var components = DateComponents()
        components.year = numbers[0] < 100 ? numbers[0] + 2000 : numbers[0]
        components.month = numbers[1]
        components.day = numbers[2]
        guard (1...12).contains(numbers[1]), (1...31).contains(numbers[2]) else {
            return (nil, nil)
        }
        var start: Date?
        var end: Date?
        if numbers.count >= 5 {
            components.hour = numbers[3]
            components.minute = numbers[4]
            start = Calendar.current.date(from: components)
            if numbers.count >= 7 {
                components.hour = numbers[5]
                components.minute = numbers[6]
                end = Calendar.current.date(from: components)
            }
        } else {
            components.hour = 9
            components.minute = 0
            start = Calendar.current.date(from: components)
        }
        return (start, end)
    }

    // MARK: - 空教室

    static func parseEmptyRooms(data: Data) throws -> [EmptyRoom] {
        let rows = try rows(from: data)
        let rooms = rows.compactMap(parseEmptyRoom)
        if !rows.isEmpty && rooms.isEmpty { throw ParseError.unrecognized }
        return rooms.sorted { $0.roomName < $1.roomName }
    }

    static func parseEmptyRoom(_ row: [String: Any]) -> EmptyRoom? {
        guard let name = ZhengfangScheduleParser.string(
            row, ["cdmc", "jsmc", "roomName", "name"]
        ) else { return nil }
        let building = ZhengfangScheduleParser.string(row, ["jxlmc", "building", "lh"])
        return EmptyRoom(
            id: [building ?? "", name].joined(separator: "|"),
            roomName: name,
            building: building,
            campus: ZhengfangScheduleParser.string(row, ["xqmc", "campus"]),
            seats: ZhengfangScheduleParser.string(row, ["zws", "seats", "rn"])
                .flatMap { Int($0) },
            roomType: ZhengfangScheduleParser.string(row, ["cdlbmc", "jslx", "roomType"])
        )
    }

    // MARK: - 工具

    private static func rows(from data: Data) throws -> [[String: Any]] {
        if ZhengfangScheduleParser.looksLikeHTML(data) {
            throw ParseError.htmlResponse
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let rows = ZhengfangScheduleParser.extractRows(from: object)
        else { throw ParseError.unrecognized }
        return rows
    }

    private static func double(_ row: [String: Any], _ keys: [String]) -> Double? {
        guard let text = ZhengfangScheduleParser.string(row, keys) else { return nil }
        return Double(text)
    }
}
