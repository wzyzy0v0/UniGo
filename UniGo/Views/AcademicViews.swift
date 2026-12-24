import SwiftUI
import UIKit

/// 教务扩展页：成绩与绩点 / 考试安排 / 空教室。
/// 入口在课表页；页面抓取优先，接口同步兜底（假设待真机校准），
/// 未登录时引导先登录 WebVPN，失败带可复制脱敏诊断。
/// 内容层系统标准材质与语义色，玻璃只留给系统导航层。

// MARK: - 共用件

private struct AcademicErrorSection: View {
    var message: String
    var diagnosticText: String?
    @State private var copied = false

    var body: some View {
        Section {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
            if let diagnosticText {
                Button(copied ? "诊断已复制" : "复制诊断（脱敏）") {
                    UIPasteboard.general.string = diagnosticText
                    copied = true
                }
                .font(.footnote)
            }
        }
    }
}

private struct AcademicLoginPrompt: View {
    var feature: String
    var onLogin: () -> Void

    var body: some View {
        Section {
            Text("接口同步需要先登录 WebVPN；也可以直接用「页面导入」在教务页面里抓取\(feature)。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("登录 WebVPN", action: onLogin)
        }
    }
}

// MARK: - 成绩与绩点

struct GradesView: View {
    @StateObject private var viewModel = AcademicViewModel()
    @State private var showImport = false
    @State private var showLogin = false

