import SwiftUI
import UIKit
import WebKit

/// WakeUp 式教务导入容器：App 内打开官方页面，用户自己登录、
/// 自己点到目标页，再点「导入当前页」抓取真实页面数据，
/// 预览确认后保存。不猜菜单路由（快捷按钮只是假设路径的便利入口）。
///
/// 抓取两条并行：①注入 fetch/XHR hook 拦截接口 JSON 回传；
/// ②evaluateJavaScript 读 DOM（课表网格/列表、成绩/考试/空教室表格）。
/// 脚本只读页面数据，不读密码框、不回传 Cookie 值；
/// 登录后提取 *.just.edu.cn 会话 Cookie 存 Keychain 供接口兜底复用。
struct AcademicImportView: View {
    enum Kind {
        case schedule
        case portalToday
        case grades
        case exams
        case emptyRooms

        var title: String {
            switch self {
            case .schedule: return "导入课表"
            case .portalToday: return "门户今日课程"
            case .grades: return "导入成绩"
            case .exams: return "导入考试"
            case .emptyRooms: return "导入空教室"
            }
        }

        var featureName: String {
            switch self {
            case .schedule: return "课表"
            case .portalToday: return "门户日程"
            case .grades: return "成绩"
            case .exams: return "考试"
            case .emptyRooms: return "空教室"
            }
        }

        var shortcutLabel: String {
            switch self {
            case .schedule: return "打开课表页"
            case .portalToday: return "打开日程页"
            case .grades: return "打开成绩页"
            case .exams: return "打开考试页"
            case .emptyRooms: return "打开空教室页"
            }
        }

        /// 快捷按钮的页面路径假设（拼 WebVPN 改写基址）；
        /// 拼不出或拼错时用户在页面内手动点到目标页即可。
        var shortcutPath: String? {
            switch self {
            case .schedule: return PortalConfig.PagePath.schedule
            case .portalToday: return nil
            case .grades: return PortalConfig.PagePath.grades
            case .exams: return PortalConfig.PagePath.exams
            case .emptyRooms: return PortalConfig.PagePath.emptyRooms
            }
        }

        var initialURL: URL {
            // 门户校外可直达，不需 WebVPN：直达个人日程 hash 路由
            // （未登录会先跳 CAS，登录后回跳门户再进日程页）；
            // 教务经 WebVPN 登录。
            self == .portalToday
                ? PortalConfig.portalScheduleURL
                : PortalConfig.webVPNLoginURL
        }

        var guideSteps: [String] {
            switch self {
            case .portalToday:
                return [
                    "1. 登录信息门户（校外可直达，已直达个人日程页）",
                    "2. 切到「当天课程」或「我的日程」，等课程渲染出来",
                    "3. 点「导入当前页」抓取（门户日程接口待真机校准，抓不到请复制诊断）",
                    "4. 预览确认后合并保存（只补缺，不覆盖完整学期课表）",
                ]
            case .schedule:
                return [
                    "1. 登录 WebVPN（统一身份认证）",
                    "2. 在页面里打开教务系统并点到课表页",
                    "3. 点「导入当前页」（自动切到当前学年学期并查询，页面默认第二学期无需手动换）",
                    "4. 预览确认后保存（红色待筛选课程默认不保存，可勾选包含）",
                ]
            case .grades, .exams:
                return [
                    "1. 登录 WebVPN（统一身份认证）",
                    "2. 在页面里打开教务系统并点到\(featureName)页",
                    "3. 点「导入当前页」（能自动切到当前学年学期时会先切换并查询）",
                    "4. 预览确认后保存",
                ]
            default:
                return [
                    "1. 登录 WebVPN（统一身份认证）",
                    "2. 在页面里打开教务系统并点到\(featureName)页",
                    "3. 点「导入当前页」抓取",
                    "4. 预览确认后保存",
                ]
            }
        }
    }

    var kind: Kind
    /// 现有课表（预览冲突提示用）
    var existingCourses: [Course]
    var onSaveCourses: (([Course], AcademicTerm, ScheduleViewModel.ImportMode) -> Void)?
    var onSaveGrades: (([GradeRecord]) -> Void)?
    var onSaveExams: (([ExamRecord]) -> Void)?
    var onSaveEmptyRooms: (([EmptyRoom]) -> Void)?

    /// 预览默认学期（课表导入可改）
    @State private var term: AcademicTerm

