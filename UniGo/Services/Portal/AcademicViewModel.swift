import Foundation

/// 成绩 / 考试 / 空教室页状态：页面抓取优先展示，
/// 接口同步兜底；失败带可复制脱敏诊断。
/// 考试结果落本地缓存供首页/小组件倒计时（只含课程与时间地点）。
@MainActor
final class AcademicViewModel: ObservableObject {
    @Published var term: AcademicTerm = AcademicTerm.current()
    @Published private(set) var grades: [GradeRecord] = []
    @Published private(set) var exams: [ExamRecord] = []
    @Published private(set) var emptyRooms: [EmptyRoom] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    /// 可一键复制的脱敏诊断（接口或页面抓取失败时）
    @Published private(set) var diagnosticText: String?
    /// 数据来源标注，如「页面抓取」「接口同步」
    @Published private(set) var sourceLabel: String?

    private let service = ZhengfangPortalService()

    var isLoggedIn: Bool { service.isLoggedIn }

    var termOptions: [AcademicTerm] {
        var options = AcademicTerm.current().neighbors()
        if !options.contains(term) { options.append(term) }
        return options.sorted { ($0.xnm, $0.xqm) < ($1.xnm, $1.xqm) }
    }

    init() {
        exams = ExamCache.load()
    }

    // MARK: - 接口同步（兜底路线）

    func fetchGrades() async {
        await run(feature: "成绩") {
            grades = try await service.fetchGrades(term: term)
        }
    }

    func fetchExams() async {
        await run(feature: "考试") {
            exams = try await service.fetchExams(term: term)
            ExamCache.save(exams)
            Self.updateWidgetExam(exams)
            rescheduleReminders()
        }
    }

    func fetchEmptyRooms(query: EmptyRoomQuery) async {
        await run(feature: "空教室") {
            emptyRooms = try await service.fetchEmptyRooms(term: term, query: query)
        }
    }

    private func run(feature: String, _ work: () async throws -> Void) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            try await work()
            errorMessage = nil
            diagnosticText = nil
            sourceLabel = "接口同步 · \(term.label)"
        } catch let error as AcademicFetchError {
            errorMessage = error.message
            diagnosticText = error.diagnosticText
        } catch ServiceError.notLoggedIn {
            errorMessage = "未登录或登录已失效：请先登录 WebVPN，或改用「页面导入」在教务页面里抓取"
            diagnosticText = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "\(feature)查询失败，请稍后再试"
            let diagnostics = service.lastDiagnostics
            diagnosticText = diagnostics.isEmpty
                ? nil
                : diagnostics.map(\.text).joined(separator: "\n---\n")
        }
    }

    // MARK: - 页面抓取结果接入

    func applyImportedGrades(_ imported: [GradeRecord]) {
        grades = imported
        errorMessage = nil
        diagnosticText = nil
        sourceLabel = "页面抓取 · \(term.label)"
    }

    func applyImportedExams(_ imported: [ExamRecord]) {
        exams = imported
        ExamCache.save(imported)
        Self.updateWidgetExam(imported)
        rescheduleReminders()
        errorMessage = nil
        diagnosticText = nil
        sourceLabel = "页面抓取 · \(term.label)"
    }

    func applyImportedEmptyRooms(_ imported: [EmptyRoom]) {
        emptyRooms = imported
        errorMessage = nil
        diagnosticText = nil
        sourceLabel = "页面抓取"
    }

    func applyCaptureFailure(message: String, diagnostic: String) {
        errorMessage = message
        diagnosticText = diagnostic
    }

    /// 考试变更后重排提醒包（总开关关闭时调度器只清旧提醒）。
    private func rescheduleReminders() {
        let courses = (ScheduleCache.load()?.courses ?? []) + ManualCourseStore.load()
        Task {
            await CourseReminderScheduler.reschedule(
                courses: courses,
                semesterStart: AcademicCalendar.semesterStartDate,
                exams: exams
            )
        }
    }

    static func updateWidgetExam(_ exams: [ExamRecord]) {
        var snapshot = WidgetSharedStore.read()
        if let next = ExamRecord.nextUpcoming(in: exams) {
            snapshot.nextExamName = next.courseName
            snapshot.nextExamDate = next.startDate
        } else {
            snapshot.nextExamName = nil
            snapshot.nextExamDate = nil
        }
        snapshot.updatedAt = Date()
        WidgetSharedStore.write(snapshot)
    }
}

/// 考试安排本地缓存（首页/小组件倒计时数据源）。
enum ExamCache {
    private static let key = "portal.examsCache"

    static func save(_ exams: [ExamRecord]) {
        guard let data = try? JSONEncoder().encode(exams) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func load() -> [ExamRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let exams = try? JSONDecoder().decode([ExamRecord].self, from: data)
        else { return [] }
        return exams
    }
}