    var body: some View {
        List {
            Section {
                Picker("学期", selection: $viewModel.term) {
                    ForEach(viewModel.termOptions, id: \.id) { term in
                        Text(term.label).tag(term)
                    }
                }
                if let source = viewModel.sourceLabel, !viewModel.grades.isEmpty {
                    Text(source)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if !viewModel.grades.isEmpty {
                Section("汇总") {
                    if let gpa = GradeSummary.weightedGPA(viewModel.grades) {
                        LabeledContent(
                            "加权平均绩点",
                            value: String(format: "%.2f", gpa)
                        )
                    }
                    if let score = GradeSummary.weightedScore(viewModel.grades) {
                        LabeledContent(
                            "加权平均分",
                            value: String(format: "%.1f", score)
                        )
                    }
                    LabeledContent(
                        "总学分",
                        value: String(format: "%.1f", GradeSummary.totalCredits(viewModel.grades))
                    )
                }
                Section("课程成绩") {
                    ForEach(viewModel.grades) { grade in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(grade.courseName)
                                Text(gradeSubtitle(grade))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(grade.scoreText)
                                    .font(.body.weight(.semibold))
                                if let point = grade.gradePoint {
                                    Text("绩点 \(String(format: "%.1f", point))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else if !viewModel.isLoading {
                Section {
                    Text("暂无成绩：点右上角「页面导入」在教务成绩页抓取，或接口同步。")
                        .foregroundStyle(.secondary)
                }
            }

            if let message = viewModel.errorMessage {
                AcademicErrorSection(
                    message: message, diagnosticText: viewModel.diagnosticText
                )
            }
            if !viewModel.isLoggedIn {
                AcademicLoginPrompt(feature: "成绩") { showLogin = true }
            }
        }
        .navigationTitle("成绩与绩点")
        .toolbar { academicToolbar(importAction: { showImport = true }) {
            await viewModel.fetchGrades()
        } }
        .sheet(isPresented: $showImport) {
            AcademicImportView(
                kind: .grades, term: viewModel.term,
                onSaveGrades: { viewModel.applyImportedGrades($0) }
            )
        }
        .sheet(isPresented: $showLogin) {
            PortalLoginView(
                onSuccess: { showLogin = false },
                onCancel: { showLogin = false }
            )
        }
        .overlay { if viewModel.isLoading { ProgressView() } }
    }

    private func gradeSubtitle(_ grade: GradeRecord) -> String {
        var parts: [String] = []
        if let credit = grade.credit { parts.append("\(String(format: "%.1f", credit)) 学分") }
        if let nature = grade.courseNature { parts.append(nature) }
        if let exam = grade.examNature { parts.append(exam) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 考试安排

struct ExamsView: View {
    @StateObject private var viewModel = AcademicViewModel()
    @State private var showImport = false
    @State private var showLogin = false

    var body: some View {
        List {
            Section {
                Picker("学期", selection: $viewModel.term) {
                    ForEach(viewModel.termOptions, id: \.id) { term in
                        Text(term.label).tag(term)
                    }
                }
                if let source = viewModel.sourceLabel, !viewModel.exams.isEmpty {
                    Text(source)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let next = ExamRecord.nextUpcoming(in: viewModel.exams) {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "pencil.and.list.clipboard")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最近一场考试")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(next.courseName)
                                .font(.body.weight(.semibold))
                            Text(examSubtitle(next))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let days = next.daysUntil() {
                            VStack(spacing: 0) {
                                Text("\(days)")
                                    .font(.title.weight(.bold))
                                    .foregroundStyle(.orange)
                                Text("天后")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if !viewModel.exams.isEmpty {
                Section("全部考试") {
                    ForEach(viewModel.exams) { exam in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(exam.courseName)
                                Text(examSubtitle(exam))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let days = exam.daysUntil() {
                                Text("\(days) 天后")
                                    .font(.subheadline)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            } else if !viewModel.isLoading {
                Section {
                    Text("暂无考试安排：点右上角「页面导入」在教务考试页抓取，或接口同步。")
                        .foregroundStyle(.secondary)
                }
            }

            if let message = viewModel.errorMessage {
                AcademicErrorSection(
                    message: message, diagnosticText: viewModel.diagnosticText
                )
            }
            if !viewModel.isLoggedIn {
                AcademicLoginPrompt(feature: "考试") { showLogin = true }
            }
        }
        .navigationTitle("考试安排")
        .toolbar { academicToolbar(importAction: { showImport = true }) {
            await viewModel.fetchExams()
        } }
        .sheet(isPresented: $showImport) {
            AcademicImportView(
                kind: .exams, term: viewModel.term,
                onSaveExams: { viewModel.applyImportedExams($0) }
            )
        }
        .sheet(isPresented: $showLogin) {
            PortalLoginView(
                onSuccess: { showLogin = false },
                onCancel: { showLogin = false }
            )
        }
        .overlay { if viewModel.isLoading { ProgressView() } }
    }

    private func examSubtitle(_ exam: ExamRecord) -> String {
        var parts: [String] = []
        if !exam.timeText.isEmpty { parts.append(exam.timeText) }
        if !exam.location.isEmpty { parts.append(exam.location) }
        if let seat = exam.seat { parts.append("座位 \(seat)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 空教室

struct EmptyRoomsView: View {
    @StateObject private var viewModel = AcademicViewModel()
    @State private var showImport = false
    @State private var showLogin = false
    @State private var week: Int = AcademicCalendar.weekNumber()
    @State private var weekday: Int = AcademicCalendar.weekday()
    @State private var startPeriod: Int = 1
    @State private var endPeriod: Int = 2

    private let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    var body: some View {
        List {
            Section("查询条件") {
                Picker("周次", selection: $week) {
                    ForEach(1...AcademicCalendar.maxWeek, id: \.self) { value in
                        Text("第 \(value) 周").tag(value)
                    }
                }
                Picker("星期", selection: $weekday) {
                    ForEach(1...7, id: \.self) { value in
                        Text(weekdayNames[value - 1]).tag(value)
                    }
                }
                Picker("起始节次", selection: $startPeriod) {
                    ForEach(1...PeriodSchedule.maxPeriod, id: \.self) { value in
                        Text("第 \(value) 节").tag(value)
                    }
                }
                Picker("结束节次", selection: $endPeriod) {
                    ForEach(1...PeriodSchedule.maxPeriod, id: \.self) { value in
                        Text("第 \(value) 节").tag(value)
                    }
                }
                Button("查询空教室") {
                    Task {
                        await viewModel.fetchEmptyRooms(query: EmptyRoomQuery(
                            week: week, weekday: weekday,
                            startPeriod: startPeriod,
                            endPeriod: max(startPeriod, endPeriod)
                        ))
                    }
                }
                .disabled(viewModel.isLoading)
                Text("接口参数为常见假设、待真机校准；查不到时改用「页面导入」在教务空教室页抓取。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !viewModel.emptyRooms.isEmpty {
                Section("空教室（\(viewModel.emptyRooms.count) 间）") {
                    ForEach(viewModel.emptyRooms) { room in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(room.roomName)
                                Text(roomSubtitle(room))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let seats = room.seats {
                                Text("\(seats) 座")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if let message = viewModel.errorMessage {
                AcademicErrorSection(
                    message: message, diagnosticText: viewModel.diagnosticText
                )
            }
            if !viewModel.isLoggedIn {
                AcademicLoginPrompt(feature: "空教室") { showLogin = true }
            }
        }
        .navigationTitle("空教室")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("页面导入") { showImport = true }
            }
        }
        .sheet(isPresented: $showImport) {
            AcademicImportView(
                kind: .emptyRooms, term: viewModel.term,
                onSaveEmptyRooms: { viewModel.applyImportedEmptyRooms($0) }
            )
        }
        .sheet(isPresented: $showLogin) {
            PortalLoginView(
                onSuccess: { showLogin = false },
                onCancel: { showLogin = false }
            )
        }
        .overlay { if viewModel.isLoading { ProgressView() } }
    }

    private func roomSubtitle(_ room: EmptyRoom) -> String {
        [room.campus, room.building, room.roomType]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

@ToolbarContentBuilder
private func academicToolbar(
    importAction: @escaping () -> Void,
    syncAction: @escaping () async -> Void
) -> some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
        Menu {
            Button("页面导入", systemImage: "safari", action: importAction)
            Button("接口同步", systemImage: "arrow.clockwise") {
                Task { await syncAction() }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("导入与同步")
    }
}

// MARK: - 手动添加 / 编辑课程

struct ManualCourseEditView: View {
    /// nil 为新增，非 nil 为编辑该手动课程
    var editing: Course?
    var onSave: (Course) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var teacher: String
    @State private var location: String
    @State private var weekday: Int
    @State private var startPeriod: Int
    @State private var endPeriod: Int
    @State private var weeksText: String

    private let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    init(editing: Course?, onSave: @escaping (Course) -> Void) {
        self.editing = editing
        self.onSave = onSave
        _name = State(initialValue: editing?.name ?? "")
        _teacher = State(initialValue: editing?.teacher ?? "")
        _location = State(initialValue: editing?.location ?? "")
        _weekday = State(initialValue: editing?.weekday ?? AcademicCalendar.weekday())
        _startPeriod = State(initialValue: editing?.startPeriod ?? 1)
        _endPeriod = State(initialValue: editing?.endPeriod ?? 2)
        _weeksText = State(initialValue: editing?.weeksText ?? "1-16周")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("课程") {
                    TextField("课程名称", text: $name)
                    TextField("教师（可选）", text: $teacher)
                    TextField("地点（可选）", text: $location)
                }
                Section("时间") {
                    Picker("星期", selection: $weekday) {
                        ForEach(1...7, id: \.self) { value in
                            Text(weekdayNames[value - 1]).tag(value)
                        }
                    }
                    Picker("起始节次", selection: $startPeriod) {
                        ForEach(1...PeriodSchedule.maxPeriod, id: \.self) { value in
                            Text("第 \(value) 节").tag(value)
                        }
                    }
                    Picker("结束节次", selection: $endPeriod) {
                        ForEach(1...PeriodSchedule.maxPeriod, id: \.self) { value in
                            Text("第 \(value) 节").tag(value)
                        }
                    }
                    TextField("周次，如 1-16周 / 1-8,10-16周 / 2-16周(双)", text: $weeksText)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle(editing == nil ? "手动添加课程" : "编辑课程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        let trimmedWeeks = weeksText.trimmingCharacters(in: .whitespaces)
        let course = Course(
            id: editing?.id ?? "manual|\(UUID().uuidString)",
            name: name.trimmingCharacters(in: .whitespaces),
            teacher: teacher.trimmingCharacters(in: .whitespaces),
            location: location.trimmingCharacters(in: .whitespaces),
            weekday: weekday,
            startPeriod: startPeriod,
            endPeriod: max(startPeriod, endPeriod),
            weeks: ZhengfangScheduleParser.parseWeeks(trimmedWeeks),
            weeksText: trimmedWeeks.isEmpty ? nil : trimmedWeeks,
            courseCode: editing?.courseCode,
            className: editing?.className,
            isManual: true
        )
        onSave(course)
        dismiss()
    }
}

// MARK: - 粘贴导入（WakeUp JSON / ICS / 正方 JSON 兜底）

struct AcademicTextImportView: View {
    var term: AcademicTerm
    var semesterStart: Date
    var onSave: ([Course], AcademicTerm, ScheduleViewModel.ImportMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var parsed: [Course] = []
    @State private var parseFailed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("粘贴 WakeUp 分享 JSON / ICS / 正方课表 JSON")
                } footer: {
                    Text("WakeUp 分享口令需联网兑换，暂不支持；可粘贴其 JSON 导出或 ICS 内容。解析后先预览，确认再合并保存。")
                }
                Section {
                    Button("解析") {
                        parsed = ScheduleFileImport.parse(
                            text: text, semesterStart: semesterStart
                        )
                        parseFailed = parsed.isEmpty
                    }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    if parseFailed {
                        Text("未能解析出课程，请确认粘贴的是 JSON 或 ICS 全文。")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                if !parsed.isEmpty {
                    Section("预览（\(parsed.count) 个课程时段）") {
                        ForEach(parsed.prefix(50)) { course in
                            Text("\(course.name) · \(course.periodLabel)")
                                .font(.subheadline)
                        }
                        Button("合并保存到课表") {
                            onSave(parsed, term, .merge)
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .navigationTitle("粘贴导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
