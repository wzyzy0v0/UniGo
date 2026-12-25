import CoreFoundation
import Foundation
import CryptoKit

// 趣智校园纯逻辑层：帧协议、金额、签名、结算三态、通道判定。
// 移植自 LinYu iOS（MIT，https://github.com/yehu-imei/linyu-ios）的
// BleFrame / MoneyFormat / Signer / DeviceStateParser / DeviceAddress /
// BleReplyBuffer / BleCallbackGuard / SettlementEngine.probeMoney，
// 接口与算法口径以《趣智校园逆向分析文档》为准。
// 本文件不依赖 Keychain、UIKit、网络，可离线回归（见 UniGo/Tests）。

// MARK: - 金额

/// 金额单位分清：钱包 `accountRealMoney` 与结算 `consumeMoney` 是**厘**，
/// 账单列表 `consumeMoney` 是**元**。混用静默错 1000 倍。
enum MoneyFormat {
    /// 至少两位、最多三位：2 → "2.00"，0.025 → "0.025"（不四舍五入到分）。
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let s = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        return s.hasSuffix("0") ? String(s.dropLast()) : s
    }

    static func withSymbol(_ value: Double) -> String { "¥\(format(value))" }

    /// nil 显示 ¥ —：「不知道」和「没花钱」是两件事。
    static func withSymbol(_ value: Double?) -> String {
        guard let value else { return "¥ —" }
        return withSymbol(value)
    }

    /// 厘 → 元
    static func milliToYuan(_ milli: Double?) -> Double? { milli.map { $0 / 1000.0 } }
    static func milliToYuan(_ milli: Int?) -> Double? { milli.map { Double($0) / 1000.0 } }

    /// 钱包响应取余额（元）：优先 `accountRealMoney`（厘），
    /// 退而 `money`（元，字符串或数字）。都没有返回 nil。
    static func walletYuan(accountRealMoney: Double?, money: Double?) -> Double? {
        if let accountRealMoney, accountRealMoney.isFinite {
            return accountRealMoney / 1000.0
        }
        if let money, money.isFinite { return money }
        return nil
    }
}

// MARK: - MD5 与签名

enum QuzhiCrypto {
    /// MD5 → 32 位小写 hex
    static func md5Hex(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 登录密码字段：MD5 大写取末 10 位。
    static func encryptPassword(_ raw: String) -> String {
        let md5 = md5Hex(raw)
        let tail = md5.count >= 10 ? String(md5.suffix(10)) : md5
        return tail.uppercased()
    }

    /// 短信验证码 secret：MD5(手机号前3位 + 后4位 + "klcx")，小写。
    static func smsSecret(_ phone: String) -> String {
        let chars = Array(phone)
        return md5Hex(String(chars.prefix(3)) + String(chars.suffix(4)) + "klcx")
    }
}

/// 蓝牙请求签名（嵌套 MD5，`&key=` 出现两次，不要「简化」）：
/// 内层 = MD5(raw + "&key=" + loginCode)
/// 签名 = MD5(内层 + "&key=sign-kailu-855c74a88b8b494187c99b08b8c9a744")
enum BleSign {
    private static let outerKey = "&key=sign-kailu-855c74a88b8b494187c99b08b8c9a744"

    static func signParams(sessionKey: String, raw: String) -> String? {
        guard !sessionKey.isEmpty else { return nil }
        let inner = QuzhiCrypto.md5Hex(raw + "&key=" + sessionKey)
        return QuzhiCrypto.md5Hex(inner + outerKey)
    }

    /// key 升序拼 `key1value1key2value2…`；value 为 nil 时整字段跳过。
    static func raw(_ params: [String: String?]) -> String {
        params.keys.sorted().map { k in
            guard let v = params[k], let vv = v else { return "" }
            return k + vv
        }.joined()
    }

    /// `macType`：两个字节小写 hex 拼接。
    static func macType(type: Int, a1: Int) -> String {
        String(format: "%02x%02x", type & 0xFF, a1 & 0xFF)
    }

    /// 下费率签名：telephone、deviceId、xfModel、randomNumber。
    static func signRateOrder(loginCode: String, telephone: String, deviceId: String,
                              xfModel: String, randomNumber: String) -> String? {
        signParams(sessionKey: loginCode, raw: raw([
            "telephone": telephone,
            "deviceId": deviceId,
            "xfModel": xfModel,
            "randomNumber": randomNumber.lowercased(),
        ]))
    }