    init(
        kind: Kind,
        term: AcademicTerm,
        existingCourses: [Course] = [],
        onSaveCourses: (([Course], AcademicTerm, ScheduleViewModel.ImportMode) -> Void)? = nil,
        onSaveGrades: (([GradeRecord]) -> Void)? = nil,
        onSaveExams: (([ExamRecord]) -> Void)? = nil,
        onSaveEmptyRooms: (([EmptyRoom]) -> Void)? = nil
    ) {
        self.kind = kind
        self.existingCourses = existingCourses
        self.onSaveCourses = onSaveCourses
        self.onSaveGrades = onSaveGrades
        self.onSaveExams = onSaveExams
        self.onSaveEmptyRooms = onSaveEmptyRooms
        _term = State(initialValue: term)
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = PageCaptureSession()

    @State private var previewCourses: [Course] = []
    @State private var previewGrades: [GradeRecord] = []
    @State private var previewExams: [ExamRecord] = []
    @State private var previewRooms: [EmptyRoom] = []
    @State private var coverageLabel: String?
    /// 页面当前选中学期标注（自动切换结果回填，预览核对用）
    @State private var pageTermLabel: String?
    /// 自动切学期的结果说明（成功/失败都不阻塞抓取，预览里明示）
    @State private var termSwitchNote: String?
    /// 待筛选课程是否包含进保存（默认不混入）
    @State private var includePendingSelection = false
    @State private var saveMode: ScheduleViewModel.ImportMode = .replace
    @State private var showPreview = false
    @State private var failureMessage: String?
    @State private var failureDiagnostic: String?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                guide
                Divider()
                ZStack {
                    CaptureWebView(session: session, initialURL: kind.initialURL)
                    if session.isLoading {
                        ProgressView()
                            .controlSize(.large)
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .sheet(isPresented: $showPreview) { previewSheet }
            .alert("未能抓取到\(kind.featureName)", isPresented: failureBinding) {
                if let failureDiagnostic {
                    Button(copied ? "已复制" : "复制诊断") {
                        UIPasteboard.general.string = failureDiagnostic
                        copied = true
                    }
                }
                Button("知道了", role: .cancel) {}
            } message: {
                Text(failureMessage ?? "请确认已登录并打开\(kind.featureName)页面后再导入。")
            }
        }
    }

    private var failureBinding: Binding<Bool> {
        Binding(
            get: { failureMessage != nil },
            set: { if !$0 { failureMessage = nil; copied = false } }
        )
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(kind.guideSteps, id: \.self) { step in
                Text(step)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let hint = session.hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button(kind.shortcutLabel) { openShortcut() }
                .buttonStyle(.bordered)
            Spacer()
            if !session.captured.isEmpty {
                Text("已拦截 \(session.captured.count) 条数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(session.isPreparingImport ? "正在切换学期…" : "导入当前页") {
                importCurrentPage()
            }
            .buttonStyle(.borderedProminent)
            .disabled(session.isPreparingImport)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func openShortcut() {
        if kind == .portalToday {
            session.load(PortalConfig.portalScheduleURL)
            return
        }
        guard let path = kind.shortcutPath,
              let base = PortalConfig.webVPNAcademicBase,
              let url = URL(string: base + path)
        else {
            session.hint = "尚未捕获教务地址：请先登录 WebVPN 并在页面里打开一次教务系统，或手动点到\(kind.featureName)页"
            return
        }
        session.load(url)
    }

    /// 点「导入当前页」：课表/成绩/考试先自动切到当前学年学期
    /// （页面默认第二学期，秋季要第一学期），点查询等刷新后再抓取；
    /// 切换失败不阻塞，按页面当前选中学期抓取并在预览标注核对。
    private func importCurrentPage() {
        includePendingSelection = false
        pageTermLabel = nil
        termSwitchNote = nil
        switch kind {
        case .schedule, .grades, .exams:
            let target = AcademicTerm.current()
            // 会话负责切换/查询/等待，并只回传切换后的新响应，
            // 避免旧学期 JSON 被误当成本次结果。
            session.switchToCurrentTerm(target) { [self] result, captured in
                if let result, result.found {
                    term = target
                    pageTermLabel = Self.termLabel(
                        yearText: result.yearText,
                        semesterText: result.semesterText
                    ) ?? target.label
                    if result.changed && !result.clickedQuery {
                        termSwitchNote = "已自动切换下拉到当前学期，但未找到查询按钮，"
                            + "页面数据可能未刷新，请核对课程后保存"
                    } else {
                        termSwitchNote = result.changed
                            ? "已自动切换到当前学期并重新查询"
                            : "页面已是当前学期\(result.clickedQuery ? "，已重新查询刷新" : "")"
                    }
                } else {
                    if let selection = result?.selection,
                       let pageTerm = selection.term {
                        term = pageTerm
                        pageTermLabel = Self.termLabel(
                            yearText: selection.yearText,
                            semesterText: selection.semesterText
                        ) ?? pageTerm.label
                        termSwitchNote = "未能自动切换到当前学期（\(target.label)），"
                            + "已按页面当前选中学期抓取，请核对"
                    } else {
                        termSwitchNote = "未找到学年/学期下拉，已按页面当前内容抓取，"
                            + "请核对预览学期"
                    }
                }
                captureAndPreview(captured: captured)
            }
        case .portalToday, .emptyRooms:
            captureAndPreview(captured: session.captured)
        }
    }

    private static func termLabel(yearText: String?, semesterText: String?) -> String? {
        guard let yearText, !yearText.isEmpty else { return nil }
        if let semesterText, !semesterText.isEmpty {
            return "\(yearText) 学年第 \(semesterText) 学期"
        }
        return "\(yearText) 学年"
    }

    private func captureAndPreview(captured: [CapturedResponse]) {
        session.captureCurrentPage { payload in
            // 切学期脚本没读到选中项时，用 DOM 抓取带回的兜底标注。
            if pageTermLabel == nil, let selection = payload.termSelection {
                pageTermLabel = Self.termLabel(
                    yearText: selection.yearText,
                    semesterText: selection.semesterText
                )
                if kind == .schedule, let pageTerm = selection.term {
                    term = pageTerm
                }
            }
            switch kind {
            case .schedule:
                previewCourses = SchedulePageCapture.parseSchedule(
                    payload: payload, captured: captured
                )
                coverageLabel = "教务课表页"
                saveMode = .replace
                presentPreview(isEmpty: previewCourses.isEmpty, payload: payload)
            case .portalToday:
                let result = SchedulePageCapture.parsePortalSchedule(
                    payload: payload, captured: captured
                )
                previewCourses = result.courses
                coverageLabel = "门户个人日程 · 覆盖\(result.coverage.rawValue)"
                // 门户日程只合并补缺，绝不覆盖完整学期课表。
                saveMode = .merge
                presentPreview(isEmpty: previewCourses.isEmpty, payload: payload)
            case .grades:
                previewGrades = SchedulePageCapture.parseGrades(
                    payload: payload, captured: captured
                )
                presentPreview(isEmpty: previewGrades.isEmpty, payload: payload)
            case .exams:
                previewExams = SchedulePageCapture.parseExams(
                    payload: payload, captured: captured
                )
                presentPreview(isEmpty: previewExams.isEmpty, payload: payload)
            case .emptyRooms:
                previewRooms = SchedulePageCapture.parseEmptyRooms(
                    payload: payload, captured: captured
                )
                presentPreview(isEmpty: previewRooms.isEmpty, payload: payload)
            }
        }
    }

    private func presentPreview(isEmpty: Bool, payload: PageCapturePayload?) {
        if isEmpty {
            failureDiagnostic = SchedulePageCapture.diagnosticText(
                feature: kind.featureName, payload: payload, captured: session.captured
            )
            failureMessage = "当前页没有解析出\(kind.featureName)数据。"
                + "请确认已登录并打开\(kind.featureName)页面、数据已加载出来后再点「导入当前页」；"
                + "仍不行可复制诊断回传校准。"
        } else {
            showPreview = true
        }
    }

    // MARK: - 预览确认

    /// 待筛选（红色斜体，尚未选上）的时段数。
    private var pendingCount: Int {
        previewCourses.filter { $0.isPendingSelection == true }.count
    }

    /// 实际保存的课程：待筛选默认不混入，勾选后才包含。
    private var effectivePreviewCourses: [Course] {
        includePendingSelection
            ? previewCourses
            : previewCourses.filter { $0.isPendingSelection != true }
    }

    private var conflictCount: Int {
        effectivePreviewCourses.filter { candidate in
            existingCourses.contains {
                $0.weekday == candidate.weekday
                    && $0.startPeriod <= candidate.endPeriod
                    && candidate.startPeriod <= $0.endPeriod
                    && $0.mergeKey != candidate.mergeKey
            }
        }.count
    }

    /// 与现有缓存的 diff 提示（调课变更感知，借鉴 Sleepy 预览思路）：
    /// 新增 / 消失 / 变更（同时段地点教师周次不同）计数。
    private var diffSummary: String {
        let existingByKey = Dictionary(
            existingCourses.map { ($0.mergeKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let importedKeys = Set(effectivePreviewCourses.map(\.mergeKey))
        let added = effectivePreviewCourses.filter { existingByKey[$0.mergeKey] == nil }.count
        let removed = existingCourses.filter { !importedKeys.contains($0.mergeKey) }.count
        let changed = effectivePreviewCourses.filter { candidate in
            guard let existing = existingByKey[candidate.mergeKey] else { return false }
            return existing.location != candidate.location
                || existing.teacher != candidate.teacher
                || (existing.weeksText ?? "") != (candidate.weeksText ?? "")
        }.count
        if existingCourses.isEmpty {
            return "现有课表为空，保存后即为本次导入的课表。"
        }
        return "与现有课表对比：新增 \(added) 个时段、消失 \(removed) 个、变更 \(changed) 个（地点/教师/周次）。"
    }

    @ViewBuilder
    private var previewSheet: some View {
        NavigationStack {
            List {
                Section {
                    if let coverageLabel {
                        LabeledContent("数据来源", value: coverageLabel)
                    }
                    if let pageTermLabel {
                        LabeledContent("页面学期", value: pageTermLabel)
                    }
                    if let termSwitchNote {
                        Text(termSwitchNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    previewSummary
                    if pendingCount > 0 {
                        Toggle(
                            "包含待筛选课程（\(pendingCount) 个时段，尚未选上）",
                            isOn: $includePendingSelection
                        )
                        Text("待筛选为教务课表页红色斜体课块，默认不保存；"
                            + "勾选后一并保存并保留待筛选标记。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if kind == .schedule || kind == .portalToday {
                        Picker("学期", selection: $term) {
                            ForEach(termOptions, id: \.id) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        if kind == .schedule {
                            Picker("保存方式", selection: $saveMode) {
                                Text("替换现有课表").tag(ScheduleViewModel.ImportMode.replace)
                                Text("追加全部").tag(ScheduleViewModel.ImportMode.append)
                                Text("合并补缺").tag(ScheduleViewModel.ImportMode.merge)
                            }
                            Text(diffSummary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("门户日程按课程名+星期+节次去重合并，只补缺、不覆盖已有完整学期课表；周次可能不全，完整课表请用教务导入。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if conflictCount > 0 {
                            Label(
                                "与现有课表有 \(conflictCount) 处时段冲突，保存后请核对",
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        }
                    }
                }
                previewRows
            }
            .navigationTitle("预览确认")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { showPreview = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { savePreview() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private var termOptions: [AcademicTerm] {
        var options = AcademicTerm.current().neighbors()
        if !options.contains(term) { options.append(term) }
        return options.sorted { ($0.xnm, $0.xqm) < ($1.xnm, $1.xqm) }
    }

    @ViewBuilder
    private var previewSummary: some View {
        switch kind {
        case .schedule, .portalToday:
            LabeledContent(
                "课程时段",
                value: pendingCount > 0
                    ? "\(effectivePreviewCourses.count) 个（另有待筛选 \(pendingCount) 个）"
                    : "\(previewCourses.count) 个"
            )
        case .grades:
            LabeledContent("成绩", value: "\(previewGrades.count) 门")
            if let gpa = GradeSummary.weightedGPA(previewGrades) {
                LabeledContent("加权平均绩点", value: String(format: "%.2f", gpa))
            }
        case .exams:
            LabeledContent("考试", value: "\(previewExams.count) 场")
        case .emptyRooms:
            LabeledContent("空教室", value: "\(previewRooms.count) 间")
        }
    }

    @ViewBuilder
    private var previewRows: some View {
        Section {
            switch kind {
            case .schedule, .portalToday:
                ForEach(previewCourses) { course in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(course.name)
                                .font(course.isPendingSelection == true
                                    ? Font.body.weight(.medium).italic()
                                    : Font.body.weight(.medium))
                                .foregroundStyle(
                                    course.isPendingSelection == true
                                        ? Color.red : Color.primary
                                )
                            if course.isPendingSelection == true {
                                Text("待筛选")
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.red.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.red)
                            }
                        }
                        Text(courseLine(course))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            case .grades:
                ForEach(previewGrades) { grade in
                    LabeledContent(grade.courseName, value: grade.scoreText)
                }
            case .exams:
                ForEach(previewExams) { exam in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exam.courseName).font(.body.weight(.medium))
                        Text([exam.timeText, exam.location].filter { !$0.isEmpty }
                            .joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            case .emptyRooms:
                ForEach(previewRooms) { room in
                    LabeledContent(room.roomName, value: room.building ?? "")
                }
            }
        }
    }

    private func courseLine(_ course: Course) -> String {
        let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        var parts = [
            weekdayNames[min(max(course.weekday, 1), 7) - 1],
            course.periodLabel,
        ]
        if let weeksText = course.weeksText { parts.append(weeksText) }
        if !course.location.isEmpty { parts.append(course.location) }
        if !course.teacher.isEmpty { parts.append(course.teacher) }
        return parts.joined(separator: " · ")
    }

    private func savePreview() {
        switch kind {
        case .schedule, .portalToday:
            onSaveCourses?(effectivePreviewCourses, term, saveMode)
        case .grades:
            onSaveGrades?(previewGrades)
        case .exams:
            onSaveExams?(previewExams)
        case .emptyRooms:
            onSaveEmptyRooms?(previewRooms)
        }
        showPreview = false
        dismiss()
    }
}

// MARK: - 抓取会话

/// WKWebView 抓取会话：注入 hook、拦截响应、读 DOM、收 Cookie。
/// 只读页面数据；不读密码框，不回传 Cookie 值。
final class PageCaptureSession: NSObject, ObservableObject,
    WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler
{
    @Published var isLoading = true
    /// 自动切学期/等刷新中（禁用导入按钮防重复点）
    @Published var isPreparingImport = false
    @Published var hint: String?
    @Published private(set) var captured: [CapturedResponse] = []

    weak var webView: WKWebView?
    private var capturedKeys = Set<String>()

    func load(_ url: URL) {
        hint = nil
        webView?.load(URLRequest(url: url))
    }

    /// 读当前页 DOM 并解码为 PageCapturePayload；失败回传空载荷走诊断。
    func captureCurrentPage(completion: @escaping (PageCapturePayload) -> Void) {
        guard let webView else {
            completion(Self.emptyPayload(url: ""))
            return
        }
        webView.evaluateJavaScript(Self.domExtractionScript) { result, _ in
            let payload: PageCapturePayload
            if let text = result as? String,
               let data = text.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(PageCapturePayload.self, from: data) {
                payload = decoded
            } else {
                payload = Self.emptyPayload(url: webView.url?.absoluteString ?? "")
            }
            DispatchQueue.main.async { completion(payload) }
        }
    }

    /// 自动切到当前学年学期并点查询，等数据刷新后回传结果与
    /// 本次应使用的拦截响应（切换后只认新响应，防旧学期串话）。
    /// 找不到下拉/目标学期不在 option 里时不阻塞：回传页面当前
    /// 选中项，调用方按现状抓取并在预览标注。
    func switchToCurrentTerm(
        _ target: AcademicTerm,
        completion: @escaping (PageTermSwitchResult?, [CapturedResponse]) -> Void
    ) {
        guard let webView, let ordinal = target.semesterOrdinal else {
            completion(nil, captured)
            return
        }
        isPreparingImport = true
        // 重新查询可能返回与之前完全相同的响应体，清掉去重键，
        // 否则新响应会被当重复丢弃；旧响应过多时只留最近几条。
        capturedKeys.removeAll()
        if captured.count > 10 {
            captured = Array(captured.suffix(10))
        }
        let startCount = captured.count
        let script = Self.termSwitchScript(year: target.xnm, ordinal: ordinal)
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self else { return }
            let decoded: PageTermSwitchResult? = {
                guard let text = result as? String,
                      let data = text.data(using: .utf8)
                else { return nil }
                return try? JSONDecoder().decode(
                    PageTermSwitchResult.self, from: data
                )
            }()
            DispatchQueue.main.async {
                guard let decoded, decoded.found else {
                    self.isPreparingImport = false
                    completion(decoded, self.captured)
                    return
                }
                // 已切换/已点查询：等新响应或 DOM 刷新（至少约 0.9 秒，
                // 最多约 3 秒），再抓取；只回传切换后的新响应。
                self.waitForRefresh(
                    startCount: startCount,
                    earliest: Date().addingTimeInterval(0.9),
                    deadline: Date().addingTimeInterval(3.0)
                ) {
                    self.isPreparingImport = false
                    completion(
                        decoded,
                        Array(self.captured.dropFirst(startCount))
                    )
                }
            }
        }
    }

    /// 轮询等待查询刷新：新拦截响应到达且过了最短等待即完成，
    /// 超时也完成（DOM 可能已刷新，靠 DOM 解析）。
    private func waitForRefresh(
        startCount: Int, earliest: Date, deadline: Date,
        completion: @escaping () -> Void
    ) {
        let now = Date()
        if now >= deadline || (now >= earliest && captured.count > startCount) {
            completion()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.waitForRefresh(
                startCount: startCount, earliest: earliest,
                deadline: deadline, completion: completion
            )
        }
    }

    /// 切学期脚本：按显示文本在学年/学期下拉的 option 里找目标项
    /// （学年「2026-2027」、学期显示「1」「2」），选中其实际 value，
    /// 不硬编码猜 xqm 编码；dispatch change 后点击「查询」按钮。
    /// 下拉定位：#xnm/#xqm 或 name 匹配优先，其次按 option 形态
    /// + 邻近「学年/学期」标签兜底；同源 iframe 一并查找。
    static func termSwitchScript(year: Int, ordinal: Int) -> String {
        #"""
        (function () {
          var targetYear = \#(year);
          var targetOrdinal = \#(ordinal);
          function docs() {
            var list = [document];
            try {
              var frames = document.querySelectorAll('iframe');
              for (var i = 0; i < frames.length; i++) {
                try {
                  if (frames[i].contentDocument) {
                    list.push(frames[i].contentDocument);
                  }
                } catch (e) {}
              }
            } catch (e) {}
            return list;
          }
          function textOf(el) {
            return ((el && (el.innerText || el.textContent)) || '')
              .replace(/\s+/g, ' ').trim();
          }
          function optionsOf(sel) {
            return Array.prototype.slice.call(sel.options || []);
          }
          function selectedText(sel) {
            if (!sel || sel.selectedIndex < 0) return null;
            var opt = sel.options[sel.selectedIndex];
            return opt ? textOf(opt) : null;
          }
          function byIdOrName(doc, key) {
            return doc.getElementById(key) ||
              doc.querySelector('select[name="' + key + '"]') ||
              doc.querySelector('select[id*="' + key + '"]') ||
              doc.querySelector('select[name*="' + key + '"]');
          }
          function nearbyText(sel) {
            var node = sel;
            for (var i = 0; i < 4 && node && node.parentElement; i++) {
              node = node.parentElement;
              var t = textOf(node);
              if (t && t.length <= 60) return t;
            }
            return '';
          }
          function looksLikeYearSelect(sel) {
            return optionsOf(sel).some(function (opt) {
              return /20\d{2}\s*[-—~]\s*20\d{2}/.test(textOf(opt));
            });
          }
          function looksLikeSemesterSelect(sel) {
            var texts = optionsOf(sel).map(textOf).filter(function (t) {
              return t;
            });
            if (texts.length === 0 || texts.length > 4) return false;
            var allOrdinal = texts.every(function (t) {
              return /^第?[123](学期)?$/.test(t) ||
                /^第[一二三]学期$/.test(t);
            });
            if (!allOrdinal) return false;
            var hint = (sel.id || '') + ' ' + (sel.name || '') +
              ' ' + nearbyText(sel);
            return /xq|学期/.test(hint);
          }
          function findSelects(doc) {
            var yearSel = byIdOrName(doc, 'xnm');
            var semesterSel = byIdOrName(doc, 'xqm');
            if (!yearSel || !semesterSel) {
              var all = doc.querySelectorAll('select');
              for (var i = 0; i < all.length; i++) {
                if (!yearSel && looksLikeYearSelect(all[i])) {
                  yearSel = all[i];
                } else if (!semesterSel &&
                           looksLikeSemesterSelect(all[i])) {
                  semesterSel = all[i];
                }
              }
            }
            return { yearSel: yearSel, semesterSel: semesterSel };
          }
          function yearOptionIndex(sel) {
            var opts = optionsOf(sel);
            for (var i = 0; i < opts.length; i++) {
              var t = textOf(opts[i]);
              if (t.indexOf(String(targetYear)) >= 0 &&
                  t.indexOf(String(targetYear + 1)) >= 0) return i;
            }
            for (var j = 0; j < opts.length; j++) {
              if (String(opts[j].value) === String(targetYear) ||
                  textOf(opts[j]).indexOf(String(targetYear)) === 0) {
                return j;
              }
            }
            return -1;
          }
          function semesterOptionIndex(sel) {
            var opts = optionsOf(sel);
            var chinese = ['一', '二', '三'][targetOrdinal - 1] || '';
            for (var i = 0; i < opts.length; i++) {
              var t = textOf(opts[i]);
              if (t === String(targetOrdinal) ||
                  t === '第' + targetOrdinal + '学期' ||
                  t === targetOrdinal + '学期' ||
                  t === chinese ||
                  t === '第' + chinese + '学期') return i;
            }
            return -1;
          }
          function setSelected(sel, index) {
            if (sel.selectedIndex === index) return false;
            sel.selectedIndex = index;
            var view = sel.ownerDocument.defaultView || window;
            ['input', 'change'].forEach(function (type) {
              try {
                sel.dispatchEvent(new view.Event(type, { bubbles: true }));
              } catch (e) {}
            });
            return true;
          }
          function findQueryButton(docList) {
            var exact = null, fuzzy = null;
            docList.forEach(function (doc) {
              if (exact) return;
              var byId = doc.getElementById('search_go') ||
                doc.getElementById('searchBtn') ||
                doc.getElementById('btnSearch');
              if (byId) { exact = byId; return; }
              var candidates = doc.querySelectorAll(
                'button, a, input[type="button"], input[type="submit"]');
              for (var i = 0; i < candidates.length; i++) {
                var label = textOf(candidates[i]) ||
                  String(candidates[i].value || '').trim();
                if (label === '查询') { exact = candidates[i]; return; }
                if (!fuzzy && label.indexOf('查询') >= 0 &&
                    label.length <= 6) {
                  fuzzy = candidates[i];
                }
              }
            });
            return exact || fuzzy;
          }

          var allDocs = docs();
          var chosen = null;
          for (var d = 0; d < allDocs.length; d++) {
            var found = findSelects(allDocs[d]);
            if (found.yearSel && found.semesterSel) {
              chosen = { doc: allDocs[d], yearSel: found.yearSel,
                         semesterSel: found.semesterSel };
              break;
            }
            if (!chosen && (found.yearSel || found.semesterSel)) {
              chosen = { doc: allDocs[d], yearSel: found.yearSel,
                         semesterSel: found.semesterSel };
            }
          }
          if (!chosen || !chosen.yearSel || !chosen.semesterSel) {
            return JSON.stringify({
              found: false, changed: false, clickedQuery: false,
              yearText: chosen ? selectedText(chosen.yearSel) : null,
              semesterText: chosen ? selectedText(chosen.semesterSel) : null
            });
          }
          var yearIndex = yearOptionIndex(chosen.yearSel);
          var semesterIndex = semesterOptionIndex(chosen.semesterSel);
          if (yearIndex < 0 || semesterIndex < 0) {
            return JSON.stringify({
              found: false, changed: false, clickedQuery: false,
              yearText: selectedText(chosen.yearSel),
              semesterText: selectedText(chosen.semesterSel)
            });
          }
          var changed = false;
          if (setSelected(chosen.yearSel, yearIndex)) changed = true;
          if (setSelected(chosen.semesterSel, semesterIndex)) {
            changed = true;
          }
          var orderedDocs = [chosen.doc].concat(allDocs.filter(
            function (doc) { return doc !== chosen.doc; }));
          var button = findQueryButton(orderedDocs);
          var clicked = false;
          if (button) {
            try { button.click(); clicked = true; } catch (e) {}
          }
          return JSON.stringify({
            found: true, changed: changed, clickedQuery: clicked,
            yearText: selectedText(chosen.yearSel),
            semesterText: selectedText(chosen.semesterSel)
          });
        })();
        """#
    }

    private static func emptyPayload(url: String) -> PageCapturePayload {
        PageCapturePayload(
            url: url, title: nil,
            features: .init(
                tableCount: 0, hasTable1: false, hasKblistTable: false,
                kbcontentCount: 0, bodyTextLength: 0
            ),
            gridCells: [], listBlocks: [], tables: []
        )
    }

    // MARK: WKUIDelegate

    /// 页面 window.open 新窗口（如门户卡片打开教务）：当前页加载。
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        WebViewNewWindow.loadInCurrentWebView(
            navigationAction.request, in: webView)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        if let url = webView.url {
            _ = PortalConfig.captureWebVPNAcademicBase(from: url.absoluteString)
        }
        // 收会话 Cookie 供接口兜底复用（只进 Keychain）。
        Task { @MainActor in
            _ = await PortalSessionStore.harvestFromWebView()
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        isLoading = false
        if (error as NSError).code == NSURLErrorCancelled { return }
        hint = "页面加载失败，请检查网络后重试"
    }

    func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
    ) {
        isLoading = false
        hint = "页面加载失败，请检查网络后重试"
    }

    // MARK: WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              body["type"] as? String == "response",
              let rawURL = body["url"] as? String,
              let text = body["body"] as? String, !text.isEmpty
        else { return }
        let resolved = URL(string: rawURL, relativeTo: webView?.url)?.absoluteURL
        // WebVPN 编码段不进存储的路径标签（诊断展示用）。
        let hostPath = PortalDiagnostic.hostPath(of: resolved)
            .map { PortalConfig.redactingWebVPNEncoding(in: $0) } ?? "未知路径"
        let key = hostPath + "|" + String(text.hashValue)
        guard capturedKeys.insert(key).inserted, captured.count < 20 else { return }
        captured.append(CapturedResponse(hostPath: hostPath, body: text))
    }

    // MARK: 注入脚本

    /// fetch/XHR hook：只拦截疑似教务/日程的 JSON 响应回传原生层。
    /// 不读表单、不读 Cookie；响应体只在本机内存解析，诊断脱敏。
    static let hookScript = #"""
    (function () {
      if (window.__unigoHookInstalled) return;
      window.__unigoHookInstalled = true;
      function post(url, text) {
        try {
          if (!text || text.length > 2000000) return;
          var u = String(url || '');
          var looksJSON = /^\s*[\[{]/.test(text);
          if (!looksJSON) return;
          var urlHit = /(kbcx|cjcx|kscx|cdjy|schedule|course|calendar|kbList)/i.test(u);
          var bodyHit = /(kbList|kcmc|courseName|课程名|节次)/.test(text.slice(0, 4000));
          if (!urlHit && !bodyHit) return;
          window.webkit.messageHandlers.unigoCapture.postMessage(
            { type: 'response', url: u, body: text });
        } catch (e) {}
      }
      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function () {
          var args = arguments;
          return origFetch.apply(this, args).then(function (resp) {
            try {
              var url = (args[0] && args[0].url) ? args[0].url : args[0];
              resp.clone().text().then(function (t) { post(url, t); });
            } catch (e) {}
            return resp;
          });
        };
      }
      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__unigoURL = url;
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        xhr.addEventListener('load', function () {
          try { post(xhr.__unigoURL, xhr.responseText); } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };
    })();
    """#

    /// DOM 提取：课表网格单元格（含课块样式特征）、kblist 列表课块、
    /// 全部表格行文本、学年/学期选中项、门户日程条目、DOM 特征计数。
    /// 网格按 rowspan/colspan 展开有效列，表头行按「星期」定位
    /// （时间段/节次两列在前时星期一不是第 1 列）。
    /// 同源 iframe 一并遍历（正方常用 iframe 嵌页）。
    static let domExtractionScript = #"""
    (function () {
      function txt(el) {
        if (!el) return '';
        return (el.innerText || el.textContent || '')
          .replace(/\u00a0/g, ' ').trim();
      }
      function flat(el) {
        return txt(el).replace(/\s+/g, ' ').slice(0, 200);
      }
      var docs = [document];
      try {
        var frames = document.querySelectorAll('iframe');
        for (var i = 0; i < frames.length; i++) {
          try {
            if (frames[i].contentDocument) docs.push(frames[i].contentDocument);
          } catch (e) {}
        }
      } catch (e) {}

      // 课块样式特征：子树里饱和度最高的文字颜色 + 是否斜体 + class。
      // 页面图例红色斜体=待筛选、蓝色=已选上，原生层据此判定。
      function styleOf(el) {
        var classes = [];
        var bestColor = null, bestSaturation = 40, italic = false;
        var nodes = [el];
        try {
          var descendants = el.querySelectorAll('*');
          for (var i = 0; i < Math.min(descendants.length, 40); i++) {
            nodes.push(descendants[i]);
          }
        } catch (e) {}
        var view = el.ownerDocument ? el.ownerDocument.defaultView : null;
        nodes.forEach(function (node) {
          if (typeof node.className === 'string' && node.className) {
            classes.push(node.className);
          }
          if (!view || !view.getComputedStyle) return;
          try {
            var style = view.getComputedStyle(node);
            if (style.fontStyle === 'italic' ||
                style.fontStyle === 'oblique') italic = true;
            var match = String(style.color || '').match(/\d+/g);
            if (match && match.length >= 3) {
              var r = +match[0], g = +match[1], b = +match[2];
              var saturation = Math.max(r, g, b) - Math.min(r, g, b);
              if (saturation > bestSaturation) {
                bestSaturation = saturation;
                bestColor = style.color;
              }
            }
          } catch (e) {}
        });
        return {
          className: classes.join(' ').slice(0, 200),
          color: bestColor,
          isItalic: italic
        };
      }
      function blockOf(el) {
        return { text: txt(el), style: styleOf(el) };
      }
      // 格内课块：.kbcontent 优先；其次形态像课块的直接子元素；
      // 否则整格一块。
      function blocksOf(cell) {
        var kb = cell.querySelectorAll('.kbcontent');
        if (kb.length > 0) {
          return Array.prototype.map.call(kb, blockOf)
            .filter(function (b) { return b.text; });
        }
        var children = Array.prototype.filter.call(
          cell.children || [], function (child) { return txt(child); });
        if (children.length === 1) return [blockOf(children[0])];
        if (children.length > 1 && children.every(function (child) {
              var t = txt(child);
              return /节|周/.test(t);
            })) {
          return children.map(blockOf);
        }
        var whole = txt(cell);
        return whole ? [blockOf(cell)] : [];
      }
      function selectedOptionText(doc, key) {
        var sel = doc.getElementById(key) ||
          doc.querySelector('select[name="' + key + '"]');
        if (!sel || sel.selectedIndex < 0) return null;
        var opt = sel.options[sel.selectedIndex];
        return opt ? flat(opt) : null;
      }

      var gridCells = [];
      var listBlocks = [];
      var tables = [];
      var scheduleItems = [];
      var seenItems = {};
      var tableCount = 0, kbcontentCount = 0;
      var hasTable1 = false, hasKblist = false;
      var yearText = null, semesterText = null;

      docs.forEach(function (doc) {
        try {
          if (doc.querySelector('#table1')) hasTable1 = true;
          if (doc.querySelector('#kblist_table')) hasKblist = true;
          kbcontentCount += doc.querySelectorAll('.kbcontent').length;
          var allTables = doc.querySelectorAll('table');
          tableCount += allTables.length;
          if (!yearText) yearText = selectedOptionText(doc, 'xnm');
          if (!semesterText) {
            semesterText = selectedOptionText(doc, 'xqm');
          }

          // 列表视图 kblist_table tbody#xq_N
          var bodies = doc.querySelectorAll('#kblist_table tbody[id^="xq_"]');
          bodies.forEach(function (tbody) {
            var weekday = parseInt((tbody.id || '').replace('xq_', ''), 10);
            if (!weekday) return;
            var rows = tbody.querySelectorAll('tr');
            if (rows.length === 0) {
              var whole = txt(tbody);
              if (whole) {
                listBlocks.push({
                  weekday: weekday, text: whole, style: styleOf(tbody)
                });
              }
            } else {
              rows.forEach(function (row) {
                var kb = row.querySelectorAll('.kbcontent');
                if (kb.length > 1) {
                  kb.forEach(function (el) {
                    var text = txt(el);
                    if (text) {
                      listBlocks.push({
                        weekday: weekday, text: text, style: styleOf(el)
                      });
                    }
                  });
                } else {
                  var text = txt(row);
                  if (text) {
                    listBlocks.push({
                      weekday: weekday, text: text, style: styleOf(row)
                    });
                  }
                }
              });
            }
          });

          allTables.forEach(function (table) {
            var isGrid = table.id === 'table1' ||
              table.querySelector('.kbcontent') !== null;
            if (isGrid) {
              extractGrid(table);
            }
            // 通用表格（成绩/考试/空教室/门户日程）
            if (tables.length < 10) {
              var tableRows = [];
              var trs = table.querySelectorAll('tr');
              for (var r = 0; r < Math.min(trs.length, 200); r++) {
                var rowCells = [];
                var tds = trs[r].querySelectorAll('td,th');
                for (var c = 0; c < Math.min(tds.length, 20); c++) {
                  rowCells.push(flat(tds[c]));
                }
                if (rowCells.some(function (v) { return v; })) {
                  tableRows.push(rowCells);
                }
              }
              if (tableRows.length >= 2) tables.push(tableRows);
            }
          });

          // 门户日程条目（SPA 列表非表格）：含节次形态的卡片/列表项。
          // 接口字段未抓到、待真机校准，这里只带回文本供原生层解析。
          var candidates = doc.querySelectorAll(
            'li, [class*="schedule"], [class*="course"], ' +
            '[class*="event"], [class*="calendar"], [class*="card"]');
          for (var k = 0; k < candidates.length &&
               scheduleItems.length < 100; k++) {
            var itemText = txt(candidates[k]);
            if (itemText.length < 4 || itemText.length > 240) continue;
            if (!/第\s*\d+\s*[-~至]\s*\d+\s*节|节次/.test(itemText)) {
              continue;
            }
            if (seenItems[itemText]) continue;
            seenItems[itemText] = true;
            scheduleItems.push(itemText);
          }
        } catch (e) {}
      });

      // 网格提取：展开 rowspan/colspan 得到有效列，
      // 表头行按星期定位，行首取时间段+节次列文本。
      function extractGrid(table) {
        var rows = table.querySelectorAll('tr');
        var occupied = {}; // "row,col" -> cell element
        var placed = [];   // {row, col, cell}
        rows.forEach(function (row, rowIndex) {
          var col = 0;
          var cells = row.cells ||
            row.querySelectorAll('td,th');
          Array.prototype.forEach.call(cells, function (cell) {
            while (occupied[rowIndex + ',' + col]) col++;
            var rowSpan = cell.rowSpan || 1;
            var colSpan = cell.colSpan || 1;
            for (var r = 0; r < rowSpan; r++) {
              for (var c = 0; c < colSpan; c++) {
                occupied[(rowIndex + r) + ',' + (col + c)] = cell;
              }
            }
            placed.push({ row: rowIndex, col: col, cell: cell });
            col += colSpan;
          });
        });
        var headerRow = -1;
        var headerByCol = {};
        placed.forEach(function (item) {
          if (headerRow >= 0) return;
          if (/星期|周[一二三四五六日天]/.test(flat(item.cell))) {
            headerRow = item.row;
          }
        });
        if (headerRow >= 0) {
          Object.keys(occupied).forEach(function (key) {
            var parts = key.split(',');
            if (+parts[0] === headerRow) {
              headerByCol[parts[1]] = flat(occupied[key]);
            }
          });
        }
        var weekdayCols = Object.keys(headerByCol)
          .map(Number)
          .filter(function (col) {
            return /星期|周[一二三四五六日天]/.test(headerByCol[col]);
          })
          .sort(function (a, b) { return a - b; });
        var firstWeekdayCol = weekdayCols.length > 0
          ? weekdayCols[0] : 1;
        placed.forEach(function (item) {
          if (item.row === headerRow) return;
          if (weekdayCols.length > 0 &&
              weekdayCols.indexOf(item.col) < 0) return;
          if (weekdayCols.length === 0 && item.col < 1) return;
          var text = txt(item.cell);
          if (!text) return;
          var leading = [];
          for (var c = 0; c < firstWeekdayCol; c++) {
            var leadCell = occupied[item.row + ',' + c];
            var leadText = leadCell ? flat(leadCell) : '';
            if (leadText && leading.indexOf(leadText) < 0) {
              leading.push(leadText);
            }
          }
          gridCells.push({
            row: item.row,
            column: item.col,
            rowHeader: leading.join(' '),
            columnHeader: headerByCol[item.col] || '',
            text: text,
            blocks: blocksOf(item.cell)
          });
        });
      }

      return JSON.stringify({
        url: location.href,
        title: document.title || '',
        features: {
          tableCount: tableCount,
          hasTable1: hasTable1,
          hasKblistTable: hasKblist,
          kbcontentCount: kbcontentCount,
          bodyTextLength: document.body ? txt(document.body).length : 0,
          hasTermSelects: !!(yearText || semesterText)
        },
        gridCells: gridCells.slice(0, 500),
        listBlocks: listBlocks.slice(0, 200),
        tables: tables,
        scheduleItems: scheduleItems,
        termSelection: { yearText: yearText, semesterText: semesterText }
      });
    })();
    """#
}

private struct CaptureWebView: UIViewRepresentable {
    var session: PageCaptureSession
    var initialURL: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        WebViewNewWindow.configure(configuration)
        let controller = configuration.userContentController
        controller.add(session, name: "unigoCapture")
        controller.addUserScript(WKUserScript(
            source: PageCaptureSession.hookScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = session
        webView.uiDelegate = session
        webView.allowsBackForwardNavigationGestures = true
        session.webView = webView
        Task { @MainActor in
            await PortalSessionStore.restoreToWebView()
            webView.load(URLRequest(url: initialURL))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: ()) {
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: "unigoCapture")
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }
}
