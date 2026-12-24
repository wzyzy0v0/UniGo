import Foundation

/// 教务扩展（成绩 / 考试 / 空教室）模型与脱敏诊断。
///
/// 接口路径、gnmkdm、字段名均为正方 jwglxt 常见形态假设，
/// 未经江苏科技大学教务真机校准；页面抓取路线优先，
/// 接口路线兜底。失败时诊断文本可一键复制回传校准，
/// 诊断不含 Cookie、学号、姓名与任何令牌。

// MARK: - 脱敏诊断

/// 一次教务请求的脱敏诊断：路线、HTTP 状态、最终域名路径、
/// 业务码、响应大小与响应前若干字符的脱敏摘要。
struct PortalDiagnostic: Identifiable {
    var id = UUID()
    /// 功能名，如「课表」「成绩」
    var feature: String
    /// 路线标签（WebVPN / 直连基址的域名+路径，不含查询串）
    var route: String
    var httpStatus: Int?
    /// 最终 URL 的域名+路径（不含查询串，避免 ticket 等参数外泄）
    var finalHostPath: String?
    var businessCode: String?
    var responseBytes: Int?
    /// 响应前若干字符的脱敏摘要
    var snippet: String?
    /// 本次尝试的结论（成功 / 失败原因）
    var outcome: String

    var text: String {
        var lines = ["[\(feature)] 路线：\(route)"]
        if let httpStatus { lines.append("HTTP：\(httpStatus)") }
        if let finalHostPath { lines.append("最终地址：\(finalHostPath)") }
        if let businessCode { lines.append("业务码：\(businessCode)") }
        if let responseBytes { lines.append("响应大小：\(responseBytes) 字节") }
        lines.append("结果：\(outcome)")
        if let snippet, !snippet.isEmpty {
            lines.append("响应摘要（脱敏）：\(snippet)")
        }
        return lines.joined(separator: "\n")
    }

    /// URL 只保留 scheme://host/path，查询串整段丢弃。
    static func hostPath(of url: URL?) -> String? {
        guard let url, let host = url.host else { return nil }
        let scheme = url.scheme ?? "https"
        return "\(scheme)://\(host)\(url.path)"
    }

    /// 基址字符串同样只保留域名+路径。
    static func hostPath(ofBase base: String) -> String {
        hostPath(of: URL(string: base)) ?? "（地址无法解析）"
    }

    /// 响应摘要：截断 + LogRedactor 脱敏 + 长数字串（学号/证件号）打码。
    static func redactedSnippet(from data: Data, limit: Int = 300) -> String {
        let raw = String(data: data.prefix(4096), encoding: .utf8) ?? "（非 UTF-8 响应）"
        var text = LogRedactor.mask(raw)
        text = text.replacingOccurrences(
            of: #"\d{6,}"#, with: "***", options: .regularExpression
        )
        text = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if text.count > limit {
            text = String(text.prefix(limit)) + "…"
        }
        return text
    }
}

/// 教务扩展请求的失败：展示文案 + 可复制的脱敏诊断。
struct AcademicFetchError: LocalizedError {
    var message: String
    var diagnostics: [PortalDiagnostic]

    var errorDescription: String? { message }

    var diagnosticText: String {
        diagnostics.map(\.text).joined(separator: "\n---\n")
    }
}

// MARK: - 成绩

struct GradeRecord: Identifiable, Codable, Equatable {
    var id: String
    var courseName: String
    var courseCode: String?
    /// 学分
    var credit: Double?
    /// 成绩原文（分数或等级，如 "92" / "优秀"）
    var scoreText: String
    /// 数值成绩（等级制时为 nil）
    var scoreValue: Double?
    /// 绩点
    var gradePoint: Double?
    /// 课程性质，如必修/选修
    var courseNature: String?
    /// 考试性质，如正常考试/补考
    var examNature: String?
}

enum GradeSummary {
    /// 学分加权平均绩点：只统计同时有学分与绩点的课程。
    static func weightedGPA(_ grades: [GradeRecord]) -> Double? {
        var weighted = 0.0
        var credits = 0.0
        for grade in grades {
            guard let credit = grade.credit, credit > 0,
                  let point = grade.gradePoint else { continue }
            weighted += credit * point
            credits += credit
        }
        guard credits > 0 else { return nil }
        return weighted / credits
    }

    static func totalCredits(_ grades: [GradeRecord]) -> Double {
        grades.compactMap(\.credit).reduce(0, +)
    }

    /// 学分加权平均分：只统计数值成绩。
    static func weightedScore(_ grades: [GradeRecord]) -> Double? {
        var weighted = 0.0
        var credits = 0.0
        for grade in grades {
            guard let credit = grade.credit, credit > 0,
                  let score = grade.scoreValue else { continue }
            weighted += credit * score
            credits += credit
        }
        guard credits > 0 else { return nil }
        return weighted / credits
    }
}

// MARK: - 考试

struct ExamRecord: Identifiable, Codable, Equatable {
    var id: String
    var courseName: String
    /// 考试时间原文，如 "2027-01-08(09:00-11:00)"
    var timeText: String
    /// 解析出的开考时间（解析失败为 nil，只展示原文）
    var startDate: Date?
    var endDate: Date?
    var location: String
    var seat: String?
    var examName: String?

    /// 距开考的天数（向上取整，WakeUp 式倒计时用）；已开考为 nil。
    func daysUntil(from now: Date = Date()) -> Int? {
        guard let startDate, startDate > now else { return nil }
        let seconds = startDate.timeIntervalSince(now)
        return Int(ceil(seconds / 86400))
    }

    /// 最近一场未开考的考试。
    static func nextUpcoming(
        in exams: [ExamRecord], from now: Date = Date()
    ) -> ExamRecord? {
        exams
            .filter { ($0.startDate ?? .distantPast) > now }
            .min { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
    }
}

// MARK: - 空教室

struct EmptyRoom: Identifiable, Codable, Equatable {
    var id: String
    var roomName: String
    var building: String?
    var campus: String?
    /// 座位数
    var seats: Int?
    var roomType: String?
}

/// 空教室查询条件（从简：周次 / 星期 / 节次）。
struct EmptyRoomQuery: Equatable {
    var week: Int
    var weekday: Int
    var startPeriod: Int
    var endPeriod: Int
}
