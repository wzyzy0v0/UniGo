import SwiftUI
import UIKit

/// 今日首页：学期概览（教学周/学期/假期倒计时）、下一节课大卡、
/// 今日时间轴、考试倒计时、热水（趣智余额）/应用中心快捷。
/// 门户一卡通余额与借阅不进首页（张家港不互通，2026-12-25 用户定）。
/// 课程数据读课表缓存 + 手动课程（与课表页同一口径），
/// 不在此页发起教务请求；无缓存时引导去课表页导入/登录。
struct HomeView: View {
    @ObservedObject private var quzhi = QuzhiService.shared
    @State private var todayCourses: [Course] = []
    @State private var nextCourse: NextCourseFinder.NextCourse?
    @State private var nextExam: ExamRecord?
    @State private var scheduleUpdatedAt: Date?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let next = nextCourse {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(
                                next.isOngoing ? "正在上课" : "下一节课",
                                systemImage: next.isOngoing
                                    ? "play.circle.fill" : "clock"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            Text(next.course.name)
                                .font(.title.weight(.bold))
                            Text(NextCourseFinder.timeLabel(for: next))
                                .font(.body)
                            if !next.course.teacher.isEmpty {
                                Label(next.course.teacher, systemImage: "person")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if let start = PeriodSchedule.startDate(
                                period: next.course.startPeriod, on: next.date
                            ) {
                                Text(countdownText(start: start, ongoing: next.isOngoing))
                                    .font(.headline)
                                    .foregroundStyle(Color.accentColor)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 8)
                    } else if todayCourses.isEmpty {
                        Label("今日无课，或尚未导入课表", systemImage: "calendar")
                            .foregroundStyle(.secondary)
                    }
                    if let exam = nextExam, let days = exam.daysUntil() {
                        Label(
                            "\(exam.courseName) · \(days) 天后考试",
                            systemImage: "pencil.and.list.clipboard"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                    }
                    if let scheduleUpdatedAt {
                        Text("课表更新于 \(updatedText(scheduleUpdatedAt))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("今日课程")
                }

                if !todayCourses.isEmpty {
                    Section("今日时间轴") {
                        ForEach(todayCourses) { course in
                            HStack(spacing: 12) {
                                VStack(spacing: 1) {
                                    Text(periodTimeText(course.startPeriod))
                                        .font(.subheadline.weight(.medium))
                                        .monospacedDigit()
                                    Text(course.periodLabel)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 64, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(course.name)
                                        if course.isManual == true {
                                            Text("手动")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        if course.isPendingSelection == true {
                                            Text("待筛选")
                                                .font(.caption2)
                                                .foregroundStyle(.red)
                                        }
                                    }
                                    if !course.location.isEmpty {
                                        Text(course.location)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if isOngoing(course) {
                                    Text("上课中")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }

                Section("学期概览") {
                    LabeledContent("学期", value: AcademicTerm.current().label)
                    LabeledContent("教学周", value: teachingWeekLabel)
                    if let next = HolidayCalendar.nextHoliday() {
                        LabeledContent(
                            "假期",
                            value: next.daysUntil == 0
                                ? "\(next.holiday.name)假期中"
                                : "\(next.holiday.name) · \(next.daysUntil) 天后"
                        )
                    }
                    Text("教学周按开学日期推算、放假安排待与正式通知核对，"
                        + "以学校通知为准。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("热水") {
                    NavigationLink {
                        WaterView()
                    } label: {
                        if quzhi.isLoggedIn {
                            LabeledContent(
                                "宿舍热水",
                                value: quzhi.isWaterRunning
                                    ? "用水进行中"
                                    : (quzhi.balanceYuan.map {
                                        String(format: "¥%.2f", $0)
                                    } ?? "—")
                            )
                        } else {
                            Label("宿舍热水", systemImage: "drop")
                        }
                    }
                }
                Section("应用中心") {
                    NavigationLink {
                        AppCenterView()
                    } label: {
                        Label("全部应用", systemImage: "square.grid.2x2")
                    }
                }
            }
            .navigationTitle("UniGo")
            .refreshable {
                if quzhi.isLoggedIn { await quzhi.refreshAll() }
                reloadToday()
            }
            .onAppear { reloadToday() }
        }
    }

    private func countdownText(start: Date, ongoing: Bool) -> String {
        if ongoing { return "正在上课 · \(timeText(start)) 开始" }
        let minutes = Int(start.timeIntervalSinceNow / 60)
        if minutes < 60 { return "\(max(minutes, 0)) 分钟后开始 · \(timeText(start))" }
        if minutes < 24 * 60 {
            return "\(minutes / 60) 小时 \(minutes % 60) 分钟后开始 · \(timeText(start))"
        }
        return "\(minutes / (24 * 60)) 天后开始 · \(timeText(start))"
    }

    private var teachingWeekLabel: String {
        let week = AcademicCalendar.weekNumber()
        if week > AcademicCalendar.maxWeek {
            return "假期中（或学期已结束）"
        }
        return "第 \(week) 周"
    }

    // MARK: - 今日数据（缓存 + 手动课程，不发教务请求）

    private func reloadToday() {
        let cache = ScheduleCache.load()
        let courses = (cache?.courses ?? []) + ManualCourseStore.load()
        scheduleUpdatedAt = cache?.fetchedAt
        let week = AcademicCalendar.weekNumber()
        let weekday = AcademicCalendar.weekday()
        todayCourses = courses
            .filter { $0.weekday == weekday && $0.isActive(inWeek: week) }
            .sorted { $0.startPeriod < $1.startPeriod }
        nextCourse = NextCourseFinder.next(in: courses)
        nextExam = ExamRecord.nextUpcoming(in: ExamCache.load())
    }

    private func isOngoing(_ course: Course) -> Bool {
        let now = Date()
        guard let start = PeriodSchedule.startDate(period: course.startPeriod, on: now),
              let end = PeriodSchedule.endDate(period: course.endPeriod, on: now)
        else { return false }
        return start <= now && now < end
    }

    private func periodTimeText(_ period: Int) -> String {
        guard let date = PeriodSchedule.startDate(period: period, on: Date())
        else { return "--:--" }
        return timeText(date)
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func updatedText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(date)
            ? "HH:mm" : "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
