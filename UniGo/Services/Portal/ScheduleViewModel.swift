import Foundation

/// 课表页状态：缓存先行、登录后刷新、会话过期引导重登。
@MainActor
final class ScheduleViewModel: ObservableObject {
    @Published private(set) var courses: [Course] = []
    @Published private(set) var isLoggedIn: Bool
    @Published private(set) var isLoading = false
    @Published private(set) var lastFetchedAt: Date?
    /// 展示用错误文案（nil 表示无错误）
    @Published var errorMessage: String?
    /// 会话已过期，需要重新走官方登录页
    @Published private(set) var sessionExpired = false
    /// 同步失败的可复制脱敏诊断（路线/状态码/最终域名路径/响应摘要）
    @Published private(set) var diagnosticText: String?
    /// 手动添加的课程（本地存储，与同步课表合并展示）
    @Published private(set) var manualCourses: [Course] = ManualCourseStore.load()
    /// 上课提醒开关与提前分钟数（持久化见 CourseReminderScheduler）
    @Published var remindersEnabled: Bool = CourseReminderScheduler.isEnabled {
        didSet {
            CourseReminderScheduler.isEnabled = remindersEnabled
            Task { await rescheduleReminders() }
        }
    }
    @Published var reminderMinutes: Int = CourseReminderScheduler.minutesBefore {
        didSet {
            CourseReminderScheduler.minutesBefore = reminderMinutes
            Task { await rescheduleReminders() }
        }
    }

    @Published var term: AcademicTerm {
        didSet {
            if term != oldValue && !suppressTermRefresh {
                Task { await refresh() }
            }
        }
    }
    /// 导入保存时改学期不触发接口同步，避免覆盖刚导入的课表。
    private var suppressTermRefresh = false
    /// 当前教学周（按开学日期推算）
    @Published private(set) var currentWeek: Int
    /// 网格正在查看的周
    @Published var selectedWeek: Int
    /// 开学日期（第一周周一），修改即存 UserDefaults 并重算周次
    @Published var semesterStart: Date {
        didSet {
            AcademicCalendar.semesterStartDate = semesterStart
            currentWeek = AcademicCalendar.weekNumber(start: semesterStart)
            selectedWeek = currentWeek
            NextCourseFinder.updateWidget(courses: allCourses)
        }
    }

    private let service: ZhengfangPortalService
    private var hasLoaded = false

    init(service: ZhengfangPortalService = ZhengfangPortalService()) {
        self.service = service
        self.isLoggedIn = service.isLoggedIn
        let start = AcademicCalendar.semesterStartDate
        self.semesterStart = start
        let week = AcademicCalendar.weekNumber(start: start)
        self.currentWeek = week
        self.selectedWeek = week

        // 缓存先行：离线或会话过期也能看上次课表。
        if let cache = ScheduleCache.load() {
            self.courses = cache.courses
            self.lastFetchedAt = cache.fetchedAt
            self.term = cache.term
        } else {
            self.term = AcademicTerm.current()
        }
    }

