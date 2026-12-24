import Foundation

/// 信息门户 / 教务服务。
///
/// 登录方式（已定版）：混合登录——App 内打开官方 CAS 页面
/// （https://ids2.just.edu.cn/cas/login），用户自己输入账密并处理
/// 验证码；App 只复用登录后的会话 Cookie 原生查询课表，
/// 不接触、不保存门户密码。会话过期重新弹官方页。
///
/// 导入路线（WakeUp 式，真实页面数据优先）：
/// 1. 页面抓取：导入容器里用户登录并打开教务课表页，
///    注入脚本读 DOM / 拦截接口响应，预览确认后写缓存
///    （见 AcademicImportView / SchedulePageCapture）；
/// 2. 门户首页日程：my.just.edu.cn 首页当天/本周课程，
///    轻量兜底与今日课程数据源，合并去重不覆盖完整课表；
/// 3. 本文件的原生接口路线：课表接口已真机实测为 WebVPN 改写
///    基址下 POST kbcx/xskbcx_cxXsgrkb.html?gnmkdm=N2151
///    （旧假设 xskbcx_cxXsKb.html 并列兜底）；成绩/考试/空教室
///    接口仍为常见假设，未经真机校准。
///
/// 成绩 / 考试 / 空教室同理：页面抓取优先，本文件接口兜底，
/// 失败带可复制的脱敏诊断（不含 Cookie/学号/姓名）。
protocol PortalService {
    var isLoggedIn: Bool { get }
    /// 拉取指定学期的课表。term 为 "学年起始年-学期码"，如 "2026-3"。
    func fetchSchedule(term: String) async throws -> [Course]
    /// 退出登录：清除会话 Cookie（Keychain 副本与 WebView 数据存储）。
    func logout()
}

struct Course: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var teacher: String
    var location: String
    /// 星期几，1 = 周一 … 7 = 周日
    var weekday: Int
    /// 起止节次
    var startPeriod: Int
    var endPeriod: Int
    /// 上课周次；为空表示周次文本未能解析，按每周都有处理
    var weeks: [Int]
    /// 周次原文，如 "1-16周"（教务返回什么就展示什么）
    var weeksText: String?
    var courseCode: String?
    /// 教学班名称
    var className: String?
    /// 手动添加的课程（本地存储，与同步课表合并展示，可删改）。
    /// 可选字段保证旧缓存 JSON 仍可解码。
    var isManual: Bool? = nil
    /// 待筛选（尚未选上）：教务课表页红色斜体课块，蓝色为已选上
    /// （2026-12-25 真机截图校准）。true = 待筛选；nil/false =
    /// 已选上或来源未区分（接口/门户/手动）。可选字段保证旧缓存
    /// JSON 仍可解码；导入预览默认不把待筛选混入保存，可勾选包含。
    var isPendingSelection: Bool? = nil

    func isActive(inWeek week: Int) -> Bool {
        weeks.isEmpty || weeks.contains(week)
    }

    var periodLabel: String {
        startPeriod == endPeriod
            ? "第\(startPeriod)节"
            : "第\(startPeriod)-\(endPeriod)节"
    }

    /// 合并去重键：课程名 + 星期 + 节次（门户日程合并、导入合并共用）。
    var mergeKey: String {
        "\(name)|\(weekday)|\(startPeriod)-\(endPeriod)"
    }
}

/// 正方 jwglxt 实现（接口假设见文件头注释，待真机校准）。
final class ZhengfangPortalService: PortalService {
    var isLoggedIn: Bool {
        PortalSessionStore.hasSession
    }

    /// 最近一次请求（课表/成绩/考试/空教室）的脱敏诊断，
    /// 供失败时一键复制回传校准接口。
    private(set) var lastDiagnostics: [PortalDiagnostic] = []

    func fetchSchedule(term: String) async throws -> [Course] {
        guard let academicTerm = AcademicTerm(parsing: term) else {
            throw ServiceError.transport("学期格式不正确")
        }
        return try await fetchSchedule(term: academicTerm)
    }

    // MARK: - 路线