    /// 上传结算签名：loginCode、telephone、xfData（必须小写，上传字段同为小写）。
    static func signUpload(loginCode: String, telephone: String, xfData: String) -> String? {
        signParams(sessionKey: loginCode, raw: raw([
            "loginCode": loginCode,
            "telephone": telephone,
            "xfData": xfData.lowercased(),
        ]))
    }

    /// 失败订单上报签名：consumeDate、loginCode、telephone。
    static func signFail(loginCode: String, telephone: String, consumeDate: String) -> String? {
        signParams(sessionKey: loginCode, raw: raw([
            "consumeDate": consumeDate,
            "loginCode": loginCode,
            "telephone": telephone,
        ]))
    }
}

/// 蓝牙三接口的请求字段（签名与发送字段大小写约定一致，移植自 LinYu BleRequestFields）。
enum BleRequestFields {
    static func rate(deviceId: String, mac: String, macType: String,
                     bigTypeId: Int, smallTypeId: Int,
                     state: DeviceState, xfModel: String, signature: String) -> [String: String] {
        ["deviceId": deviceId, "macAddress": mac, "macType": macType,
         "bigTypeId": String(bigTypeId), "smallTypeId": String(smallTypeId),
         "protocolType": state.protocolType, "randomNumber": state.randomNumber.lowercased(),
         "xfModel": xfModel, "signature": signature]
    }

    static func upload(protocolType: String, randomNumber: String,
                       xfData: String, signature: String) -> [String: String] {
        ["protocolType": protocolType, "randomNumber": randomNumber.lowercased(),
         "xfData": xfData.lowercased(), "signature": signature]
    }
}

// MARK: - BLE 帧协议

/// 水控设备帧协议（纯函数）。
/// 二进制帧：0x60 0x00 len+3 0x80 cmd 0x00 data… crc 0x16，
/// crc = (sum(data) + 0x80 + cmd) % 256。
/// 线上帧：'#' + 大写 HEX 文本 + '\n'。发原始二进制设备会静默不理。
enum BleFrame {
    static let head: UInt8 = 0x60
    static let tail: UInt8 = 0x16
    static let wireStart: UInt8 = 0x23 // '#'
    static let wireEnd: UInt8 = 0x0A   // '\n'
    private static let flag: UInt8 = 0x80

    static func build(cmd: UInt8, data: [UInt8] = []) -> [UInt8] {
        let len = data.count + 3
        var frame = [UInt8](repeating: 0, count: data.count + 8)
        frame[0] = head
        frame[1] = 0
        frame[2] = UInt8(truncatingIfNeeded: len)
        frame[3] = flag
        frame[4] = cmd
        frame[5] = 0
        for (i, b) in data.enumerated() { frame[6 + i] = b }
        let sum = data.reduce(0) { $0 + Int($1) }
        frame[6 + data.count] = UInt8(truncatingIfNeeded: (sum + Int(flag) + Int(cmd)) % 256)
        frame[7 + data.count] = tail
        return frame
    }

    static func toWire(_ frame: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [wireStart]
        out.append(contentsOf: Array(toHex(frame).utf8))
        out.append(wireEnd)
        return out
    }

    static func cmdToWire(cmd: UInt8, data: [UInt8] = []) -> [UInt8] {
        toWire(build(cmd: cmd, data: data))
    }

    /// 解析完整线上帧（须以 0x0A 结尾），格式或 CRC 不合法返回 nil。
    static func parseWire(_ wire: [UInt8]) -> [UInt8]? {
        guard let last = wire.last, last == wireEnd else { return nil }
        let start = (wire.first == wireStart) ? 1 : 0
        let hexLen = wire.count - start - 1
        guard hexLen > 0, hexLen % 2 == 0 else { return nil }
        let hexBytes = Array(wire[start..<(start + hexLen)])
        guard let hexStr = String(bytes: hexBytes, encoding: .ascii),
              let frame = fromHex(hexStr)
        else { return nil }
        return verify(frame) ? frame : nil
    }

