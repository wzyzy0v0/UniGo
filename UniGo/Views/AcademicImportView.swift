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
            case .portalToday: return "打开门户首页"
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
            // 门户校外可直达，不需 WebVPN；教务经 WebVPN 登录。
            self == .portalToday ? PortalConfig.portalURL : PortalConfig.webVPNLoginURL
        }

        var guideSteps: [String] {
            switch self {
            case .portalToday:
                return [
                    "1. 登录信息门户（校外可直达）",
                    "2. 等首页日程加载出当天/本周课程",
                    "3. 点「导入当前页」抓取",
                    "4. 预览确认后合并保存（只补缺，不覆盖完整学期课表）",
                ]
            case .schedule:
                return [
                    "1. 登录 WebVPN（统一身份认证）",
                    "2. 在页面里打开教务系统并点到课表页",
                    "3. 点「导入当前页」抓取课表",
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
            Button("导入当前页") { importCurrentPage() }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func openShortcut() {
        if kind == .portalToday {
            session.load(PortalConfig.portalURL)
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

    private func importCurrentPage() {
        session.captureCurrentPage { payload in
            let captured = session.captured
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
                coverageLabel = "门户首页日程 · 覆盖\(result.coverage.rawValue)"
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

    private var conflictCount: Int {
        previewCourses.filter { candidate in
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
        let importedKeys = Set(previewCourses.map(\.mergeKey))
        let added = previewCourses.filter { existingByKey[$0.mergeKey] == nil }.count
        let removed = existingCourses.filter { !importedKeys.contains($0.mergeKey) }.count
        let changed = previewCourses.filter { candidate in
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
                    previewSummary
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
            LabeledContent("课程时段", value: "\(previewCourses.count) 个")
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
                        Text(course.name).font(.body.weight(.medium))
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
            onSaveCourses?(previewCourses, term, saveMode)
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
    WKNavigationDelegate, WKScriptMessageHandler
{
    @Published var isLoading = true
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
        let hostPath = PortalDiagnostic.hostPath(of: resolved) ?? "未知路径"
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
          var urlHit = /(kbcx|cjcx|kscx|cdjy|schedule|course|kbList)/i.test(u);
          var bodyHit = /(kbList|kcmc|courseName)/.test(text.slice(0, 4000));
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

    /// DOM 提取：课表网格单元格、kblist 列表课块、全部表格行文本、
    /// DOM 特征计数。同源 iframe 一并遍历（正方常用 iframe 嵌页）。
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

      var gridCells = [];
      var listBlocks = [];
      var tables = [];
      var tableCount = 0, kbcontentCount = 0;
      var hasTable1 = false, hasKblist = false;

      docs.forEach(function (doc) {
        try {
          if (doc.querySelector('#table1')) hasTable1 = true;
          if (doc.querySelector('#kblist_table')) hasKblist = true;
          kbcontentCount += doc.querySelectorAll('.kbcontent').length;
          var allTables = doc.querySelectorAll('table');
          tableCount += allTables.length;

          // 列表视图 kblist_table tbody#xq_N
          var bodies = doc.querySelectorAll('#kblist_table tbody[id^="xq_"]');
          bodies.forEach(function (tbody) {
            var weekday = parseInt((tbody.id || '').replace('xq_', ''), 10);
            if (!weekday) return;
            var rows = tbody.querySelectorAll('tr');
            if (rows.length === 0) {
              var whole = txt(tbody);
              if (whole) listBlocks.push({ weekday: weekday, text: whole });
            } else {
              rows.forEach(function (row) {
                var text = txt(row);
                if (text) listBlocks.push({ weekday: weekday, text: text });
              });
            }
          });

          // 网格视图：#table1 或含 kbcontent 的表
          allTables.forEach(function (table) {
            var isGrid = table.id === 'table1' ||
              table.querySelector('.kbcontent') !== null;
            if (isGrid) {
              var rows = table.querySelectorAll('tr');
              var headerCells = rows.length > 0
                ? rows[0].querySelectorAll('td,th') : [];
              rows.forEach(function (row, rowIndex) {
                if (rowIndex === 0) return;
                var cells = row.querySelectorAll('td,th');
                var rowHeader = cells.length > 0 ? flat(cells[0]) : '';
                cells.forEach(function (cell, colIndex) {
                  if (colIndex === 0) return;
                  var text = txt(cell);
                  if (!text) return;
                  gridCells.push({
                    row: rowIndex,
                    column: colIndex,
                    rowHeader: rowHeader,
                    columnHeader: colIndex < headerCells.length
                      ? flat(headerCells[colIndex]) : '',
                    text: text
                  });
                });
              });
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
        } catch (e) {}
      });

      return JSON.stringify({
        url: location.href,
        title: document.title || '',
        features: {
          tableCount: tableCount,
          hasTable1: hasTable1,
          hasKblistTable: hasKblist,
          kbcontentCount: kbcontentCount,
          bodyTextLength: document.body ? txt(document.body).length : 0
        },
        gridCells: gridCells.slice(0, 500),
        listBlocks: listBlocks.slice(0, 200),
        tables: tables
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
        let controller = configuration.userContentController
        controller.add(session, name: "unigoCapture")
        controller.addUserScript(WKUserScript(
            source: PageCaptureSession.hookScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = session
        webView.allowsBackForwardNavigationGestures = true
        session.webView = webView
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: ()) {
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: "unigoCapture")
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
    }
}
