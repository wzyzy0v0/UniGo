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
    /// 学校 WebVPN（恩联 enlink 体系，2026-12-24 浏览器实测）：
    /// 教务页「VPN链接」指向 ids.v.just.edu.cn，与官网 vpn2.just.edu.cn
    /// 同一套，最终落 client.v.just.edu.cn 统一身份认证页。
    /// 门户登录态不等于 WebVPN 登录态，需单独认证一次。
    static let webVPNEntryHost = "ids.v.just.edu.cn"
    static let webVPNGatewayHost = "client.v.just.edu.cn"
    static let academicHost = "jwxt.just.edu.cn"

    static var casLoginURL: URL {
        URL(string: "https://\(casHost)/cas/login")!
    }

    static var portalURL: URL {
        URL(string: "https://\(portalHost)/")!
    }

    /// 官方 WebVPN 登录入口，用户在页面内完成统一身份认证。
    static var webVPNLoginURL: URL {
        URL(string: "https://\(webVPNEntryHost)/")!
    }

    /// 登录容器打开教务时捕获的 WebVPN 改写基址
    /// （形如 https://client.v.just.edu.cn/http/webvpn<编码段>/jwglxt）。
    /// 编码段由网关生成、无法自行构造，只能捕获后复用；待真机实测。
    static let webVPNAcademicBaseKey = "portal.webvpnAcademicBase"
    static var webVPNAcademicBase: String? {
        get { UserDefaults.standard.string(forKey: webVPNAcademicBaseKey) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: webVPNAcademicBaseKey)
            } else {
                UserDefaults.standard.removeObject(forKey: webVPNAcademicBaseKey)
            }
        }
    }

    /// 从 WebVPN 改写 URL 里截出到 /jwglxt 为止的基址并缓存。
    @discardableResult
    static func captureWebVPNAcademicBase(from urlString: String) -> String? {
        guard urlString.contains(webVPNGatewayHost),
              let range = urlString.range(of: "/jwglxt") else { return nil }
        let base = String(urlString[..<range.upperBound])
        webVPNAcademicBase = base
        return base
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
    /// 待真机校准：成绩 / 考试 / 空教室的常见 gnmkdm 假设。
    /// 页面抓取路线优先（见 AcademicImportView），接口路线只作兜底；
    /// 抓不到时诊断信息会带上实际路径与状态码，便于回传校准。
    static let gradesGnmkdm = "N305005"
    static let examsGnmkdm = "N358105"
    static let emptyRoomsGnmkdm = "N2155"

    /// 教务页面路径假设（拼在 WebVPN 改写基址或直连基址之后）。
    /// 仅用于导入容器里的「打开课表页」等快捷按钮；拼错时用户
    /// 仍可在容器里手动点到目标页再点「导入当前页」。
    enum PagePath {
        static let schedule = "/kbcx/xskbcx_cxXskbcxIndex.html?gnmkdm=\(scheduleGnmkdm)&layout=default"
        static let grades = "/cjcx/cjcx_cxXsgrcj.html?gnmkdm=\(gradesGnmkdm)&layout=default"
        static let exams = "/kwgl/kscx_cxXsksxxIndex.html?gnmkdm=\(examsGnmkdm)&layout=default"
        static let emptyRooms = "/cdjy/cdjy_cxKxcdlb.html?gnmkdm=\(emptyRoomsGnmkdm)&layout=default"
    }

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

/// 法定节假日标注（2026-2027 学年，硬编码）。
///
/// 来源口径：按国务院放假安排的历年常识排布（元旦/春节/清明/
/// 劳动节/端午/中秋/国庆的日期与常见连休天数），**待与国务院
/// 2026、2027 年正式放假通知核对**；调休上班日各年不同，
/// 未核对前不标注调休，避免标错。仅用于课表周视图/今日列表
/// 的提示标注，不参与课程过滤（调休补课日仍按课表显示）。
enum HolidayCalendar {
    struct Holiday: Identifiable {
        var name: String
        /// 起止日期（含），本地时区零点
        var start: Date
        var end: Date
        var id: String { "\(name)-\(start.timeIntervalSince1970)" }
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    /// 2026-2027 学年（2026 秋 + 2027 春）节假日，待核对。
    static let holidays2026_2027: [Holiday] = [
        Holiday(name: "中秋节", start: date(2026, 9, 25), end: date(2026, 9, 27)),
        Holiday(name: "国庆节", start: date(2026, 10, 1), end: date(2026, 10, 7)),
        Holiday(name: "元旦", start: date(2027, 1, 1), end: date(2027, 1, 3)),
        // 2027 年春节（除夕 2 月 5 日）常见连休，待核对。
        Holiday(name: "春节", start: date(2027, 2, 5), end: date(2027, 2, 11)),
        Holiday(name: "清明节", start: date(2027, 4, 3), end: date(2027, 4, 5)),
        Holiday(name: "劳动节", start: date(2027, 5, 1), end: date(2027, 5, 5)),
        Holiday(name: "端午节", start: date(2027, 6, 8), end: date(2027, 6, 10)),
    ]

    /// 某天命中的节假日名称（无则 nil）。
    static func holidayName(on day: Date) -> String? {
        let target = Calendar.current.startOfDay(for: day)
        return holidays2026_2027.first {
            target >= Calendar.current.startOfDay(for: $0.start)
                && target <= Calendar.current.startOfDay(for: $0.end)
        }?.name
    }

    /// 某教学周内包含的节假日名称（去重，周次条提示用）。
    static func holidayNames(inWeekStarting monday: Date) -> [String] {
        var names: [String] = []
        for offset in 0..<7 {
            guard let day = Calendar.current.date(byAdding: .day, value: offset, to: monday),
                  let name = holidayName(on: day), !names.contains(name)
            else { continue }
            names.append(name)
        }
        return names
    }
}