    /// 一条教务访问路线：WebVPN 改写，或直连基址。
    private enum Route {
        /// WebVPN 改写基址（登录容器里打开教务时按实测结构
        /// client.v.just.edu.cn/http/webvpn<编码段>/jwglxt 捕获，
        /// 编码段无法自行构造、只在本机复用）。
        case webVPN(String)
        case direct(String)

        var label: String {
            switch self {
            case .webVPN: return "WebVPN（client.v.just.edu.cn）"
            case .direct(let base): return base
            }
        }

        /// 诊断用标签：只含域名+路径，不带查询串；
        /// WebVPN 改写基址的编码段一律打码，不进诊断/日志。
        var diagnosticLabel: String {
            switch self {
            case .webVPN(let base):
                let redacted = PortalConfig.redactingWebVPNEncoding(
                    in: PortalDiagnostic.hostPath(ofBase: base)
                )
                return "WebVPN \(redacted)"
            case .direct(let base):
                return "直连 \(PortalDiagnostic.hostPath(ofBase: base))"
            }
        }

        var base: String {
            switch self {
            case .webVPN(let base), .direct(let base): return base
            }
        }

        func url(path: String) -> URL? {
            URL(string: base + path)
        }

        var referer: String { base + "/" }
    }

    /// 路线优先级：手动覆盖直连 > WebVPN（张家港校区教务必须经
    /// WebVPN，2026-12-24 用户确认）> 门户首页发现 > http/https 直连兜底。
    /// 课表与教务扩展共用同一套路线逻辑，行为与原课表链路一致。
    private func routes() async -> [Route] {
        if let override = PortalConfig.jwglBaseOverride,
           let normalized = PortalConfig.normalizedJwglBase(override) {
            return [.direct(normalized)]
        }
        var routes: [Route] = []
        if let captured = PortalConfig.webVPNAcademicBase {
            routes.append(.webVPN(captured))
        }
        if let discovered = UserDefaults.standard
            .string(forKey: PortalConfig.jwglBaseDiscoveredKey),
           let normalized = PortalConfig.normalizedJwglBase(discovered),
           !PortalConfig.jwglBaseCandidates.contains(normalized) {
            routes.append(.direct(normalized))
        }
        if let fromPortal = await discoverJwglBaseFromPortal() {
            let route = Route.direct(fromPortal)
            if !routes.contains(where: { $0.label == route.label }) {
                routes.append(route)
            }
        }
        for candidate in PortalConfig.jwglBaseCandidates {
            routes.append(.direct(candidate))
        }
        return routes
    }

    func logout() {
        PortalSessionStore.clearKeychainCookies()
        UserDefaults.standard.removeObject(forKey: PortalConfig.jwglBaseDiscoveredKey)
        Task { @MainActor in
            await PortalSessionStore.clearWebViewData()
        }
    }

    // MARK: - 课表（原生接口路线，页面抓取的兜底）

    func fetchSchedule(term: AcademicTerm) async throws -> [Course] {
        guard isLoggedIn else { throw ServiceError.notLoggedIn }
        lastDiagnostics = []

        // 单条路线失败只记录原因并换下一条；全部失败时汇总报错，
        // 并区分校外需 WebVPN / http 被拦 / 会话过期。
        var attempts: [String] = []
        for route in await routes() {
            do {
                let courses = try await fetchSchedule(term: term, route: route)
                if case .direct(let base) = route {
                    UserDefaults.standard.set(
                        base, forKey: PortalConfig.jwglBaseDiscoveredKey
                    )
                }
                return courses
            } catch let error as ServiceError {
                if case .transport(let detail) = error {
                    attempts.append("\(route.label)：\(detail)")
                    continue
                }
                throw error
            }
        }
        throw ServiceError.transport(
            "课表同步失败。张家港校区校外访问教务需经 WebVPN，"
                + "请点「重新登录」完成 WebVPN 统一身份认证，并在页面里打开一次教务系统后再同步；"
                + "也可以用「导入课表」在教务页面里直接抓取。\n"
                + attempts.joined(separator: "\n")
        )
    }

