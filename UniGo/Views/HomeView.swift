import SwiftUI
import UIKit

/// 今日首页：下一节课大卡、今日时间轴、余额卡、热水/校园码快捷。
/// 课程数据读课表缓存 + 手动课程（与课表页同一口径），
/// 不在此页发起教务请求；无缓存时引导去课表页导入/登录。
struct HomeView: View {
    @ObservedObject private var quzhi = QuzhiService.shared
    @State private var snapshot = WidgetSharedStore.read()
    @State private var showingManualOpenHint = false
    @State private var todayCourses: [Course] = []
    @State private var nextCourse: NextCourseFinder.NextCourse?
    @State private var nextExam: ExamRecord?
    @State private var scheduleUpdatedAt: Date?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let next = nextCourse {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                next.isOngoing ? "正在上课" : "下一节课",
                                systemImage: next.isOngoing
                                    ? "play.circle.fill" : "clock"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Text(next.course.name)
                                .font(.title3.weight(.semibold))
                            Text(NextCourseFinder.timeLabel(for: next))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let start = PeriodSchedule.startDate(
                                period: next.course.startPeriod, on: next.date
                            ) {
                                Text("开始时间 \(timeText(start))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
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

                Section("校园卡余额") {
                    if let balance = snapshot.ecardBalance {
                        LabeledContent("余额", value: balance)
                    } else {
                        Label("打开科港 ecard 后显示余额", systemImage: "creditcard")
                            .foregroundStyle(.secondary)
                    }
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
                                    : (quzhi.balanceYuan.map { String(format: "¥%.2f", $0) } ?? "—")
                            )
                        } else {
                            Label("宿舍热水", systemImage: "drop")
                        }
                    }
                }
                Section("校园卡") {
                    if EcardTokenStore.hasValidToken {
                        NavigationLink {
                            EcardView()
                        } label: {
                            Label("校园码", systemImage: "qrcode")
                        }
                    } else {
                        Button {
                            showingManualOpenHint = true
                        } label: {
                            Label("校园码", systemImage: "qrcode")
                        }
                    }
                    NavigationLink {
                        EcardView()
                    } label: {
                        Label("科港 ecard", systemImage: "creditcard")
                    }
                }
            }
            .navigationTitle("UniGo")
            .refreshable {
                if quzhi.isLoggedIn { await quzhi.refreshAll() }
                reloadToday()
            }
            .onAppear { reloadToday() }
            .alert("打开校园码", isPresented: $showingManualOpenHint) {
                Button("复制链接并打开微信") {
                    EcardMiniProgram.openCampusCode { _ in }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(EcardMiniProgram.guideText)
            }
        }
    }

    // MARK: - 今日数据（缓存 + 手动课程，不发教务请求）

    private func reloadToday() {
        snapshot = WidgetSharedStore.read()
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