    static func verify(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 8, frame[0] == head else { return false }
        let len = Int(frame[2])
        guard frame.count == len + 5 else { return false }
        guard frame[frame.count - 1] == tail else { return false }
        let dataLen = len - 3
        guard dataLen >= 0 else { return false }
        var sum = 0
        for i in 0..<dataLen { sum += Int(frame[6 + i]) }
        let expected = (sum + Int(frame[3]) + Int(frame[4])) % 256
        return Int(frame[frame.count - 2]) == expected
    }

    static func payloadOf(_ frame: [UInt8]) -> [UInt8]? {
        guard verify(frame) else { return nil }
        let dataLen = Int(frame[2]) - 3
        guard dataLen >= 0 else { return nil }
        return Array(frame[6..<(6 + dataLen)])
    }

    static func cmdOf(_ frame: [UInt8]) -> UInt8 { frame[4] }

    private static let hexChars = Array("0123456789ABCDEF")

    static func toHex(_ bytes: [UInt8]) -> String {
        var s = ""
        s.reserveCapacity(bytes.count * 2)
        for b in bytes {
            s.append(hexChars[Int(b >> 4)])
            s.append(hexChars[Int(b & 0x0F)])
        }
        return s
    }

    static func fromHex(_ hex: String) -> [UInt8]? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = hexVal(chars[i]), let lo = hexVal(chars[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }

    private static func hexVal(_ c: Character) -> UInt8? {
        guard let a = c.asciiValue else { return nil }
        switch a {
        case 0x30...0x39: return a - 0x30
        case 0x61...0x66: return a - 0x61 + 10
        case 0x41...0x46: return a - 0x41 + 10
        default: return nil
        }
    }

    /// 4 字节大端整数（协议里金额、accountId 的字节序）。
    static func intAt(_ data: [UInt8], _ offset: Int) -> Int {
        var v = 0
        for i in 0..<4 { v = (v << 8) | Int(data[offset + i]) }
        return v
    }
}

// MARK: - 设备状态帧解析

/// `0x23` 状态帧解析结果。
struct DeviceState: Equatable {
    let protocolType: String
    let randomNumber: String
    let state: Int
    let devType: Int
    let a1: Int
    /// 设备自报 MAC（p[13..18]），核对是不是目标设备。
    let mac: String
    let payloadLength: Int

    var isIdle: Bool { state == 0 }
    var isRunning: Bool { state == 1 }
    /// 已关阀但有遗留未结算记录。
    var hasPendingSettle: Bool { state == 3 || state == 6 }
}

enum DeviceStateParser {
    /// 只有 28 字节（短）和 ≥31 字节（长）两种布局，首字节须为 0x80。
    static func parse(_ p: [UInt8]) -> DeviceState? {
        guard !p.isEmpty, p[0] == 0x80 else { return nil }
        func hex(_ range: Range<Int>) -> String {
            range.map { String(format: "%02X", p[$0]) }.joined()
        }
        if p.count == 28 {
            return DeviceState(protocolType: "", randomNumber: hex(21..<23),
                               state: Int(p[19]), devType: Int(p[23]), a1: Int(p[24]),
                               mac: hex(13..<19), payloadLength: p.count)
        }
        if p.count >= 31 {
            return DeviceState(protocolType: String(format: "%02X", p[19]),
                               randomNumber: hex(24..<28),
                               state: Int(p[28]), devType: Int(p[29]), a1: Int(p[30]),
                               mac: hex(13..<19), payloadLength: p.count)
        }
        return nil
    }
}

// MARK: - 设备地址

enum DeviceAddress {
    /// 归一化为 12 位大写 hex（snCode 形态），非法返回 nil。
    static func normalize(_ value: String) -> String? {
        let hex = value.filter { $0.isLetter || $0.isNumber }.uppercased()
        guard hex.count == 12, hex.allSatisfy({ "0123456789ABCDEF".contains($0) }) else { return nil }
        return hex
    }

    /// 广播 manufacturerData 解析 snCode：严格 8 字节且前两字节 00 00，
    /// 后 6 字节即 MAC。宁可解析不出，不能给错 SN。
    static func advertisedSN(_ data: Data?) -> String? {
        guard let data, data.count == 8 else { return nil }
        let bytes = Array(data)
        guard bytes[0] == 0, bytes[1] == 0 else { return nil }
        return bytes.dropFirst(2).map { String(format: "%02X", $0) }.joined()
    }

