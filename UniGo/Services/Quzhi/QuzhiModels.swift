import Foundation

// 趣智校园数据模型。字段口径以《趣智校园逆向分析文档》为准，
// 宽松解码（数字/字符串混给）借鉴 LinYu iOS（MIT）的 ApiModels。

/// 热水模块错误。业务码语义见 QuzhiShell。
enum QuzhiError: LocalizedError, Equatable {
    case notLoggedIn
    case sessionExpired            // errorCode 8，被挤号
    case transport(String)
    case business(code: Int, message: String)
    case deviceOffline             // 306，云端下发不到，可兜底蓝牙
    case deviceInUseByOthers
    case useCodeQuotaExhausted     // 79
    case unconfirmed(String)       // 请求可能已生效但未确认，不能当成功也不能当失败
    case bluetoothUnavailable(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "未登录趣智校园"
        case .sessionExpired: return "登录已失效，请重新登录"
        case .transport(let m): return m
        case .business(_, let m): return m
        case .deviceOffline: return "设备不在线"
        case .deviceInUseByOthers: return "设备正在使用中"
        case .useCodeQuotaExhausted: return "今日洗澡码生成次数已用完，请明天再来"
        case .unconfirmed(let m): return m
        case .bluetoothUnavailable(let m): return m
        case .invalidInput(let m): return m
        }
    }
}

/// 服务端统一响应外壳 `{ success, errorCode, errorMessage, data }`。
struct QuzhiResponse<T: Decodable>: Decodable {
    let success: Bool
    let data: T?
    let errorCode: Int?
    let errorMessage: String?
    let msg: String?

    var isSuccess: Bool { QuzhiShell.isSuccess(success: success, errorCode: errorCode) }
    var displayMessage: String? { errorMessage ?? msg }
}

/// 只关心外壳的接口用：data 形状各异（null/字符串/对象），一律忽略。
struct EmptyData: Decodable {
    init(from decoder: Decoder) throws {}
}

/// 服务端数字字段有的给数字、有的给字符串，统一宽松读取。
struct AnyNumber: Codable, Equatable {
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
    let value: Double?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) { value = d; return }
        if let i = try? c.decode(Int.self) { value = Double(i); return }
        if let s = try? c.decode(String.self) { value = Double(s); return }
        value = nil
    }

    init(_ v: Double?) { value = v }
}

// MARK: - 登录

struct LoginData: Decodable {
    let userId: Int?
    let loginCode: String?
    let telephone: String?
    let userAccount: UserAccount?
}

struct UserAccount: Decodable {
    let accountId: Int?
    let name: String?
    let projectId: Int?
}

/// 登录会话五件套。loginCode 等价于账号密码，只进 Keychain，不进日志。
struct QuzhiSession: Equatable {
    var loginCode: String
    var userId: String
    var accountId: String
    var projectId: String
    var telephone: String
    var displayName: String

    var isValid: Bool {
        !loginCode.isEmpty && !userId.isEmpty && !accountId.isEmpty && !projectId.isEmpty
    }

    /// 本地记录归属键（非凭证）：区分账号的订单/设备记录。
    var ownerKey: String { "\(projectId):\(accountId)" }

    /// 鉴权字段：五件套 + telPhone 老拼写（钱包/账单接口只认这个）+ 客户端标识。
    var authFields: [String: String] {
        [
            "loginCode": loginCode,
            "userId": userId,
            "accountId": accountId,
            "projectId": projectId,
            "telephone": telephone,
            "telPhone": telephone,
            "phoneSystem": "android",
            "version": "6.5.28",
        ]
    }
}

// MARK: - 设备

/// `/device/info/mac` 台账。字段一律可选：不同项目返回集合不同。
struct QuzhiDevice: Codable, Identifiable, Equatable {
    var deviceId: Int?
    var deviceName: String?
    var deviceDesc: String?
    var macAddress: String?
    var realMac: String?
    var snCode: String?
    var bigTypeId: Int?
    var bigTypeName: String?
    var smallTypeId: Int?
    var smallTypeName: String?
    var projectId: Int?
    /// 服务端明确标记的「只能蓝牙控制」。
    var isBle: Bool?
    var roomName: String?
    var buildingName: String?
    var floorName: String?
    /// 预扣金额（元），数字/字符串都可能。
    var withholdMoney: AnyNumber?
    /// 通信类型：4 = 4G 联网型。
    var communicationTypeId: Int?
    var onlineStatusId: Int?

