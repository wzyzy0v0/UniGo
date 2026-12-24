import Foundation

/// 信息门户 / 教务的固定入口与可配置项。
///
/// 已确认（PLAN.md 定版）：只服务江苏科技大学张家港校区，
/// 统一身份认证 ids2.just.edu.cn/cas/login，门户 my.just.edu.cn，
/// 与镇江校区共用同一门户。App 只打开官方 CAS 页让用户自己登录，
/// 不接触、不保存门户密码。
///
/// 待实测：教务系统域名与路径未实测。下方的候选地址按正方 jwglxt
/// 常见部署形态列出，登录后先从门户首页链接里自动发现，找不到
/// 才逐个试候选；也可在课表设置里手动填写教务地址覆盖。
enum PortalConfig {
    static let casHost = "ids2.just.edu.cn"
    static let portalHost = "my.just.edu.cn"
    /// 学校 WebVPN 网关（Pulse Secure / Dana）：张家港校区教务
    /// 必须经 WebVPN 访问（2026-12-24 用户真机确认）。
    static let webVPNHost = "vpn.just.edu.cn"
    static let academicHost = "jwxt.just.edu.cn"

    /// 官方 CAS 登录页（不带 service 参数，登录后由容器跳转门户建立会话）。
    static var casLoginURL: URL {
        URL(string: "https://\(casHost)/cas/login")!
    }

    static var portalURL: URL {
        URL(string: "https://\(portalHost)/")!
    }

    /// 官方 WebVPN 登录页，用户在页面内自己输入账号密码。
    static var webVPNLoginURL: URL {
        URL(string: "https://\(webVPNHost)/dana-na/auth/url_default/welcome.cgi")!
    }

    /// 把校内地址改写为 WebVPN 的 DanaInfo 形式：
    /// http://jwxt.just.edu.cn/jwglxt/kbcx/x.html?gnmkdm=N2151
    /// → https://vpn.just.edu.cn/jwglxt/kbcx/,DanaInfo=jwxt.just.edu.cn+x.html?gnmkdm=N2151
    /// https 目标在 DanaInfo 后加 ,SSL。改写规则参考
    /// Koswu/justvpn 的 encode_url（MIT，只读参考，未抄代码）。
    static func webVPNURL(for target: URL) -> URL? {
        guard let host = target.host else { return nil }
        if host == webVPNHost { return target }
        var path = target.path.isEmpty ? "/" : target.path
        let filename: String
        if path.hasSuffix("/") {
            filename = ""
        } else {
            filename = (path as NSString).lastPathComponent
            path = (path as NSString).deletingLastPathComponent
            if !path.hasSuffix("/") { path += "/" }
        }
        let sslFlag = target.scheme?.lowercased() == "https" ? ",SSL" : ""
        var rewritten = "https://\(webVPNHost)\(path),DanaInfo=\(host)\(sslFlag)+\(filename)"
        if let query = target.query, !query.isEmpty {
            rewritten += "?\(query)"
        }
        return URL(string: rewritten)
    }

    /// WebVPN 改写后的教务首页，登录容器用它建立教务会话。
    static var webVPNAcademicURL: URL {
        webVPNURL(for: URL(string: "http://\(academicHost)/jwglxt/")!)!
    }

    /// 教务地址手动覆盖（UserDefaults），如 https://jwglxt.example.edu.cn/jwglxt
    static let jwglBaseOverrideKey = "portal.jwglBaseURL"
    /// 自动发现 / 试通后缓存的教务地址（UserDefaults）
    static let jwglBaseDiscoveredKey = "portal.jwglBaseURL.discovered"
    /// 开学日期（第一周周一），UserDefaults 存 timeIntervalSince1970
    static let semesterStartKey = "portal.semesterStartDate"