    private func fetchSchedule(term: AcademicTerm, route: Route) async throws -> [Course] {
        // 已真机实测：课表接口与课表页同 WebVPN 改写基址，
        //   POST {base}/kbcx/xskbcx_cxXsgrkb.html?gnmkdm=N2151
        //   body: xnm=<学年>&xqm=<学期码>&kzlx=ck&xsdm=
        // （xqm 实值仍待核对，见 AcademicTerm 注释。）
        // 旧假设 xskbcx_cxXsKb.html 并列兜底；WebVPN 改写后路径不变。
        let paths = [
            "/kbcx/xskbcx_cxXsgrkb.html?gnmkdm=\(PortalConfig.scheduleGnmkdm)",
            "/kbcx/xskbcx_cxXsKb.html?gnmkdm=\(PortalConfig.scheduleGnmkdm)",
        ]
        var lastError: ServiceError = .transport("教务地址不正确")
        for path in paths {
            do {
                let data = try await requestAcademic(
                    feature: "课表", route: route, path: path,
                    body: formBody([
                        ("xnm", "\(term.xnm)"), ("xqm", "\(term.xqm)"),
                        ("kzlx", "ck"), ("xsdm", ""),
                    ])
                )
                do {
                    let courses = try ZhengfangScheduleParser.parse(data: data)
                    recordDiagnostic(
                        feature: "课表", route: route, outcome: "成功，\(courses.count) 门课程时段"
                    )
                    return courses
                } catch ZhengfangScheduleParser.ParseError.htmlResponse {
                    throw ServiceError.transport(htmlFailureMessage(data: data, fallback: "教务返回了非课表页面"))
                } catch {
                    throw ServiceError.transport("课表数据格式无法识别")
                }
            } catch let error as ServiceError {
                lastError = error
                continue
            }
        }
        throw lastError
    }

    // MARK: - 成绩 / 考试 / 空教室（接口兜底，假设待真机校准）

    /// 成绩：假设 POST cjcx/cjcx_cxXsgrcj.html?doType=query&gnmkdm=N305005
    /// （调研校准口径，待本校真机验证），参数 xnm/xqm
    /// （xqm 编码与课表一致）+ jqGrid 分页参数，响应 items 分页。
    func fetchGrades(term: AcademicTerm) async throws -> [GradeRecord] {
        try await fetchAcademicList(feature: "成绩") { route in
            let data = try await requestAcademic(
                feature: "成绩", route: route,
                path: "/cjcx/cjcx_cxXsgrcj.html?doType=query&gnmkdm=\(PortalConfig.gradesGnmkdm)",
                body: formBody(jqGridBody(term: term))
            )
            return try parseList(data: data, feature: "成绩") {
                try AcademicParsers.parseGrades(data: $0)
            }
        }
    }

    /// 考试：假设 POST kwgl/kscx_cxXsksxxIndex.html?gnmkdm=N358105，
    /// 参数 xnm/xqm + jqGrid 分页参数。
    func fetchExams(term: AcademicTerm) async throws -> [ExamRecord] {
        try await fetchAcademicList(feature: "考试") { route in
            let data = try await requestAcademic(
                feature: "考试", route: route,
                path: "/kwgl/kscx_cxXsksxxIndex.html?gnmkdm=\(PortalConfig.examsGnmkdm)",
                body: formBody(jqGridBody(term: term))
            )
            return try parseList(data: data, feature: "考试") {
                try AcademicParsers.parseExams(data: $0)
            }
        }
    }

