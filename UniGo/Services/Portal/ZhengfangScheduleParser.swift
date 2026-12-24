import Foundation

/// 正方 jwglxt 课表响应解析（容错优先）。
///
/// 待实测：以下字段名按正方 jwglxt 学生课表查询
/// （kbcx/xskbcx_cxXsKb.html）的常见返回结构编写，未经
/// 江苏科技大学教务系统实测。常见形态：
///   { "kbList": [ { "kcmc": 课程名, "xm": 教师, "cdmc": 地点,
///                   "xqj": "1", "jcs": "3-4", "zcd": "1-16周", ... } ],
///     "xsxx": { ... } }
/// 解析对字段别名、数字/字符串混写、周次文本格式做容错；
/// 顶层也兼容直接数组、data/list 包裹。实测后若字段不符，
/// 只需在此文件增补别名。
enum ZhengfangScheduleParser {

    enum ParseError: Error {
        /// 返回的是 HTML（多半被重定向到登录页或无权限页）
        case htmlResponse
        /// JSON 结构无法识别
        case unrecognized
    }

    static func parse(data: Data) throws -> [Course] {
        if looksLikeHTML(data) { throw ParseError.htmlResponse }
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw ParseError.unrecognized
        }
        guard let rows = extractRows(from: object) else {
            throw ParseError.unrecognized
        }
        let courses = rows.compactMap(parseCourse)
        // 有行但一行都解析不出，视为结构不符，交给上层报错而非显示空课表。
        if !rows.isEmpty && courses.isEmpty { throw ParseError.unrecognized }
        return courses.sorted {
            ($0.weekday, $0.startPeriod, $0.name) < ($1.weekday, $1.startPeriod, $1.name)
        }
    }

    static func looksLikeHTML(_ data: Data) -> Bool {
        guard let text = String(data: data.prefix(512), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        else { return false }
        return text.hasPrefix("<!doctype") || text.hasPrefix("<html") || text.hasPrefix("<")
    }

    // MARK: - 顶层结构

    static func extractRows(from object: Any) -> [[String: Any]]? {
        if let array = object as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }
        guard let dict = object as? [String: Any] else { return nil }
        // 正方常见：kbList；其他部署可能用 list / data / rows / items
        for key in ["kbList", "list", "data", "rows", "items", "sjkList"] {
            if let array = dict[key] as? [Any] {
                return array.compactMap { $0 as? [String: Any] }
            }
            if let nested = dict[key] as? [String: Any],
               let rows = extractRows(from: nested) {
                return rows
            }
        }
        return nil
    }

    // MARK: - 单条课程

    private static func parseCourse(_ row: [String: Any]) -> Course? {
        guard let name = string(row, ["kcmc", "kcmcMc", "courseName", "name"]),
              !name.isEmpty
        else { return nil }

        guard let weekday = parseWeekday(row) else { return nil }
        let periods = parsePeriods(row)
        let weeksText = string(row, ["zcd", "zcmc", "weeks", "weekText"]) ?? ""
        let weeks = parseWeeks(weeksText)

        let teacher = string(row, ["xm", "jsxm", "teacher"]) ?? ""
        let location = string(row, ["cdmc", "jxdd", "location", "room"]) ?? ""
        let courseCode = string(row, ["kch", "kchId", "courseCode"])
        let className = string(row, ["jxbmc", "jxb", "className"])

        // 同一门课不同时段在 kbList 里是多行，用时段拼稳定 id，
        // 避免刷新后 SwiftUI 列表身份漂移。
        let id = [
            courseCode ?? name,
            "\(weekday)",
            "\(periods.start)-\(periods.end)",
            weeksText,
            location,
        ].joined(separator: "|")

        return Course(
            id: id,
            name: name,
            teacher: teacher,
            location: location,
            weekday: weekday,
            startPeriod: periods.start,
            endPeriod: periods.end,
            weeks: weeks,
            weeksText: weeksText.isEmpty ? nil : weeksText,
            courseCode: courseCode,
            className: className
        )
    }

    private static func parseWeekday(_ row: [String: Any]) -> Int? {
        if let raw = string(row, ["xqj", "weekday", "xq"]), let value = Int(raw),
           (1...7).contains(value) {
            return value
        }
        // xqjmc 形如「星期一」「周三」
        if let text = string(row, ["xqjmc", "xqmc"]) {
            let map: [(String, Int)] = [
                ("一", 1), ("二", 2), ("三", 3), ("四", 4),
                ("五", 5), ("六", 6), ("日", 7), ("天", 7),
            ]
            for (word, value) in map where text.contains(word) {
                return value
            }
        }
        return nil
    }

    /// 节次：jcs 形如 "3-4"；jc 形如 "3-4节"；也有拆成 qssj/jssj 的部署。
    static func parsePeriods(_ row: [String: Any]) -> (start: Int, end: Int) {
        if let text = string(row, ["jcs", "jc", "periods"]),
           let periods = parsePeriodText(text) {
            return periods
        }
        let start = string(row, ["qssj", "startPeriod"]).flatMap(Int.init) ?? 1
        let end = string(row, ["jssj", "endPeriod"]).flatMap(Int.init) ?? start
        return (start, max(start, end))
    }

    /// 节次文本解析："1-2节"、"第1-2节"、"0102"（四位补零）、"3"。
    static func parsePeriodText(_ text: String) -> (start: Int, end: Int)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // 四位补零形态 0102 = 第 1-2 节（无分隔符且恰好 4 位数字）。
        if trimmed.count == 4, trimmed.allSatisfy({ $0.isNumber }),
           let start = Int(trimmed.prefix(2)), let end = Int(trimmed.suffix(2)),
           start >= 1, end >= start {
            return (start, end)
        }
        let numbers = integers(in: trimmed)
        guard let first = numbers.first, first >= 1 else { return nil }
        if numbers.count >= 2 {
            return (min(first, numbers[1]), max(first, numbers[1]))
        }
        return (first, first)
    }

    /// 周次文本：如 "1-16周"、"1-8周,10-16周"、"2-16周(双)"、"1,3,5周"。
    /// 解析失败返回空数组，UI 按「每周都有」处理并展示原文。
    static func parseWeeks(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        var weeks = Set<Int>()
        let segments = text
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .split(separator: ",")
        for segment in segments {
            let part = String(segment)
            let oddOnly = part.contains("单")
            let evenOnly = part.contains("双")
            let numbers = integers(in: part)
            guard let first = numbers.first else { continue }
            if numbers.count >= 2, part.contains("-") || part.contains("~") {
                for week in first...max(first, numbers[1]) {
                    if oddOnly && week % 2 == 0 { continue }
                    if evenOnly && week % 2 == 1 { continue }
                    weeks.insert(week)
                }
            } else {
                weeks.insert(first)
            }
        }
        return weeks.sorted()
    }

    // MARK: - 工具

    static func string(_ row: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let value = row[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let value = row[key] as? NSNumber {
                return value.stringValue
            }
        }
        return nil
    }

    static func integers(in text: String) -> [Int] {
        var result: [Int] = []
        var current = ""
        for character in text {
            if character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                if let value = Int(current) { result.append(value) }
                current = ""
            }
        }
        if let value = Int(current) { result.append(value) }
        return result
    }
}