    /// 直连候选地址（WebVPN 之后的兜底）。教务处《本科学生选课
    /// 操作指南》（2023-12）公布地址为 http://jwxt.just.edu.cn/jwglxt
    /// （http 不是 https）；https 真机实测连不上，只作末位兜底。
    /// 此前猜测的 jwglxt/jwgl 子域名无法解析、jw 无课表接口，已删。
    static let jwglBaseCandidates: [String] = [
        "http://jwxt.just.edu.cn/jwglxt",
        "https://jwxt.just.edu.cn/jwglxt",
    ]

    /// 待实测：正方课表查询功能号（gnmkdm），不同学校配置可能不同；
    /// 多数部署不校验或只校验登录态，错误时服务端可能返回无权限页。
    static let scheduleGnmkdm = "N2151"

    static var jwglBaseOverride: String? {
        get {
            let value = UserDefaults.standard.string(forKey: jwglBaseOverrideKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (value?.isEmpty == false) ? value : nil
        }
        set {
            if let newValue, !newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                UserDefaults.standard.set(
                    newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                    forKey: jwglBaseOverrideKey
                )
            } else {
                UserDefaults.standard.removeObject(forKey: jwglBaseOverrideKey)
            }
        }
    }

    /// 归一化教务基址：去尾斜杠，保证以 /jwglxt 结尾（用户只填域名时补上）。
    static func normalizedJwglBase(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "http://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        guard let url = URL(string: value), url.host != nil else { return nil }
        if url.path.isEmpty || url.path == "/" {
            value += "/jwglxt"
        }
        return value
    }
}

/// 学期标识，对应正方 jwglxt 的 xnm（学年起始年）/ xqm（学期码）。
///
/// 待实测：正方常见 xqm 编码为 3 = 第一学期（秋）、12 = 第二学期（春）、
/// 16 = 第三学期（夏）；也有学校用 1 / 2。若实测不符，只改这里的映射。
struct AcademicTerm: Equatable, Hashable, Codable {
    /// 学年起始年，如 2026 表示 2026-2027 学年
    var xnm: Int
    /// 正方学期码
    var xqm: Int

    static let firstSemesterCode = 3
    static let secondSemesterCode = 12

    init(xnm: Int, xqm: Int) {
        self.xnm = xnm
        self.xqm = xqm
    }

    var id: String { "\(xnm)-\(xqm)" }

    var label: String {
        let semester: String
        switch xqm {
        case Self.firstSemesterCode: semester = "第一学期"
        case Self.secondSemesterCode: semester = "第二学期"
        case 16: semester = "第三学期"
        default: semester = "学期 \(xqm)"
        }
        return "\(xnm)-\(xnm + 1) 学年\(semester)"
    }

    var shortLabel: String {
        switch xqm {
        case Self.firstSemesterCode: return "\(xnm) 秋"
        case Self.secondSemesterCode: return "\(xnm + 1) 春"
        default: return label
        }
    }

    /// 按日期推测当前学期：9 月至次年 1 月为第一学期，2 至 8 月为第二学期。
    /// 寒暑假边界各校不同，推测结果可在课表页手动切换学期纠正。
    static func current(date: Date = Date(), calendar: Calendar = .current) -> AcademicTerm {
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)
        switch month {
        case 9...12:
            return AcademicTerm(xnm: year, xqm: firstSemesterCode)
        case 1:
            return AcademicTerm(xnm: year - 1, xqm: firstSemesterCode)
        default:
            return AcademicTerm(xnm: year - 1, xqm: secondSemesterCode)
        }
    }

    /// 解析 "2026-3" 形式的学期字符串（PortalService 协议的 term 参数）。
    init?(parsing raw: String) {
        let parts = raw.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        self.init(xnm: parts[0], xqm: parts[1])
    }

    /// 相邻学期列表（上一学期 / 本学期 / 下一学期），供 UI 切换。
    func neighbors() -> [AcademicTerm] {
        let previous: AcademicTerm
        let next: AcademicTerm
        if xqm == Self.firstSemesterCode {
            previous = AcademicTerm(xnm: xnm - 1, xqm: Self.secondSemesterCode)
            next = AcademicTerm(xnm: xnm, xqm: Self.secondSemesterCode)
        } else {
            previous = AcademicTerm(xnm: xnm, xqm: Self.firstSemesterCode)
            next = AcademicTerm(xnm: xnm + 1, xqm: Self.firstSemesterCode)
        }
        return [previous, self, next]
    }
}