    var id: String { sn }
    /// 归一化 snCode（12 位大写 hex，取不到时退回原值）。
    var sn: String {
        DeviceAddress.normalize(snCode ?? macAddress ?? "") ?? (snCode ?? macAddress ?? "")
    }
    var displayName: String {
        let name = (deviceName ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "热水设备" : name
    }
    var withholdYuan: Double? { withholdMoney?.value }
    var primaryChannel: WaterChannel {
        ChannelPolicy.primary(isBle: isBle, communicationTypeId: communicationTypeId)
    }
    /// 蓝牙连接核对用 MAC（realMac 优先）。
    var connectMac: String {
        let raw = (realMac?.isEmpty == false) ? realMac! : (macAddress ?? snCode ?? "")
        return DeviceAddress.normalize(raw) ?? raw.replacingOccurrences(of: ":", with: "").uppercased()
    }
    var isOnline: Bool? {
        guard let onlineStatusId else { return nil }
        return onlineStatusId == 1
    }
}

/// 本地保存的常用设备（非敏感，可进 UserDefaults）。
struct SavedDevice: Codable, Identifiable, Equatable {
    var snCode: String
    var deviceName: String
    var deviceId: Int?
    var bigTypeId: Int?
    var smallTypeId: Int?
    var isBle: Bool?
    var communicationTypeId: Int?
    var withholdYuan: Double?
    var connectMac: String
    var lastUsedAt: Date

    var id: String { snCode }
    var primaryChannel: WaterChannel {
        ChannelPolicy.primary(isBle: isBle, communicationTypeId: communicationTypeId)
    }

    init(snCode: String, deviceName: String, deviceId: Int?, bigTypeId: Int?,
         smallTypeId: Int?, isBle: Bool?, communicationTypeId: Int?,
         withholdYuan: Double?, connectMac: String, lastUsedAt: Date) {
        self.snCode = snCode
        self.deviceName = deviceName
        self.deviceId = deviceId
        self.bigTypeId = bigTypeId
        self.smallTypeId = smallTypeId
        self.isBle = isBle
        self.communicationTypeId = communicationTypeId
        self.withholdYuan = withholdYuan
        self.connectMac = connectMac
        self.lastUsedAt = lastUsedAt
    }

    init(device: QuzhiDevice) {
        snCode = device.sn
        deviceName = device.displayName
        deviceId = device.deviceId
        bigTypeId = device.bigTypeId
        smallTypeId = device.smallTypeId
        isBle = device.isBle
        communicationTypeId = device.communicationTypeId
        withholdYuan = device.withholdYuan
        connectMac = device.connectMac
        lastUsedAt = Date()
    }
}

// MARK: - 订单

struct UsingOrderData: Decodable {
    let orderNo: String?
    let isOwner: Bool?
    let snCode: String?
    let expireTimes: Int?
    let preDeductMoney: AnyNumber?
}

extension QuzhiResponse where T == UsingOrderData {
    /// 设备是否占用：307 或 success 且有 orderNo。nil = 问不出来。
    var deviceInUse: Bool? {
        if errorCode == QuzhiShell.alreadyOrderCode { return true }
        if isSuccess { return data?.orderNo?.isEmpty == false }
        return nil
    }

    /// 自己名下的进行中订单号（核对 snCode 一致）。
    func ownedOrderNo(snCode: String) -> String? {
        guard deviceInUse == true, let data, data.isOwner == true,
              let order = data.orderNo?.trimmingCharacters(in: .whitespacesAndNewlines),
              !order.isEmpty
        else { return nil }
        if let identifier = data.snCode, !identifier.isEmpty,
           identifier.caseInsensitiveCompare(snCode) != .orderedSame { return nil }
        return order
    }
}

struct DownRateData: Decodable {
    let autoDisConTime: Int?
    let orderNo: String?
    let consumeDate: String?
    let state: Int?
    let result: Int?
    let preDeductMoney: AnyNumber?
    var preDeductYuan: Double? { preDeductMoney?.value }
}

struct DownRateResultData: Decodable {
    let orderNo: String?
    let autoDisConTime: Int?
    let state: Int?
    let result: Int?
    let snCode: String?
    let preDeductMoney: AnyNumber?
    /// 开阀成功判据：state == 0 || result == 0 || orderNo 非空。
    var looksOpened: Bool { state == 0 || result == 0 || (orderNo?.isEmpty == false) }
}

/// 蓝牙下费率返回。数值字段服务端全给字符串。
struct BluetoothRateOrderData: Decodable {
    let downData: String?
    let consumeDate: String?
    let orderNo: String?
    let liquidOrderNo: String?
    let preDeductMoney: String?
    let preDeductMoneySend: String?
    let realMoney: String?
    let rate: Int?
    let autoDisConTime: Int?

    var resolvedOrderNo: String {
        if let o = orderNo, !o.isEmpty { return o }
        if let l = liquidOrderNo, !l.isEmpty { return l }
        return ""
    }
    var preDeductYuan: Double? {
        preDeductMoney.flatMap(Double.init) ?? preDeductMoneySend.flatMap(Double.init)
    }
}

/// 蓝牙上传结算返回。upMoney 单位是**厘**。
struct BluetoothUploadData: Decodable {
    let upMoney: AnyNumber?
    let consumeMoney: AnyNumber?
    let orderNo: String?
    let clData: String?
    let consumeDate: String?
    var upMoneyYuan: Double? {
        MoneyFormat.milliToYuan(upMoney?.value ?? consumeMoney?.value)
    }
}

// MARK: - 钱包 / 账单

struct WalletData: Decodable {
    let projectId: Int?
    let accountId: Int?
    /// 厘。
    let accountRealMoney: AnyNumber?
    let accountGivenMoney: AnyNumber?
    /// 元（字符串或数字）。
    let money: AnyNumber?