    /// 二维码内容解析：`KLCXKJ-Water,G,159084186513` → (机型字母, snCode)。
    /// 机型 G = 4G 型，M = 蓝牙型。不是该格式返回 nil。
    static func parseQRCode(_ text: String) -> (model: String, snCode: String)? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",").map(String.init)
        guard parts.count >= 3, parts[0].localizedCaseInsensitiveContains("KLCXKJ"),
              let sn = normalize(parts[2])
        else { return nil }
        return (parts[1].uppercased(), sn)
    }
}

// MARK: - BLE 收发辅助（纯状态机）

/// 保留写入期间先到达的本次应答，只容纳一条串行命令的首帧。
struct BleReplyBuffer {
    private var token: UUID?
    private var command: UInt8?
    private var payload: [UInt8]?

    mutating func begin(command: UInt8) -> UUID? {
        guard token == nil else { return nil }
        let id = UUID()
        token = id
        self.command = command
        payload = nil
        return id
    }

    mutating func offer(command: UInt8, payload: [UInt8]) {
        guard token != nil, self.command == command, self.payload == nil else { return }
        self.payload = payload
    }

    mutating func take(_ id: UUID) -> [UInt8]? {
        guard token == id else { return nil }
        let result = payload
        payload = nil
        return result
    }

    mutating func finish(_ id: UUID) {
        guard token == id else { return }
        reset()
    }

    mutating func reset() { token = nil; command = nil; payload = nil }
}

/// CoreBluetooth 不提供连接请求编号：同设备须等旧连接终止后才可复用。
struct BleCallbackGuard {
    private(set) var generation = UUID()
    private(set) var device: UUID?
    private var retiring: Set<UUID> = []

    func isRetiring(_ id: UUID) -> Bool { retiring.contains(id) }

    mutating func begin(_ id: UUID) -> UUID? {
        guard !isRetiring(id) else { return nil }
        generation = UUID()
        device = id
        return generation
    }

    func accepts(_ id: UUID, generation token: UUID) -> Bool {
        device == id && generation == token && !isRetiring(id)
    }

    mutating func retire(_ id: UUID, waitForTerminal: Bool) {
        if waitForTerminal { retiring.insert(id) }
        if device == id { device = nil; generation = UUID() }
    }

    /// true 表示旧连接终止事件，不能再当作当前连接的故障。
    mutating func finishRetiring(_ id: UUID) -> Bool {
        retiring.remove(id) != nil
    }
}

// MARK: - 通道判定

enum WaterChannel: String, Codable, Equatable {
    case cloud // 云端 4G：服务端 TCP 下发
    case ble   // 蓝牙：手机直连写帧

    var label: String { self == .cloud ? "云端" : "蓝牙" }
    var other: WaterChannel { self == .cloud ? .ble : .cloud }
}

enum ChannelPolicy {
    /// 按设备台账自动识别首选通道，另一条互为兜底。
    /// - `isBle == true` 是服务端明确标记的「只能蓝牙控制」，最优先。
    /// - `communicationTypeId == 4` 为 4G 联网型（逆向文档实测），走云端。
    /// - 其余/缺失：先云端试，306 设备不在线再兜底蓝牙
    ///   （LinYu 结论：不能用 smallTypeId 猜蓝牙，会误拦正常云端表）。
    static func primary(isBle: Bool?, communicationTypeId: Int?) -> WaterChannel {
        if isBle == true { return .ble }
        if communicationTypeId == 4 { return .cloud }
        return .cloud
    }

    /// 二维码机型字母：M = 蓝牙型，G = 4G 型。
    static func primary(qrModel: String) -> WaterChannel? {
        switch qrModel.uppercased() {
        case "M": return .ble
        case "G": return .cloud
        default: return nil
        }
    }
}

// MARK: - 响应外壳与错误码

enum QuzhiShell {
    /// 成功判据：`success == true && errorCode == 0`，两个都要看
    /// （生产里出现过 success:true 但 errorCode:8）。
    static func isSuccess(success: Bool, errorCode: Int?) -> Bool {
        success && (errorCode ?? 0) == 0
    }

    static let sessionExpiredCode = 8   // 登录失效（被挤号）
    static let useCodeQuotaCode = 79    // 洗澡码今日额度用完
    static let deviceOfflineCode = 306  // 设备不在线（云端下发不到，可兜底蓝牙）
    static let alreadyOrderCode = 307   // 已有订单 / 已在关闭中
    static let bleUploadAcceptedCodes: Set<Int> = [206, 209] // 蓝牙上传已受理
    static let bleReconcileFailedCode = 170 // 对账失败（签名/大小写不一致）
}