/// 学期周次推算。开学日期（第一周周一）可由用户在课表设置里修改，
/// 存 UserDefaults；未设置时按学期粗略推测（秋 9 月第一个周一、
/// 春 2 月下旬周一），推测值只影响「第几周」显示，不影响课表数据本身。
enum AcademicCalendar {
    static let maxWeek = 25

    static var semesterStartDate: Date {
        get {
            let stored = UserDefaults.standard.double(forKey: PortalConfig.semesterStartKey)
            if stored > 0 {
                return monday(of: Date(timeIntervalSince1970: stored))
            }
            return defaultSemesterStart(for: AcademicTerm.current())
        }
        set {
            UserDefaults.standard.set(
                monday(of: newValue).timeIntervalSince1970,
                forKey: PortalConfig.semesterStartKey
            )
        }
    }

    static var hasCustomSemesterStart: Bool {
        UserDefaults.standard.double(forKey: PortalConfig.semesterStartKey) > 0
    }

    /// 某日期所在的教学周（从 1 起；开学前返回 1 以便 UI 钳制显示）。
    static func weekNumber(for date: Date = Date(), start: Date = semesterStartDate) -> Int {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: monday(of: start)),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        return max(1, days / 7 + 1)
    }

    /// 星期几，1 = 周一 … 7 = 周日（与 Course.weekday 同口径）。
    static func weekday(for date: Date = Date()) -> Int {
        let weekday = Calendar.current.component(.weekday, from: date) // 1 = 周日
        return weekday == 1 ? 7 : weekday - 1
    }

    static func monday(of date: Date) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let offset = weekday(for: start) - 1
        return calendar.date(byAdding: .day, value: -offset, to: start) ?? start
    }

    /// 某教学周周一的日期。
    static func mondayOfWeek(_ week: Int, start: Date = semesterStartDate) -> Date {
        Calendar.current.date(
            byAdding: .day, value: (max(1, week) - 1) * 7, to: monday(of: start)
        ) ?? start
    }

    private static func defaultSemesterStart(for term: AcademicTerm) -> Date {
        let calendar = Calendar.current
        var components = DateComponents()
        if term.xqm == AcademicTerm.firstSemesterCode {
            components.year = term.xnm
            components.month = 9
            components.day = 1
        } else {
            components.year = term.xnm + 1
            components.month = 2
            components.day = 24
        }
        let rough = calendar.date(from: components) ?? Date()
        return monday(of: rough)
    }
}

/// 节次作息（仅用于「下一节课」推算与今日列表的参考时间）。
///
/// 待实测：江苏科技大学张家港校区作息未核实，下表为高校常见排布
/// （上午 4 节、下午 4 节、晚上 3 节）。课表网格只显示节次，
/// 不把这里的时间当作官方作息展示；实测后改此表即可。
enum PeriodSchedule {
    /// 每节课的开始时间（时, 分），下标 0 对应第 1 节。
    static let startTimes: [(hour: Int, minute: Int)] = [
        (8, 0), (8, 55), (10, 0), (10, 55),   // 1-4
        (14, 0), (14, 55), (16, 0), (16, 55),  // 5-8
        (19, 0), (19, 55), (20, 50), (21, 45), // 9-12
    ]
    static let periodMinutes = 45
    static let maxPeriod = 12

    static func startDate(period: Int, on day: Date) -> Date? {
        guard (1...startTimes.count).contains(period) else { return nil }
        let time = startTimes[period - 1]
        return Calendar.current.date(
            bySettingHour: time.hour, minute: time.minute, second: 0, of: day
        )
    }

    static func endDate(period: Int, on day: Date) -> Date? {
        guard let start = startDate(period: period, on: day) else { return nil }
        return start.addingTimeInterval(TimeInterval(periodMinutes * 60))
    }
}