    var yuan: Double? {
        MoneyFormat.walletYuan(accountRealMoney: accountRealMoney?.value, money: money?.value)
    }
}

/// 对外账单模型（金额单位：元）。
struct QuzhiBill: Identifiable, Equatable {
    var id: String
    var title: String
    var amountYuan: Double
    var dateText: String
    var orderNo: String?
    var deviceSnCode: String?
}

struct BillItem: Decodable {
    let consumeBillDTO: BillDTO?

    private enum CodingKeys: String, CodingKey {
        case consumeBillDTO, rechargeBillDTO, refundBillDTO, monthCardBillDTO, laundryBillDTO
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        for kind in [CodingKeys.rechargeBillDTO, .refundBillDTO, .monthCardBillDTO, .laundryBillDTO] {
            if values.contains(kind), try values.decodeNil(forKey: kind) == false {
                consumeBillDTO = nil
                return
            }
        }
        consumeBillDTO = try values.decodeIfPresent(BillDTO.self, forKey: .consumeBillDTO)
    }
}

/// 账单列表一项的消费体。consumeMoney 单位是**元**（与结算接口的厘不同）。
struct BillDTO: Decodable {
    var orderId: String?
    var consumeDate: String?
    var consumeMoney: String?
    var description: String?
    var orderNo: String?
    var deviceSnCode: String?
    var dealDate: String?
    var createTime: String?
    var deviceDescription: String?
    var thirdTradeMoney: String?

    var yuan: Double? { consumeMoney.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
    var dateText: String {
        [consumeDate, dealDate, createTime]
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
            .replacingOccurrences(of: "T", with: " ") ?? ""
    }
    /// `项目名:设备名` 冒号之后段。
    var rawNamePart: String {
        let raw = description ?? deviceDescription ?? ""
        guard let r = raw.range(of: ":") else { return raw }
        return String(raw[r.upperBound...])
    }

    func toBill() -> QuzhiBill? {
        guard let yuan else { return nil }
        let title = rawNamePart.trimmingCharacters(in: .whitespaces)
        return QuzhiBill(
            id: orderNo ?? orderId ?? "\(dateText)-\(title)",
            title: title.isEmpty ? "热水消费" : title,
            amountYuan: yuan,
            dateText: dateText,
            orderNo: orderNo,
            deviceSnCode: deviceSnCode)
    }
}

// MARK: - 洗澡码

struct UseCodeData: Decodable {
    let useCode: String?
    var useCodeStatus: Int?
    let useCodeRandom: String?
    let useCodeStartTime: String?
    /// 今天还能不能重新领取：1 能，0 不能。
    let resetAvailability: Int?
    let resetAvailabilityWarMark: String?
}

struct GeneratedUseCode: Decodable {
    /// 8 位数字字符串，保留前导零。
    let useCode: String?
    let remainTimes: Int?
}

/// 对外洗澡码状态。候选码只存内存，不落盘、不进日志。
struct UseCodeState: Equatable {
    var currentCode: String?
    var isEnabled: Bool
    var canResetToday: Bool
    var candidateCode: String?
    var candidateExpiresAt: Date?
    var remainingGenerations: Int?

    static let empty = UseCodeState(currentCode: nil, isEnabled: false,
                                    canResetToday: true, candidateCode: nil,
                                    candidateExpiresAt: nil, remainingGenerations: nil)
}

// MARK: - 进行中订单 / 待结算

/// 进行中用水订单（本地恢复态）。被挤号时保留，重登后恢复关水入口。
struct ActiveWaterOrder: Codable, Equatable {
    var snCode: String
    var orderNo: String
    var deviceName: String
    var channel: WaterChannel
    var startedAt: Date
    var preDeductYuan: Double
    var autoDisConSec: Int
    var consumeDate: String
    var ownerKey: String

    var elapsedSeconds: Int { max(0, Int(Date().timeIntervalSince(startedAt))) }
    /// 云端自动关停截止（autoDisConSec 为 0 时无）。
    var autoCloseDeadline: Date? {
        guard channel == .cloud, autoDisConSec > 0 else { return nil }
        return startedAt.addingTimeInterval(TimeInterval(autoDisConSec))
    }
}

/// 关阀后金额未落定的待对账记录。
struct PendingSettlement: Codable, Equatable {
    var snCode: String
    var orderNo: String
    var startedAt: Date
    var deviceName: String
    var createdAt: Date
    var elapsedSec: Int
    var ownerKey: String

    func isSameOrder(as other: PendingSettlement) -> Bool {
        guard snCode == other.snCode, ownerKey == other.ownerKey else { return false }
        if !orderNo.isEmpty, !other.orderNo.isEmpty { return orderNo == other.orderNo }
        return abs(startedAt.timeIntervalSince(other.startedAt)) < 1
    }
}