// MARK: - 结算三态

/// 「这一单花了多少钱」的三态：字段不存在 ≠ 字段就是 0。
enum MoneyProbe: Equatable {
    case found(Double) // 元，大于 0
    case knownZero     // 接口明确说 consumeMoney 就是 0
    case unknown       // 没拿到（网络失败 / 还没结算 / 结构不认识）
}

enum SettlementProbe {
    private static let amountKeyHint = "(consume|money|amount|fee|cost|pay|charge|price)"
    private static let amountKeyExclude =
        "(balance|remain|surplus|account|wallet|pre|give|given|total|sum|count|id|no\\b|time|date|status|state)"

    /// 从 `/order/consumeOrder/result/query` 原始 JSON 挖消费金额并换算成元（厘→元）。
    /// 已知字段名优先（值 0 也采信）；兜底按名字找像金额的字段时只认正数，
    /// 且排除余额类字段——拿钱包余额当消费金额是最危险的错法。
    static func probeMoney(_ raw: String) -> MoneyProbe {
        guard let data = raw.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .unknown }
        if (root["success"] as? Bool) == false { return .unknown }

        var scopes: [[String: Any]] = []
        if let d = root["data"] as? [String: Any] { scopes.append(d) }
        scopes.append(root)

        for scope in scopes {
            for key in ["consumeMoney", "consumeMoneyStr", "money", "consumeAmount"] {
                guard let el = scope[key], !(el is NSNull) else { continue }
                guard let rawValue = numberValue(el), rawValue.isFinite, rawValue >= 0 else { continue }
                let v = rawValue / 1000.0
                return v > 0 ? .found(v) : .knownZero
            }
        }
        for scope in scopes {
            for (key, el) in scope {
                let k = key.lowercased()
                guard k.range(of: amountKeyHint, options: .regularExpression) != nil,
                      k.range(of: amountKeyExclude, options: .regularExpression) == nil,
                      let rawValue = numberValue(el), rawValue.isFinite
                else { continue }
                let v = rawValue / 1000.0
                if v > 0 { return .found(v) }
            }
        }
        return .unknown
    }

    /// 未结算且预扣全额未退的响应形态（consume=0、preDeduct>0、preAfter==preDeduct）。
    static func isUnsettledPreDeductResponse(_ raw: String) -> Bool {
        guard let data = raw.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["success"] as? Bool) == true,
              let body = root["data"] as? [String: Any]
        else { return false }
        func num(_ key: String) -> Double? { body[key].flatMap(numberValue) }
        guard let consume = num("consumeMoney"),
              let preDeduct = num("preDeductMoney"),
              let preAfter = num("preDeductMoneyAfter")
        else { return false }
        return consume == 0 && preDeduct > 0 && preAfter == preDeduct
    }

    static func numberValue(_ el: Any) -> Double? {
        if let n = el as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
        if let s = el as? String { return Double(s) }
        return nil
    }
}

/// 账单回退探询的结论合成：直答说 0 且账单从没出现过 = 真零消费；
/// 账单出现过但金额未填 = 还没结算完，不能判无消费。
struct BillProbe: Equatable {
    var amount: Double?
    var sawBill = false
    var lookupFailed = false

    mutating func observe(matchedAmount: Double?, sawBill: Bool, succeeded: Bool) {
        if !succeeded {
            lookupFailed = true
        } else if sawBill {
            self.sawBill = true
            if let matchedAmount, matchedAmount > 0 { amount = matchedAmount }
        }
    }

    func resolvedAmount(directZero: Bool) -> Double? {
        amount ?? (directZero && !sawBill && !lookupFailed ? 0 : nil)
    }
}

// MARK: - 洗澡码

enum UseCodePolicy {
    /// 候选码有效期（秒）。
    static let candidateLifetime: TimeInterval = 180
    /// 每日生成额度。
    static let dailyQuota = 20

    /// 洗澡码是 8 位数字字符串，必须保留前导零，绝不能转 Int 再转回。
    static func isValidCode(_ code: String) -> Bool {
        code.count == 8 && code.allSatisfy { $0.isNumber && $0.isASCII }
    }

