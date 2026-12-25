import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 课表：官方 CAS 页登录后原生同步教务课表，本地缓存离线可看。
/// 内容层用标准材质与语义色，课程块用系统色区分，不做满屏玻璃。
struct ScheduleView: View {
    @StateObject private var viewModel = ScheduleViewModel()
    @State private var mode: Mode = .week
    @State private var showLogin = false
    @State private var showSettings = false
    @State private var selectedCourse: Course?
    @State private var showScheduleImport = false
    @State private var showPortalImport = false
    @State private var showTextImport = false
    @State private var showFileImporter = false
    @State private var fileImportCourses: [Course] = []
    @State private var showManualAdd = false
    @State private var editingManual: Course?
    @State private var exportFileURL: URL?
    @State private var copiedDiagnostic = false

    private enum Mode: String, CaseIterable {
        case today = "今日"
        case week = "本周"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("视图", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                academicEntryRow

                if mode == .week {
                    weekBar
                    Divider()
                }

                banner

                content
            }
            .navigationTitle("课表")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("课表设置")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("从教务导入课表", systemImage: "safari") {
                            showScheduleImport = true
                        }
                        Button("从门户首页导入今日课程", systemImage: "house") {
                            showPortalImport = true
                        }
                        Button("粘贴导入（JSON/ICS）", systemImage: "doc.on.clipboard") {
                            showTextImport = true
                        }
                        Button("文件导入（ICS/JSON）", systemImage: "folder") {
                            showFileImporter = true
                        }
                        Divider()
                        Button("手动添加课程", systemImage: "plus.circle") {
                            showManualAdd = true
                        }
                        if let exportFileURL {
                            ShareLink(item: exportFileURL) {
                                Label("导出 ICS 分享", systemImage: "calendar.badge.plus")
                            }
                        }
                        ShareLink(item: ScheduleExport.plainText(
                            courses: viewModel.allCourses, term: viewModel.term
                        )) {
                            Label("文本分享课表", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("导入与导出")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if viewModel.isLoading {
                        ProgressView()
                    } else if viewModel.isLoggedIn {
                        Button {
                            Task { await viewModel.refresh() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("同步课表")
                    } else {
                        Button("登录") { showLogin = true }
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                PortalLoginView(
                    onSuccess: {
                        showLogin = false
                        Task { await viewModel.loginDidSucceed() }
                    },
                    onCancel: { showLogin = false }
                )
            }
            .sheet(isPresented: $showSettings) {
                ScheduleSettingsView(viewModel: viewModel) {
                    showSettings = false
                    // 等设置 sheet 关闭动画结束再弹登录 sheet，避免被吞。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showLogin = true
                    }
                }
            }
            .sheet(item: $selectedCourse) { course in
                CourseDetailView(
                    course: course,
                    onEdit: course.isManual == true ? {
                        selectedCourse = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            editingManual = course
                        }
                    } : nil,
                    onDelete: course.isManual == true ? {
                        viewModel.deleteManualCourse(id: course.id)
                        selectedCourse = nil
                    } : nil
                )
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showScheduleImport) {
                AcademicImportView(
                    kind: .schedule, term: viewModel.term,
                    existingCourses: viewModel.allCourses,
                    onSaveCourses: { courses, term, mode in
                        viewModel.importCourses(courses, term: term, mode: mode)
                    }
                )
            }
            .sheet(isPresented: $showPortalImport) {
                AcademicImportView(
                    kind: .portalToday, term: viewModel.term,
                    existingCourses: viewModel.allCourses,
                    onSaveCourses: { courses, term, mode in
                        viewModel.importCourses(courses, term: term, mode: mode)
                    }
                )
            }
            .sheet(isPresented: $showTextImport) {
                AcademicTextImportView(
                    term: viewModel.term,
                    semesterStart: viewModel.semesterStart
                ) { courses, term, mode in
                    viewModel.importCourses(courses, term: term, mode: mode)
                }
            }
            .sheet(isPresented: $showManualAdd) {
                ManualCourseEditView(editing: nil) { course in
                    viewModel.addManualCourse(course)
                }
            }
            .sheet(item: $editingManual) { course in
                ManualCourseEditView(editing: course) { updated in
                    viewModel.updateManualCourse(updated)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [UTType(filenameExtension: "ics") ?? .data, .json, .plainText]
            ) { result in
                handleFileImport(result)
            }
            .confirmationDialog(
                "文件导入预览：\(fileImportCourses.count) 个课程时段",
                isPresented: fileImportBinding,
                titleVisibility: .visible
            ) {
                Button("合并保存到课表") {
                    viewModel.importCourses(
                        fileImportCourses, term: viewModel.term, mode: .merge
                    )
                    fileImportCourses = []
                }
                Button("取消", role: .cancel) { fileImportCourses = [] }
            } message: {
                Text(fileImportCourses.prefix(8).map(\.name).joined(separator: "、"))
            }
            .task {
                await viewModel.loadIfNeeded()
                updateExportFile()
            }
            .onChange(of: viewModel.allCourses) { _, _ in updateExportFile() }
        }
    }

    // MARK: - 教务入口

    private var academicEntryRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                NavigationLink {
                    GradesView()
                } label: {
                    Label("成绩与绩点", systemImage: "chart.bar")
                }
                NavigationLink {
                    ExamsView()
                } label: {
                    Label("考试安排", systemImage: "pencil.and.list.clipboard")
                }
                NavigationLink {
                    EmptyRoomsView()
                } label: {
                    Label("空教室", systemImage: "door.left.hand.open")
                }
                Button {
                    showScheduleImport = true
                } label: {
                    Label("导入课表", systemImage: "square.and.arrow.down")
                }
            }
            .font(.subheadline)
            .buttonStyle(.bordered)
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private var fileImportBinding: Binding<Bool> {
        Binding(
            get: { !fileImportCourses.isEmpty },
            set: { if !$0 { fileImportCourses = [] } }
        )
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        fileImportCourses = ScheduleFileImport.parse(
            text: text, semesterStart: viewModel.semesterStart
        )
    }

