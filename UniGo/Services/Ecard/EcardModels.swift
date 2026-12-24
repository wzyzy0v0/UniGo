import Foundation

/// 科港 ecard 数据模型。
///
/// 接口依据《科港ecard逆向分析文档》v2.0（2026-12-24 实测）：
/// 余额单位为分，账单金额单位为元，禁止混用。
/// `accountinfo` 响应含 privateKey / idno / mobile / cardno 等敏感字段，
/// 本模块只解需要的字段，敏感字段不进模型、不进日志、不落盘。

/// 账户信息（/miniprogram/accountinfo，只取展示字段）。
struct EcardAccount: Equatable {
    /// 校园卡余额（元，由分换算）
    var balance: Decimal
    /// 补助余额（元，由分换算；无此字段时为 nil）
    var subsidyBalance: Decimal?
    /// 卡状态原文（服务端编码，未做语义映射）
    var cardStatus: String?
    /// 卡有效期原文（服务端格式，未做解析）
    var expireDate: String?
    /// 姓名（accountinfo.name，校园码页展示）
    var name: String?
    /// 学号（accountinfo.stuempno，展示时打码）
    var stuempno: String?

    var maskedStuempno: String? {
        guard let stuempno, stuempno.count > 4 else { return stuempno }
        return String(stuempno.prefix(2)) + "****" + String(stuempno.suffix(2))
    }
}

/// 一条账单（/miniprogram/getbilldata 的 data.list 条目）。
struct EcardBill: Identifiable, Equatable {
    /// 服务端未给条目 id，由时间+金额+来源+序号拼装，仅作列表标识。
    var id: String
    /// 商户 / 来源（routeinfo）
    var title: String
    /// 金额（元，负数为消费）
    var amount: Decimal
    /// 交易时间（paytime，yyyyMMddHHmmss）
    var date: Date?
    /// 交易类型：1 充值、2 消费，其余为服务端原文编码
    var tradeType: Int?

    var tradeTypeLabel: String {
        switch tradeType {
        case 1: return "充值"
        case 2: return "消费"
        default: return "其他"
        }
    }
}

/// 一页账单。
struct EcardBillPage: Equatable {
    var bills: [EcardBill]
    /// 当前页码（从 1 起，待真机核对）
    var pageNo: Int
    /// 总页数（data.totalPage；缺失时按 1 处理）
    var totalPage: Int
    /// 按 tradetype 的合计（元，data.totlist）
    var totals: [Int: Decimal]

    var hasMore: Bool { pageNo < totalPage }
}

/// 功能入口（funcPart，verno=116 实测 9 项，静态渲染）。
///
/// 除校园码在 App 内实现外，其余入口一律跳转科港 ecard 小程序：
/// 充值支付绑微信支付，独立 App 无通道，本模块不做充值。
struct EcardFuncItem: Identifiable, Equatable {
    var id: String
    var title: String
    var systemImage: String
    /// true 为常用功能（big），false 为卡务中心（small）
    var isPrimary: Bool
    /// true 表示 App 内实现（仅校园码），false 表示跳转小程序
    var isInApp: Bool

    static let all: [EcardFuncItem] = [
        EcardFuncItem(id: "offline", title: "校园码", systemImage: "qrcode",
                      isPrimary: true, isInApp: true),
        EcardFuncItem(id: "charge", title: "卡充值", systemImage: "plus.circle",
                      isPrimary: true, isInApp: false),
        EcardFuncItem(id: "reportLoss", title: "挂失解挂", systemImage: "exclamationmark.shield",
                      isPrimary: false, isInApp: false),
        EcardFuncItem(id: "getPhoto", title: "照片采集", systemImage: "person.crop.rectangle",
                      isPrimary: false, isInApp: false),
        EcardFuncItem(id: "changePwd", title: "密码修改", systemImage: "key",
                      isPrimary: false, isInApp: false),
        EcardFuncItem(id: "changeQuota", title: "限额修改", systemImage: "slider.horizontal.3",
                      isPrimary: false, isInApp: false),
        EcardFuncItem(id: "elecQuery", title: "电费缴纳", systemImage: "bolt",
                      isPrimary: false, isInApp: false),
        EcardFuncItem(id: "bathCode", title: "用水口令", systemImage: "drop",
                      isPrimary: false, isInApp: false),
        EcardFuncItem(id: "custom09", title: "校园宿管", systemImage: "building.2",
                      isPrimary: false, isInApp: false),
    ]
}

/// 服务端 JSON 宽松取值：同一字段在不同响应里可能是数字或字符串。
enum EcardJSON {
    static func string(_ dict: [String: Any], _ key: String) -> String? {
        switch dict[key] {
        case let value as String:
            return value.isEmpty ? nil : value
        case let value as NSNumber:
            return value.stringValue
        default:
            return nil
        }
    }

    static func int(_ dict: [String: Any], _ key: String) -> Int? {
        switch dict[key] {
        case let value as NSNumber:
            return value.intValue
        case let value as String:
            return Int(value) ?? Double(value).map { Int($0) }
        default:
            return nil
        }
    }

    /// 金额转 Decimal：字符串走精确解析，数字经 NSDecimalNumber 中转。
    static func decimal(_ dict: [String: Any], _ key: String) -> Decimal? {
        switch dict[key] {
        case let value as String:
            return Decimal(string: value)
        case let value as NSNumber:
            return value.decimalValue
        default:
            return nil
        }
    }

    /// 分转元（余额、补助余额用）。
    static func yuanFromFen(_ dict: [String: Any], _ key: String) -> Decimal? {
        guard let fen = decimal(dict, key) else { return nil }
        return fen / 100
    }
}

/// 金额展示格式化（元，两位小数）。
enum EcardFormat {
    static func yuan(_ amount: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: NSDecimalNumber(decimal: amount)) ?? "\(amount)"
    }

    static func signedYuan(_ amount: Decimal) -> String {
        amount > 0 ? "+\(yuan(amount))" : yuan(amount)
    }

    /// 剩余时间文案，如「1 小时 23 分钟」「45 秒」。
    static func remaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return "\(total / 3600) 小时 \((total % 3600) / 60) 分钟"
        }
        if total >= 60 {
            return "\(total / 60) 分钟 \(total % 60) 秒"
        }
        return "\(total) 秒"
    }
}