    static func candidateRemaining(expiresAt: Date, now: Date = Date()) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(now))))
    }
}

// MARK: - form 编码

enum FormEncoding {
    /// application/x-www-form-urlencoded：空格 → +，其余百分号编码。
    /// 键排序输出，保证可测与稳定。
    static func encode(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        allowed.insert(charactersIn: "*")
        let body = fields.keys.sorted().map { k -> String in
            let v = fields[k] ?? ""
            let ek = (k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)
                .replacingOccurrences(of: "%20", with: "+")
            let ev = (v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)
                .replacingOccurrences(of: "%20", with: "+")
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }
}

// MARK: - 预扣展示

enum PreDeductPolicy {
    /// 展示用预扣额度：设备配置优先（明确的 0 是有效值），
    /// 订单接口的占位 0 不能覆盖设备 withholdMoney。
    static func resolve(device: Double?, savedOrder: Double? = nil,
                        response: Double? = nil) -> Double {
        if let device, device.isFinite, device >= 0 { return device }
        for value in [savedOrder, response].compactMap({ $0 }) {
            if value.isFinite, value > 0 { return value }
        }
        return 0
    }
}

// MARK: - 充值（套餐金额单位：元字符串；钱包余额单位：厘，严禁混用）

/// 充值纯逻辑：金额规整、订单签名、支付方式与 orderInfo 校验。
/// 口径：《趣智校园逆向分析文档》8.3 / 8.5 / 9.4。
enum RechargePolicy {
    static let minYuan = 0.01
    static let maxYuan = 10000.0
    /// 支付宝 payWay 标识（文档 7.5 确认）。
    static let alipayPayWay = "2"
    /// 微信 payWay 标识（按 1=微信/2=支付宝惯例推定，未实测；
    /// UI 展示支付方式代码供真机校准）。
    static let wechatPayWay = "1"
    /// 趣智校园微信小程序拉起地址（LinYu 实测口径）。
    static let wechatMiniProgramURL =
        "weixin://dl/business/?appid=wx2ded7c2a06ef15ea&path=pages/index/index"
    /// 趣智校园支付宝小程序充值页拉起地址（文档小程序 ID）。
    static let alipayMiniProgramURL =
        "alipays://platformapi/startapp?appId=2018090661238647&page=pages%2Frecharge%2Frecharge"

    /// 规整充值金额（元）：合法范围 0.01~10000、最多两位小数，
    /// 去掉多余小数位与前导零（"10.00"→"10"、"10.50"→"10.5"、"0.10"→"0.1"）。
    /// 签名与下单必须用同一规整结果，否则服务端拒绝。非法返回 nil。
    static func normalizeAmount(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let intPart = String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : ""
        guard !intPart.isEmpty, intPart.allSatisfy({ $0.isNumber && $0.isASCII }),
              fracPart.count <= 2,
              fracPart.allSatisfy({ $0.isNumber && $0.isASCII }),
              parts.count == 1 || !fracPart.isEmpty
        else { return nil }
        guard let value = Double(text), value.isFinite,
              value >= minYuan, value <= maxYuan else { return nil }
        let intTrimmed = String(intPart.drop(while: { $0 == "0" }))
        let intOut = intTrimmed.isEmpty ? "0" : intTrimmed
        var fracOut = fracPart
        while fracOut.hasSuffix("0") { fracOut.removeLast() }
        return fracOut.isEmpty ? intOut : "\(intOut).\(fracOut)"
    }

    /// Double 金额（元）规整：先定到分再走字符串规整，避免浮点尾巴进签名。
    static func normalizeAmount(yuan value: Double) -> String? {
        guard value.isFinite else { return nil }
        return normalizeAmount(String(format: "%.2f",
                                      locale: Locale(identifier: "en_US_POSIX"), value))
    }