    private func updateExportFile() {
        exportFileURL = viewModel.allCourses.isEmpty ? nil : ScheduleExport.icsFileURL(
            courses: viewModel.allCourses,
            term: viewModel.term,
            semesterStart: viewModel.semesterStart
        )
    }

    // MARK: - 周次条

    private var weekBar: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.selectedWeek = max(1, viewModel.selectedWeek - 1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(viewModel.selectedWeek <= 1)
            .accessibilityLabel("上一周")

            Menu {
                ForEach(1...AcademicCalendar.maxWeek, id: \.self) { week in
                    Button {
                        viewModel.selectedWeek = week
                    } label: {
                        if week == viewModel.currentWeek {
                            Label("第 \(week) 周（本周）", systemImage: "checkmark")
                        } else {
                            Text("第 \(week) 周")
                        }
                    }
                }
            } label: {
                VStack(spacing: 1) {
                    Text("第 \(viewModel.selectedWeek) 周")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(weekRangeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(minWidth: 110)
            }
            .accessibilityLabel("选择周次")

            Button {
                viewModel.selectedWeek = min(
                    AcademicCalendar.maxWeek, viewModel.selectedWeek + 1
                )
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(viewModel.selectedWeek >= AcademicCalendar.maxWeek)
            .accessibilityLabel("下一周")

            Spacer()

            if viewModel.selectedWeek != viewModel.currentWeek {
                Button("回到本周") {
                    viewModel.selectedWeek = viewModel.currentWeek
                }
                .font(.subheadline)
            } else {
                Text(viewModel.term.shortLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var weekRangeLabel: String {
        let monday = AcademicCalendar.mondayOfWeek(
            viewModel.selectedWeek, start: viewModel.semesterStart
        )
        let sunday = Calendar.current.date(byAdding: .day, value: 6, to: monday) ?? monday
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return "\(formatter.string(from: monday)) - \(formatter.string(from: sunday))"
    }

    // MARK: - 状态横幅

    @ViewBuilder
    private var banner: some View {
        if let message = viewModel.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                Spacer()
                if let diagnostic = viewModel.diagnosticText {
                    Button(copiedDiagnostic ? "已复制" : "复制诊断") {
                        UIPasteboard.general.string = diagnostic
                        copiedDiagnostic = true
                    }
                    .font(.footnote)
                }
                if viewModel.sessionExpired || !viewModel.isLoggedIn {
                    Button("重新登录") { showLogin = true }
                        .font(.footnote.weight(.semibold))
                } else {
                    Button("重试") { Task { await viewModel.refresh() } }
                        .font(.footnote.weight(.semibold))
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))
        } else if !viewModel.isLoggedIn && !viewModel.allCourses.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.secondary)
                Text("未登录，正在显示本地缓存课表")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("登录") { showLogin = true }
                    .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if viewModel.allCourses.isEmpty {
            emptyState
        } else if mode == .today {
            todayList
        } else {
            weekGrid
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.isLoading {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在同步课表")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !viewModel.isLoggedIn {
            ContentUnavailableView {
                Label("暂无课表", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text("登录学校 WebVPN 后同步课表")
            } actions: {
                Button("导入课表") { showScheduleImport = true }
                    .buttonStyle(.borderedProminent)
                Button("登录 WebVPN") { showLogin = true }
            }
        } else {
            ContentUnavailableView {
                Label("本学期暂无课程", systemImage: "calendar")
            } description: {
                Text(viewModel.lastFetchedLabel ?? "教务系统未返回课程")
            } actions: {
                Button("重新同步") { Task { await viewModel.refresh() } }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - 今日列表

    private var todayList: some View {
        List {
            if let next = viewModel.nextCourse {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: next.isOngoing ? "play.circle.fill" : "clock")
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(next.isOngoing ? "正在上课" : "下一节课")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(next.course.name)
                                .font(.body.weight(.semibold))
                            Text(NextCourseFinder.timeLabel(for: next))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let holiday = HolidayCalendar.holidayName(on: Date()) {
                Section {
                    Label(
                        "今天是\(holiday)假期（放假安排待核对，调休补课以学校通知为准）",
                        systemImage: "flag"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            Section("今日课程 · 第 \(viewModel.currentWeek) 周") {
                if viewModel.todayCourses.isEmpty {
                    Text("今天没有课")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.todayCourses) { course in
                        Button {
                            selectedCourse = course
                        } label: {
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(courseColor(course))
                                    .frame(width: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(course.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if course.isManual == true {
                                            Text("手动")
                                                .font(.caption2)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(
                                                    Color(.tertiarySystemFill),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(.secondary)
                                        }
                                        if course.isPendingSelection == true {
                                            Text("待筛选")
                                                .font(.caption2)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(
                                                    Color.red.opacity(0.12),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(.red)
                                        }
                                    }
                                    Text(courseSubtitle(course))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(course.periodLabel)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if let label = viewModel.lastFetchedLabel {
                Section {
                    Text(label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .refreshable { await viewModel.refresh() }
    }

    private func courseSubtitle(_ course: Course) -> String {
        [course.location, course.teacher]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // MARK: - 周视图网格

    private var weekGrid: some View {
        ScrollView {
            WeekGridView(
                courses: viewModel.courses(inWeek: viewModel.selectedWeek),
                monday: AcademicCalendar.mondayOfWeek(
                    viewModel.selectedWeek, start: viewModel.semesterStart
                ),
                highlightWeekday: viewModel.selectedWeek == viewModel.currentWeek
                    ? viewModel.todayWeekday : nil,
                color: courseColor,
                onSelect: { selectedCourse = $0 }
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 8)

            if let label = viewModel.lastFetchedLabel {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 12)
            }
        }
        .refreshable { await viewModel.refresh() }
        .gesture(
            DragGesture(minimumDistance: 60)
                .onEnded { value in
                    // 左右滑切换周次（WakeUp 式），纵向滚动不受影响。
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.5
                    else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if value.translation.width < 0 {
                            viewModel.selectedWeek = min(
                                AcademicCalendar.maxWeek, viewModel.selectedWeek + 1
                            )
                        } else {
                            viewModel.selectedWeek = max(1, viewModel.selectedWeek - 1)
                        }
                    }
                }
        )
    }

    /// 课程块系统色：按课程名稳定取色，同一门课颜色一致。
    private func courseColor(_ course: Course) -> Color {
        let palette: [Color] = [
            .blue, .teal, .indigo, .orange, .pink, .green, .purple, .cyan,
        ]
        let hash = course.name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[abs(hash) % palette.count]
    }
}

// MARK: - 周网格

private struct WeekGridView: View {
    var courses: [Course]
    var monday: Date
    var highlightWeekday: Int?
    var color: (Course) -> Color
    var onSelect: (Course) -> Void

    @ScaledMetric(relativeTo: .body) private var periodHeight: CGFloat = 56
    private let gutterWidth: CGFloat = 46
    private let headerHeight: CGFloat = 54
    private let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]

    private var maxPeriod: Int {
        max(12, courses.map(\.endPeriod).max() ?? 12)
    }

    /// 显示的列：周一到周五固定显示；周六/周日有课才显示该列。
    private var visibleWeekdays: [Int] {
        let weekendWithCourses = [6, 7].filter { day in
            courses.contains { $0.weekday == day }
        }
        return [1, 2, 3, 4, 5] + weekendWithCourses
    }

    private func columnIndex(of weekday: Int) -> Int {
        visibleWeekdays.firstIndex(of: weekday) ?? 0
    }

    var body: some View {
        GeometryReader { geometry in
            let columnWidth = (geometry.size.width - gutterWidth)
                / CGFloat(visibleWeekdays.count)
            ZStack(alignment: .topLeading) {
                todayColumn(columnWidth: columnWidth)
                header(columnWidth: columnWidth)
                periodGutter
                gridLines(columnWidth: columnWidth)
                courseBlocks(columnWidth: columnWidth)
            }
        }
        .frame(height: headerHeight + CGFloat(maxPeriod) * periodHeight)
    }

    @ViewBuilder
    private func todayColumn(columnWidth: CGFloat) -> some View {
        if let highlightWeekday, visibleWeekdays.contains(highlightWeekday) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(0.07))
                .frame(
                    width: columnWidth,
                    height: headerHeight + CGFloat(maxPeriod) * periodHeight
                )
                .offset(x: gutterWidth
                        + CGFloat(columnIndex(of: highlightWeekday)) * columnWidth)
        }
    }

    private func header(columnWidth: CGFloat) -> some View {
        ForEach(visibleWeekdays, id: \.self) { weekday in
            let date = Calendar.current.date(
                byAdding: .day, value: weekday - 1, to: monday
            ) ?? monday
            VStack(spacing: 1) {
                Text("周\(weekdayNames[weekday - 1])")
                    .font(.caption.weight(
                        weekday == highlightWeekday ? .bold : .regular
                    ))
                    .foregroundStyle(
                        weekday == highlightWeekday ? Color.accentColor : Color.secondary
                    )
                Text("\(Calendar.current.component(.day, from: date))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let holiday = HolidayCalendar.holidayName(on: date) {
                    Text(holiday)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }
            .frame(width: columnWidth, height: headerHeight)
            .offset(x: gutterWidth
                    + CGFloat(columnIndex(of: weekday)) * columnWidth)
        }
    }

    private var periodGutter: some View {
        ForEach(1...maxPeriod, id: \.self) { period in
            VStack(spacing: 1) {
                Text("\(period)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let range = PeriodSchedule.timeRangeText(period: period) {
                    Text(range)
                        .font(.system(size: 8))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: gutterWidth, height: periodHeight, alignment: .top)
            .padding(.top, 4)
            .offset(y: headerHeight + CGFloat(period - 1) * periodHeight)
        }
    }

    private func gridLines(columnWidth: CGFloat) -> some View {
        ForEach(0...maxPeriod, id: \.self) { row in
            Rectangle()
                .fill(Color(.separator).opacity(0.5))
                .frame(width: columnWidth * CGFloat(visibleWeekdays.count), height: 0.5)
                .offset(
                    x: gutterWidth,
                    y: headerHeight + CGFloat(row) * periodHeight
                )
        }
    }

    private func courseBlocks(columnWidth: CGFloat) -> some View {
        ForEach(layoutItems) { item in
            let course = item.course
            let slotWidth = columnWidth / CGFloat(item.overlapCount)
            Button {
                onSelect(course)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(course.name)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                    if !course.teacher.isEmpty {
                        Text(course.teacher)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !course.location.isEmpty {
                        Text(course.location)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .minimumScaleFactor(0.8)
                    }
                    if let weekLabel = weekLabel(course) {
                        Text(weekLabel)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if course.isManual == true {
                        Text("手动")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if course.isPendingSelection == true {
                        Text("待筛选")
                            .font(.caption2)
                            .italic()
                            .foregroundStyle(.red)
                    }
                    Spacer(minLength: 0)
                }
                .padding(4)
                .frame(
                    width: max(slotWidth - 3, 24),
                    height: CGFloat(course.endPeriod - course.startPeriod + 1)
                        * periodHeight - 3,
                    alignment: .topLeading
                )
                .background(
                    (course.isPendingSelection == true
                        ? Color.red : color(course)).opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(course.isPendingSelection == true
                            ? Color.red : color(course))
                        .frame(width: 3)
                        .padding(.vertical, 4)
                }
            }
            .buttonStyle(.plain)
            .offset(
                x: gutterWidth + CGFloat(columnIndex(of: course.weekday)) * columnWidth
                    + CGFloat(item.overlapIndex) * slotWidth + 1.5,
                y: headerHeight + CGFloat(course.startPeriod - 1) * periodHeight + 1.5
            )
            .accessibilityLabel(
                "\(course.name)，\(course.periodLabel)，\(course.location)"
                    + (course.isPendingSelection == true ? "，待筛选" : "")
            )
        }
    }

    /// 单双周/周次标注：全单周标「单周」、全双周标「双周」，
    /// 其余显示周次原文（如 1-16周）。
    private func weekLabel(_ course: Course) -> String? {
        let weeks = course.weeks
        if !weeks.isEmpty, weeks.allSatisfy({ $0 % 2 == 1 }) { return "单周" }
        if !weeks.isEmpty, weeks.allSatisfy({ $0 % 2 == 0 }) { return "双周" }
        return course.weeksText
    }

    /// 同日时段重叠的课程并排分列，避免互相遮挡。
    private struct LayoutItem: Identifiable {
        var course: Course
        var overlapIndex: Int
        var overlapCount: Int
        var id: String { course.id }
    }

    private var layoutItems: [LayoutItem] {
        courses.map { course in
            let overlapping = courses.filter {
                $0.weekday == course.weekday
                    && $0.startPeriod <= course.endPeriod
                    && course.startPeriod <= $0.endPeriod
            }
            let index = overlapping.firstIndex { $0.id == course.id } ?? 0
            return LayoutItem(
                course: course,
                overlapIndex: index,
                overlapCount: max(1, overlapping.count)
            )
        }
    }
}

// MARK: - 课程详情

private struct CourseDetailView: View {
    var course: Course
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("课程", value: course.name)
                    if !course.teacher.isEmpty {
                        LabeledContent("教师", value: course.teacher)
                    }
                    if !course.location.isEmpty {
                        LabeledContent("地点", value: course.location)
                    }
                    LabeledContent(
                        "时间",
                        value: "周\(weekdayName) \(course.periodLabel)"
                    )
                    if let weeksText = course.weeksText {
                        LabeledContent("周次", value: weeksText)
                    }
                    if let className = course.className {
                        LabeledContent("教学班", value: className)
                    }
                    if let courseCode = course.courseCode {
                        LabeledContent("课程代码", value: courseCode)
                    }
                    if course.isManual == true {
                        LabeledContent("来源", value: "手动添加")
                    }
                    if course.isPendingSelection == true {
                        LabeledContent("选课状态", value: "待筛选（尚未选上）")
                    }
                }
                if onEdit != nil || onDelete != nil {
                    Section {
                        if let onEdit {
                            Button("编辑课程", action: onEdit)
                        }
                        if let onDelete {
                            Button("删除课程", role: .destructive, action: onDelete)
                        }
                    }
                }
            }
            .navigationTitle("课程详情")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var weekdayName: String {
        ["一", "二", "三", "四", "五", "六", "日"][min(max(course.weekday, 1), 7) - 1]
    }
}

// MARK: - 设置

private struct ScheduleSettingsView: View {
    @ObservedObject var viewModel: ScheduleViewModel
    var onLogin: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var jwglBaseText: String = PortalConfig.jwglBaseOverride ?? ""

    private var reminderBinding: Binding<Bool> {
        Binding(
            get: { viewModel.remindersEnabled },
            set: { enabled in
                Task { await viewModel.setRemindersEnabled(enabled) }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("学期") {
                    Picker("学期", selection: $viewModel.term) {
                        ForEach(viewModel.termOptions, id: \.id) { term in
                            Text(term.label).tag(term)
                        }
                    }
                    DatePicker(
                        "开学日期（第一周）",
                        selection: $viewModel.semesterStart,
                        displayedComponents: .date
                    )
                    Text("当前为第 \(viewModel.currentWeek) 周；开学日期选该周任意一天即可，按周一对齐。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField(
                        "教务地址（留空自动发现）",
                        text: $jwglBaseText
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                } header: {
                    Text("教务系统")
                } footer: {
                    Text("留空时优先经 WebVPN 访问教务，并从门户首页自动发现地址；填写后改走该地址直连，如 http://jwxt.just.edu.cn/jwglxt。")
                }

                Section {
                    Toggle("上课提醒", isOn: reminderBinding)
                    if viewModel.remindersEnabled {
                        Stepper(
                            "提前 \(viewModel.reminderMinutes) 分钟",
                            value: $viewModel.reminderMinutes,
                            in: 5...60, step: 5
                        )
                    }
                } header: {
                    Text("提醒")
                } footer: {
                    Text("总开关默认关闭，开启时才请求通知权限。包含课前提醒、每日 07:00 今日课程摘要、考试前一天与当天双提醒；时刻按参考作息表推导（待实测）。")
                }

                Section("WebVPN / 门户账号") {
                    if viewModel.isLoggedIn {
                        Button("重新登录", action: onLogin)
                        Button("退出登录", role: .destructive) {
                            viewModel.logout()
                            dismiss()
                        }
                    } else {
                        Button("登录 WebVPN", action: onLogin)
                    }
                }
            }
            .navigationTitle("课表设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        PortalConfig.jwglBaseOverride = jwglBaseText
                        dismiss()
                    }
                }
            }
        }
    }
}
