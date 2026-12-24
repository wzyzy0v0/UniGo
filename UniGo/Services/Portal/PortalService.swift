import Foundation

/// 信息门户 / 教务服务。
///
/// 登录方式（已定版）：混合登录——App 内打开官方 CAS 页面
/// （https://ids2.just.edu.cn/cas/login），用户自己输入账密并处理
/// 验证码；App 只复用登录后的会话 Cookie 原生查询课表，
/// 不接触、不保存门户密码。会话过期重新弹官方页。
///
/// 本轮范围：只做课表。成绩 / 考试 / 空教室 / 图书馆第二版。
///
/// 待实测：教务接口未经真机验证。下方按正方 jwglxt 学生课表查询
/// 的常见结构编写（POST kbcx/xskbcx_cxXsKb.html，参数 xnm/xqm），
/// 教务域名先从门户首页链接自动发现，找不到再试候选地址，
/// 也可在课表设置里手动填写。不要把本文件当作已打通的证据。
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

    func isActive(inWeek week: Int) -> Bool {
        weeks.isEmpty || weeks.contains(week)
    }

    var periodLabel: String {
        startPeriod == endPeriod
            ? "第\(startPeriod)节"
            : "第\(startPeriod)-\(endPeriod)节"
    }
}

/// 正方 jwglxt 课表实现（接口假设见文件头注释，待实测）。
final class ZhengfangPortalService: PortalService {
    var isLoggedIn: Bool {
        PortalSessionStore.hasSession
    }

    func fetchSchedule(term: String) async throws -> [Course] {
        guard let academicTerm = AcademicTerm(parsing: term) else {
            throw ServiceError.transport("学期格式不正确")
        }
        return try await fetchSchedule(term: academicTerm)
    }

    /// 一条教务访问路线：WebVPN 改写，或直连基址。
    private enum Route {
        case webVPN
        case direct(String)

        var label: String {
            switch self {
            case .webVPN: return "WebVPN（vpn.just.edu.cn）"
            case .direct(let base): return base
            }
        }

        func scheduleURL(term: AcademicTerm) -> URL? {
            let path = "/kbcx/xskbcx_cxXsKb.html?gnmkdm=\(PortalConfig.scheduleGnmkdm)"
            switch self {
            case .webVPN:
                guard let target = URL(
                    string: "http://\(PortalConfig.academicHost)/jwglxt\(path)"
                ) else { return nil }
                return PortalConfig.webVPNURL(for: target)
            case .direct(let base):
                return URL(string: base + path)
            }
        }

        var referer: String {
            switch self {
            case .webVPN:
                return PortalConfig.webVPNAcademicURL.absoluteString
            case .direct(let base):
                return base + "/"
            }
        }
    }

    func fetchSchedule(term: AcademicTerm) async throws -> [Course] {
        guard isLoggedIn else { throw ServiceError.notLoggedIn }

        // 路线优先级：手动覆盖直连 > WebVPN（张家港校区教务必须经
        // WebVPN，2026-12-24 用户确认）> 门户首页发现 > http/https 直连兜底。
        // 单条路线失败只记录原因并换下一条；全部失败时汇总报错，
        // 并区分校外需 WebVPN / http 被拦 / 会话过期。
        var routes: [Route] = []
        if let override = PortalConfig.jwglBaseOverride,
           let normalized = PortalConfig.normalizedJwglBase(override) {
            routes = [.direct(normalized)]
        } else {
            routes.append(.webVPN)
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
        }

        var attempts: [String] = []
        for route in routes {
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
            "课表同步失败。张家港校区教务需经 WebVPN 访问，"
                + "请点「重新登录」在学校 WebVPN 页登录后再同步。\n"
                + attempts.joined(separator: "\n")
        )
    }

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

    func isActive(inWeek week: Int) -> Bool {
        weeks.isEmpty || weeks.contains(week)
    }

    var periodLabel: String {
        startPeriod == endPeriod
            ? "第\(startPeriod)节"
            : "第\(startPeriod)-\(endPeriod)节"
    }
}

/// 正方 jwglxt 课表实现（接口假设见文件头注释，待实测）。
final class ZhengfangPortalService: PortalService {
    var isLoggedIn: Bool {
        PortalSessionStore.hasSession
    }

    func fetchSchedule(term: String) async throws -> [Course] {
        guard let academicTerm = AcademicTerm(parsing: term) else {
            throw ServiceError.transport("学期格式不正确")
        }
        return try await fetchSchedule(term: academicTerm)
    }