    /// 空教室：假设 POST cdjy/cdjy_cxKxcdlb.html?doType=query&gnmkdm=N2155
    /// （调研校准口径，待本校真机验证）。zcd 为周次位掩码
    /// （第 n 周 = 2^(n-1)）、jcd 为节次位掩码（第 n 节 = 2^(n-1)）；
    /// 该接口字段缺一可能返回 500，故校区/教学楼/场地类别等
    /// 常见字段一并给全（空字符串表示不限），查不到优雅降级。
    func fetchEmptyRooms(
        term: AcademicTerm, query: EmptyRoomQuery
    ) async throws -> [EmptyRoom] {
        try await fetchAcademicList(feature: "空教室") { route in
            // 位掩码：周次与节次各占一位（调研口径，待真机校准）。
            let weekMask = 1 << max(0, query.week - 1)
            var periodMask = 0
            for period in query.startPeriod...max(query.startPeriod, query.endPeriod) {
                periodMask |= 1 << max(0, period - 1)
            }
            var fields = jqGridBody(term: term)
            fields += [
                ("xqh_id", ""), ("jxl_id", ""), ("cdlb_id", ""),
                ("cdmc", ""), ("lh", ""), ("jyfs", "0"),
                ("zcd", "\(weekMask)"),
                ("xqj", "\(query.weekday)"),
                ("jcd", "\(periodMask)"),
            ]
            let data = try await requestAcademic(
                feature: "空教室", route: route,
                path: "/cdjy/cdjy_cxKxcdlb.html?doType=query&gnmkdm=\(PortalConfig.emptyRoomsGnmkdm)",
                body: formBody(fields)
            )
            return try parseList(data: data, feature: "空教室") {
                try AcademicParsers.parseEmptyRooms(data: $0)
            }
        }
    }

    private func jqGridBody(term: AcademicTerm) -> [(String, String)] {
        [
            ("xnm", "\(term.xnm)"), ("xqm", "\(term.xqm)"),
            ("_search", "false"),
            ("nd", "\(Int(Date().timeIntervalSince1970 * 1000))"),
            ("queryModel.showCount", "5000"),
            ("queryModel.currentPage", "1"),
            ("queryModel.sortName", ""),
            ("queryModel.sortOrder", "asc"),
            ("time", "0"),
        ]
    }

    /// 教务扩展通用流程：逐路线尝试，全部失败抛带诊断的错误。
    private func fetchAcademicList<T>(
        feature: String,
        attempt: (Route) async throws -> [T]
    ) async throws -> [T] {
        guard isLoggedIn else { throw ServiceError.notLoggedIn }
        lastDiagnostics = []
        var attempts: [String] = []
        for route in await routes() {
            do {
                let items = try await attempt(route)
                if case .direct(let base) = route {
                    UserDefaults.standard.set(
                        base, forKey: PortalConfig.jwglBaseDiscoveredKey
                    )
                }
                recordDiagnostic(
                    feature: feature, route: route, outcome: "成功，\(items.count) 条"
                )
                return items
            } catch let error as ServiceError {
                if case .transport(let detail) = error {
                    attempts.append("\(route.label)：\(detail)")
                    continue
                }
                throw error
            }
        }
        throw AcademicFetchError(
            message: "\(feature)查询失败。接口路径为常见假设、待真机校准；"
                + "可改用「页面导入」在教务页面里直接抓取，或复制诊断回传校准。\n"
                + attempts.joined(separator: "\n"),
            diagnostics: lastDiagnostics
        )
    }

    private func parseList<T>(
        data: Data, feature: String, parse: (Data) throws -> [T]
    ) throws -> [T] {
        do {
            return try parse(data)
        } catch AcademicParsers.ParseError.htmlResponse {
            throw ServiceError.transport(
                htmlFailureMessage(data: data, fallback: "教务返回了非\(feature)页面")
            )
        } catch {
            throw ServiceError.transport("\(feature)数据格式无法识别")
        }
    }

    // MARK: - 单条路线的请求与失败分类