    /// 页面出现时调用：有登录态就刷新一次，无登录态只展示缓存。
    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        isLoggedIn = service.isLoggedIn
        if isLoggedIn {
            await refresh()
        } else if !courses.isEmpty {
            NextCourseFinder.updateWidget(courses: allCourses)
        }
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoggedIn = service.isLoggedIn
        guard isLoggedIn else {
            if courses.isEmpty { errorMessage = nil }
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await service.fetchSchedule(term: term)
            courses = fetched
            lastFetchedAt = Date()
            sessionExpired = false
            errorMessage = nil
            diagnosticText = nil
            ScheduleCache.save(courses: fetched, term: term)
            NextCourseFinder.updateWidget(courses: allCourses)
            await rescheduleReminders()
        } catch ServiceError.notLoggedIn {
            // 保留缓存展示，提示重登；不清空课表。
            sessionExpired = true
            errorMessage = "登录已过期，重新登录后可同步最新课表"
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "课表同步失败，请稍后再试"
            let diagnostics = service.lastDiagnostics
            diagnosticText = diagnostics.isEmpty
                ? nil
                : diagnostics.map(\.text).joined(separator: "\n---\n")
        }
    }

    /// 官方登录页登录成功后调用：刷新登录态并立即同步课表。
    func loginDidSucceed() async {
        isLoggedIn = service.isLoggedIn
        sessionExpired = false
        errorMessage = nil
        hasLoaded = true
        await refresh()
    }

    func logout() {
        service.logout()
        isLoggedIn = false
        sessionExpired = false
        errorMessage = nil
        courses = []
        lastFetchedAt = nil
        diagnosticText = nil
        ScheduleCache.clear()
        // 手动课程是本地数据，退出登录不删除。
        NextCourseFinder.updateWidget(courses: manualCourses)
        Task { await rescheduleReminders() }
    }

    // MARK: - 派生数据

    var todayWeekday: Int { AcademicCalendar.weekday() }

    /// 同步课表 + 手动课程合并（展示口径）
    var allCourses: [Course] { courses + manualCourses }

    /// 今日课程（按当前教学周过滤，节次排序）
    var todayCourses: [Course] {
        allCourses
            .filter { $0.weekday == todayWeekday && $0.isActive(inWeek: currentWeek) }
            .sorted { $0.startPeriod < $1.startPeriod }
    }

    /// 所选周的课程
    func courses(inWeek week: Int) -> [Course] {
        allCourses.filter { $0.isActive(inWeek: week) }
    }

    var nextCourse: NextCourseFinder.NextCourse? {
        NextCourseFinder.next(in: allCourses, semesterStart: semesterStart)
    }

    var termOptions: [AcademicTerm] {
        // 以当前学期为中心给前后各一学期；已选学期不在其中时并入。
        var options = AcademicTerm.current().neighbors()
        if !options.contains(term) { options.append(term) }
        return options.sorted { ($0.xnm, $0.xqm) < ($1.xnm, $1.xqm) }
    }

    // MARK: - 导入保存（页面抓取 / 门户日程 / 文件导入，预览确认后调用）

    enum ImportMode {
        /// 替换同步课表（教务完整课表导入）
        case replace
        /// 与现有课表按课程名+星期+节次去重合并（门户日程/文件导入，
        /// 不覆盖已有完整学期课表）
        case merge
        /// 全部追加（重复时段也保留，id 自动去冲突）
        case append
    }

    func importCourses(_ imported: [Course], term importedTerm: AcademicTerm, mode: ImportMode) {
        switch mode {
        case .replace:
            courses = imported
        case .merge:
            var merged = courses
            let existingKeys = Set(courses.map(\.mergeKey))
            for course in imported where !existingKeys.contains(course.mergeKey) {
                merged.append(course)
            }
            courses = merged
        case .append:
            var appended = courses
            var existingIDs = Set(courses.map(\.id))
            for var course in imported {
                if existingIDs.contains(course.id) {
                    course.id = course.id + "|append|\(UUID().uuidString)"
                }
                existingIDs.insert(course.id)
                appended.append(course)
            }
            courses = appended
        }
        suppressTermRefresh = true
        term = importedTerm
        suppressTermRefresh = false
        lastFetchedAt = Date()
        errorMessage = nil
        diagnosticText = nil
        sessionExpired = false
        isLoggedIn = service.isLoggedIn
        ScheduleCache.save(courses: courses, term: importedTerm)
        NextCourseFinder.updateWidget(courses: allCourses)
        Task { await rescheduleReminders() }
    }

    /// 与现有课表时段冲突的导入课程数（预览提示用，借鉴 Sleepy 预览冲突）。
    func conflictCount(for imported: [Course]) -> Int {
        imported.filter { candidate in
            allCourses.contains {
                $0.weekday == candidate.weekday
                    && $0.startPeriod <= candidate.endPeriod
                    && candidate.startPeriod <= $0.endPeriod
                    && $0.mergeKey != candidate.mergeKey
            }
        }.count
    }

    // MARK: - 手动课程

    func addManualCourse(_ course: Course) {
        var course = course
        course.isManual = true
        manualCourses.append(course)
        persistManualCourses()
    }

    func updateManualCourse(_ course: Course) {
        guard let index = manualCourses.firstIndex(where: { $0.id == course.id })
        else { return }
        var course = course
        course.isManual = true
        manualCourses[index] = course
        persistManualCourses()
    }

    func deleteManualCourse(id: String) {
        manualCourses.removeAll { $0.id == id }
        persistManualCourses()
    }

    private func persistManualCourses() {
        ManualCourseStore.save(manualCourses)
        NextCourseFinder.updateWidget(courses: allCourses)
        Task { await rescheduleReminders() }
    }

    // MARK: - 上课提醒

    func rescheduleReminders() async {
        await CourseReminderScheduler.reschedule(
            courses: allCourses, semesterStart: semesterStart,
            exams: ExamCache.load()
        )
    }

    /// 开启提醒前请求授权；被拒时回滚开关并提示。
    func setRemindersEnabled(_ enabled: Bool) async {
        if enabled {
            let granted = await CourseReminderScheduler.requestAuthorization()
            if !granted {
                errorMessage = "通知未授权，请在系统设置里允许 UniGo 通知后再开启上课提醒"
                remindersEnabled = false
                return
            }
        }
        remindersEnabled = enabled
    }

    var lastFetchedLabel: String? {
        guard let lastFetchedAt else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(lastFetchedAt)
            ? "HH:mm" : "M月d日 HH:mm"
        return "课表更新于 \(formatter.string(from: lastFetchedAt))（同步失败时保留旧数据）"
    }
}