    func fetchSchedule(term: AcademicTerm) async throws -> [Course] {
        guard isLoggedIn else { throw ServiceError.notLoggedIn }

        // 地址优先级：手动覆盖 > 已发现并试通的缓存 > 门户首页发现 > 候选逐个试。
        // 只有「地址不对」类失败（连不上 / 404）才换下一个候选；
        // 会话过期直接抛 notLoggedIn，让 UI 弹官方登录页，不盲目重试。
        var bases: [String] = []
        if let override = PortalConfig.jwglBaseOverride,
           let normalized = PortalConfig.normalizedJwglBase(override) {
            bases = [normalized]
        } else {
            if let discovered = UserDefaults.standard
                .string(forKey: PortalConfig.jwglBaseDiscoveredKey),
               let normalized = PortalConfig.normalizedJwglBase(discovered) {
                bases.append(normalized)
            }
            if let fromPortal = await discoverJwglBaseFromPortal(),
               !bases.contains(fromPortal) {
                bases.append(fromPortal)
            }
            for candidate in PortalConfig.jwglBaseCandidates
            where !bases.contains(candidate) {
                bases.append(candidate)
            }
        }

        var attempts: [String] = []
        for base in bases {
            do {
                let courses = try await fetchSchedule(term: term, base: base)
                UserDefaults.standard.set(base, forKey: PortalConfig.jwglBaseDiscoveredKey)
                return courses
            } catch let error as ServiceError {
                switch error {
                case .notLoggedIn:
                    throw error
                case .transport(let detail):
                    attempts.append("\(base)：\(detail)")
                    continue
                default:
                    throw error
                }
            }
        }
        // 全部候选失败时把每个地址的失败原因一并报出，便于定位
        // 是域名不通、证书问题还是接口路径不对；重试走课表页「重试」。
        throw ServiceError.transport(
            "课表同步失败，已尝试 \(attempts.count) 个教务地址。\n"
                + attempts.joined(separator: "\n")
        )
    }

    func logout() {
        PortalSessionStore.clearKeychainCookies()
        UserDefaults.standard.removeObject(forKey: PortalConfig.jwglBaseDiscoveredKey)
        Task { @MainActor in
            await PortalSessionStore.clearWebViewData()
        }
    }

    // MARK: - 单个教务地址的请求

    private func fetchSchedule(term: AcademicTerm, route: Route) async throws -> [Course] {
        // 待实测：正方常见路径与参数。
        //   POST {base}/kbcx/xskbcx_cxXsKb.html?gnmkdm=N2151
        //   body: xnm=<学年>&xqm=<学期码>&kzlx=ck
        // WebVPN 路线把同一地址改写为 DanaInfo 形式后发出。
        guard let url = route.scheduleURL(term: term) else {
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
        let body = "xnm=\(term.xnm)&xqm=\(term.xqm)&kzlx=ck"
        request.httpBody = body.data(using: .utf8)

        let (data, response) = try await perform(request)

        // 会话过期时教务会 302 到 CAS，URLSession 跟随重定向后
        // 最终落在 ids2 域名；也可能直接返回登录页 HTML。
        if let finalURL = response.url, isLoginURL(finalURL) {
            throw ServiceError.transport(
                finalURL.host == PortalConfig.webVPNHost
                    ? "WebVPN 会话已过期，请重新登录 WebVPN"
                    : "门户会话已过期，请重新登录"
            )
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw ServiceError.transport("会话已过期或无访问权限，请重新登录 WebVPN")
        }
        if response.statusCode == 404 {
            throw ServiceError.transport("该教务地址无课表接口")
        }
        guard (200...299).contains(response.statusCode) else {
            throw ServiceError.transport("教务系统返回 \(response.statusCode)")
        }

        do {
            return try ZhengfangScheduleParser.parse(data: data)
        } catch ZhengfangScheduleParser.ParseError.htmlResponse {
            // 200 但返回 HTML：多半是登录页或无权限页。
            // 含 CAS 标记按会话过期处理，否则按地址不对换候选。
            let text = String(data: data.prefix(4096), encoding: .utf8)?.lowercased() ?? ""
            if text.contains("dana-na/auth") || text.contains("welcome.cgi") {
                throw ServiceError.transport("WebVPN 未登录或会话已过期，请重新登录 WebVPN")
            }
            if text.contains("cas/login") || text.contains(PortalConfig.casHost) {
                throw ServiceError.transport("门户会话已过期，请重新登录")
            }
            throw ServiceError.transport("教务返回了非课表页面")
        } catch {
            throw ServiceError.business(code: -1, message: "课表数据格式无法识别")
        }
    }

    /// 从门户首页 HTML 的 href 里找教务链接，推导教务基址。
    /// 门户需登录态；拿不到或找不到都返回 nil，交给 WebVPN 与直连兜底。
    /// 同时认 DanaInfo 改写链接（门户经 WebVPN 打开时链接会被改写），
    /// 还原出校内主机名。待实测：门户首页链接形态未验证。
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
            // DanaInfo 改写链接：还原校内主机，走 http 直连基址。
            if let dana = decoded.range(of: "DanaInfo=") {
                let rest = decoded[dana.upperBound...]
                let host = rest.prefix { $0 != "," && $0 != "+" && $0 != "/" }
                if host.hasSuffix(".just.edu.cn") {
                    return PortalConfig.normalizedJwglBase("http://\(host)/jwglxt")
                }
                continue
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
        if host == PortalConfig.webVPNHost {
            return path.contains("/dana-na/auth/")
        }
        return path.contains("/cas/login")
    }
}