    /// payWay 拆段：分隔符形态（"1,2"）按段拆，
    /// 无分隔符多位数字形态（"12"）按位拆（文档口径「含 2」）。
    static func payWayTokens(_ payWay: String?) -> [String] {
        guard let payWay, !payWay.isEmpty else { return [] }
        let parts = payWay.split(whereSeparator: { ",;|/ ".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if parts.count > 1 { return parts }
        let single = parts.first ?? ""
        if single.count > 1, single.allSatisfy({ $0.isNumber }) {
            return single.map { String($0) }
        }
        return single.isEmpty ? [] : [single]
    }

    /// payWay 是否含支付宝 "2"。
    static func payWayAllowsAlipay(_ payWay: String?) -> Bool {
        payWayTokens(payWay).contains(alipayPayWay)
    }

    /// payWay 是否含微信 "1"（推定口径，见 wechatPayWay）。
    static func payWayAllowsWechat(_ payWay: String?) -> Bool {
        payWayTokens(payWay).contains(wechatPayWay)
    }

    /// App Pay 单校验：orderInfo 须含 `sign=` 且非 http 开头，
    /// 否则是网页支付链接，不能拿去拉起支付宝。
    static func isAlipayOrderInfo(_ orderInfo: String?) -> Bool {
        guard let orderInfo else { return false }
        let text = orderInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.contains("sign=") else { return false }
        return !text.lowercased().hasPrefix("http")
    }

    /// 拉起支付宝的 URL（无官方 SDK 时的 scheme 拼接，orderInfo 整体百分号编码，
    /// 只编码一次）。未真机验证：打不开时 UI 须给复制订单串兜底。
    static func alipayURLString(orderInfo: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = orderInfo.addingPercentEncoding(withAllowedCharacters: allowed)
            ?? orderInfo
        return "alipays://platformapi/startapp?appId=20000067&orderSuffix=\(encoded)"
    }
}

/// 充值订单签名（文档 8.3 原文）：四字段按 key 字典序拼 `key+value`，
/// 末尾补 `sign-kailu=`，MD5 小写。rechargeMoney 须先经规整。
/// 注意与蓝牙嵌套签名（BleSign）是两套，不要混用。
enum RechargeSign {
    static func signature(loginCode: String, payWay: String,
                          rechargeMoney: String, telPhone: String) -> String {
        let signed = ["loginCode": loginCode, "payWay": payWay,
                      "rechargeMoney": rechargeMoney, "telPhone": telPhone]
        let raw = signed.keys.sorted().map { $0 + (signed[$0] ?? "") }.joined()
            + "sign-kailu="
        return QuzhiCrypto.md5Hex(raw)
    }
}

// MARK: - 月账单汇总（账单金额单位：元）

struct BillSummary: Equatable {
    var totalYuan: Double
    var count: Int
    var averageYuan: Double { count > 0 ? totalYuan / Double(count) : 0 }
    var maxYuan: Double

    static let empty = BillSummary(totalYuan: 0, count: 0, maxYuan: 0)
}

enum BillStats {
    /// 汇总一月消费（元）。只统计有限正数，异常值不进汇总。
    static func summarize(amountsYuan: [Double]) -> BillSummary {
        let valid = amountsYuan.filter { $0.isFinite && $0 > 0 }
        guard !valid.isEmpty else { return .empty }
        return BillSummary(totalYuan: valid.reduce(0, +),
                           count: valid.count,
                           maxYuan: valid.max() ?? 0)
    }

    /// "yyyy-MM" 月份平移（跨年自动进位），非法输入返回 nil。
    static func shiftedMonth(_ month: String, by offset: Int) -> String? {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let mon = Int(parts[1]),
              (1...12).contains(mon) else { return nil }
        let total = year * 12 + (mon - 1) + offset
        guard total >= 0 else { return nil }
        return String(format: "%04d-%02d", total / 12, total % 12 + 1)
    }
}

// MARK: - 低余额提醒判定

enum LowBalanceDecision: Equatable {
    case notify   // 低于阈值且今天还没提醒过
    case reset    // 余额已回升到阈值以上，清除提醒记录（再跌破可再提醒）
    case none     // 今天已提醒过，防刷屏
}

enum LowBalancePolicy {
    static let defaultThresholdYuan = 5.0

    /// 纯判定：balance/threshold 单位均为元（钱包厘已在模型层换算）。
    /// lastNotifiedDay 为 "yyyy-MM-dd"，nil = 未提醒/已重置。
    static func decide(balanceYuan: Double, thresholdYuan: Double,
                       lastNotifiedDay: String?, today: String) -> LowBalanceDecision {
        guard balanceYuan.isFinite, thresholdYuan > 0 else { return .none }
        if balanceYuan >= thresholdYuan {
            return lastNotifiedDay == nil ? .none : .reset
        }
        return lastNotifiedDay == today ? .none : .notify
    }
}