    /// 向一条路线发 POST 并做通用失败分类（登录重定向 / 状态码），
    /// 成功返回响应体；每次尝试都记一条脱敏诊断。
    private func requestAcademic(
        feature: String, route: Route, path: String, body: String
    ) async throws -> Data {
        guard let url = route.url(path: path) else {
            throw ServiceError.transport("教务地址不正确")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(
            "application/x-www-form-urlencoded; charset=UTF-8",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json, text/javascript, */*; q=0.01",
                         forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(route.referer, forHTTPHeaderField: "Referer")
        request.httpBody = body.data(using: .utf8)

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await perform(request)
        } catch let error as ServiceError {
            recordDiagnostic(
                feature: feature, route: route, path: path,
                outcome: error.errorDescription ?? "请求失败"
            )
            throw error
        }

        func fail(_ message: String) -> ServiceError {
            lastDiagnostics.append(PortalDiagnostic(
                feature: feature,
                route: route.diagnosticLabel,
                httpStatus: response.statusCode,
                finalHostPath: PortalDiagnostic.hostPath(of: response.url)
                    .map { PortalConfig.redactingWebVPNEncoding(in: $0) },
                businessCode: businessCode(in: data),
                responseBytes: data.count,
                snippet: PortalDiagnostic.redactedSnippet(from: data),
                outcome: message
            ))
            return .transport(message)
        }

        // 会话过期时教务会 302 到 CAS，URLSession 跟随重定向后
        // 最终落在 ids2 域名；也可能直接返回登录页 HTML。
        if let finalURL = response.url, isLoginURL(finalURL) {
            throw fail(
                finalURL.host == PortalConfig.webVPNGatewayHost || finalURL.host == PortalConfig.webVPNEntryHost
                    ? "WebVPN 会话已过期，请重新登录 WebVPN"
                    : "门户会话已过期，请重新登录"
            )
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw fail("会话已过期或无访问权限，请重新登录 WebVPN")
        }
        if response.statusCode == 404 {
            throw fail("该教务地址无此接口")
        }
        guard (200...299).contains(response.statusCode) else {
            throw fail("教务系统返回 \(response.statusCode)")
        }
        lastDiagnostics.append(PortalDiagnostic(
            feature: feature,
            route: route.diagnosticLabel,
            httpStatus: response.statusCode,
            finalHostPath: PortalDiagnostic.hostPath(of: response.url)
                    .map { PortalConfig.redactingWebVPNEncoding(in: $0) },
            businessCode: businessCode(in: data),
            responseBytes: data.count,
            snippet: PortalDiagnostic.redactedSnippet(from: data),
            outcome: "HTTP 成功，待解析"
        ))
        return data
    }

    private func recordDiagnostic(
        feature: String, route: Route, path: String? = nil, outcome: String
    ) {
        lastDiagnostics.append(PortalDiagnostic(
            feature: feature,
            route: route.diagnosticLabel,
            httpStatus: nil,
            finalHostPath: path.flatMap {
                PortalDiagnostic.hostPath(of: route.url(path: $0))
            }.map { PortalConfig.redactingWebVPNEncoding(in: $0) },
            businessCode: nil,
            responseBytes: nil,
            snippet: nil,
            outcome: outcome
        ))
    }

    /// 响应 JSON 里的业务码（code/status 等常见键），仅供诊断。
    private func businessCode(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        for key in ["code", "status", "retCode", "errorCode"] {
            if let value = dict[key] as? NSNumber { return "\(key)=\(value.stringValue)" }
            if let value = dict[key] as? String, value.count <= 16 {
                return "\(key)=\(value)"
            }
        }
        return nil
    }

    /// 200 但返回 HTML：多半是登录页或无权限页。
    /// 含 CAS 标记按会话过期处理，否则按地址不对换候选。
    private func htmlFailureMessage(data: Data, fallback: String) -> String {
        let text = String(data: data.prefix(4096), encoding: .utf8)?.lowercased() ?? ""
        if text.contains("enlink") || text.contains("校外访问请登录") {
            return "WebVPN 未登录或会话已过期，请重新登录 WebVPN"
        }
        if text.contains("cas/login") || text.contains(PortalConfig.casHost) {
            return "门户会话已过期，请重新登录"
        }
        return fallback
    }

    private func formBody(_ fields: [(String, String)]) -> String {
        fields.map { key, value in
            let encoded = value.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            ) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
    }

    /// 从门户首页 HTML 的 href 里找教务链接，推导教务基址。
    /// 门户需登录态；拿不到或找不到都返回 nil，交给 WebVPN 与直连兜底。
    /// 同时认 WebVPN 改写链接并捕获改写基址。待实测：门户首页链接形态未验证。
    private func discoverJwglBaseFromPortal() async -> String? {
        var request = URLRequest(url: PortalConfig.portalURL)
        request.timeoutInterval = 15
        guard let (data, response) = try? await perform(request),
              (200...299).contains(response.statusCode),
              let html = String(data: data, encoding: .utf8)
        else { return nil }

        // href="..." 里的教务链接优先，其次全文匹配。
        let hrefPattern = #"href\s*=\s*["']([^"']*jwglxt[^"']*)["']"#
        var candidates: [String] = []
        if let regex = try? NSRegularExpression(
            pattern: hrefPattern, options: [.caseInsensitive]
        ) {
            for match in regex.matches(
                in: html, range: NSRange(html.startIndex..., in: html)
            ) {
                if let range = Range(match.range(at: 1), in: html) {
                    candidates.append(String(html[range]))
                }
            }
        }
        let barePattern = #"https?://[A-Za-z0-9.-]+\.just\.edu\.cn(?::\d+)?/jwglxt"#
        if let regex = try? NSRegularExpression(pattern: barePattern),
           let match = regex.firstMatch(
               in: html, range: NSRange(html.startIndex..., in: html)
           ),
           let range = Range(match.range, in: html) {
            candidates.append(String(html[range]))
        }

        for candidate in candidates {
            let decoded = candidate.replacingOccurrences(of: "&amp;", with: "&")
            // WebVPN 改写链接：捕获改写基址供原生查询复用。
            if decoded.contains(PortalConfig.webVPNGatewayHost),
               let captured = PortalConfig.captureWebVPNAcademicBase(from: decoded) {
                return captured
            }
            if decoded.contains("://") {
                if let base = PortalConfig.normalizedJwglBase(decoded) {
                    // 截到 /jwglxt 为止，去掉后续路径与参数。
                    if let range = base.range(of: "/jwglxt") {
                        return String(base[..<range.upperBound])
                    }
                    return base
                }
            }
        }
        return nil
    }

    // MARK: - 带会话 Cookie 的请求

    /// 用独立 Cookie 存储的 URLSession 发请求：
    /// 注入 Keychain 里的会话 Cookie，允许跟随 SSO 重定向
    /// （教务无会话时跳 CAS，CAS 凭 TGC 免密跳回并种下教务会话），
    /// 完成后把刷新到的 Cookie 回写 Keychain。
    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        let cookieStorage = configuration.httpCookieStorage ?? HTTPCookieStorage.shared
        for stored in PortalSessionStore.loadCookies() {
            if let cookie = stored.httpCookie {
                cookieStorage.setCookie(cookie)
            }
        }
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            if let cookies = cookieStorage.cookies, !cookies.isEmpty {
                PortalSessionStore.merge(cookies: cookies)
            }
            guard let http = response as? HTTPURLResponse else {
                throw ServiceError.transport("教务系统响应异常")
            }
            return (data, http)
        } catch let error as ServiceError {
            throw error
        } catch let error as URLError {
            throw ServiceError.transport(Self.describe(error, host: request.url?.host))
        } catch {
            throw ServiceError.transport(error.localizedDescription)
        }
    }

    /// URLError 转可定位的中文原因，带域名。
    private static func describe(_ error: URLError, host: String?) -> String {
        let target = host ?? "教务系统"
        switch error.code {
        case .cannotFindHost, .dnsLookupFailed:
            return "\(target) 域名无法解析"
        case .cannotConnectToHost:
            return "无法连接 \(target)（校外直连教务不通，需经 WebVPN）"
        case .timedOut:
            return "连接 \(target) 超时"
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return "\(target) 证书校验失败"
        case .notConnectedToInternet, .networkConnectionLost:
            return "网络未连接"
        case .appTransportSecurityRequiresSecureConnection:
            return "\(target) 的 http 请求被系统安全策略拦截"
        default:
            return "\(target)：\(error.localizedDescription)"
        }
    }

    private func isLoginURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == PortalConfig.casHost { return true }
        let path = url.path.lowercased()
        if host == PortalConfig.webVPNGatewayHost || host == PortalConfig.webVPNEntryHost {
            return path.contains("/cas/login")
        }
        return path.contains("/cas/login")
    }
}
