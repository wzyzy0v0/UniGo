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

    @Published var term: AcademicTerm {
        didSet { if term != oldValue { Task { await refresh() } } }
    }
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
            NextCourseFinder.updateWidget(courses: courses)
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
            NextCourseFinder.updateWidget(courses: courses)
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
            ScheduleCache.save(courses: fetched, term: term)
            NextCourseFinder.updateWidget(courses: fetched)
        } catch ServiceError.notLoggedIn {
            // 保留缓存展示，提示重登；不清空课表。
            sessionExpired = true
            errorMessage = "登录已过期，重新登录后可同步最新课表"
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "课表同步失败，请稍后再试"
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
        ScheduleCache.clear()
        NextCourseFinder.updateWidget(courses: [])
    }

    // MARK: - 派生数据

    var todayWeekday: Int { AcademicCalendar.weekday() }

    /// 今日课程（按当前教学周过滤，节次排序）
    var todayCourses: [Course] {
        courses
            .filter { $0.weekday == todayWeekday && $0.isActive(inWeek: currentWeek) }
            .sorted { $0.startPeriod < $1.startPeriod }
    }

    /// 所选周的课程
    func courses(inWeek week: Int) -> [Course] {
        courses.filter { $0.isActive(inWeek: week) }
    }

    var nextCourse: NextCourseFinder.NextCourse? {
        NextCourseFinder.next(in: courses, semesterStart: semesterStart)
    }

    var termOptions: [AcademicTerm] {
        // 以当前学期为中心给前后各一学期；已选学期不在其中时并入。
        var options = AcademicTerm.current().neighbors()
        if !options.contains(term) { options.append(term) }
        return options.sorted { ($0.xnm, $0.xqm) < ($1.xnm, $1.xqm) }
    }

    var lastFetchedLabel: String? {
        guard let lastFetchedAt else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return "上次同步 \(formatter.string(from: lastFetchedAt))"
    }
}
