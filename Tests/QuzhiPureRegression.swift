import Foundation

// 热水纯逻辑回归测试（离线，无网络、无真机、无真实账号）。
// 参考 LinYu iOS Tests 写法：swiftc -parse-as-library 一起编译运行。
//
// 运行（在 UniGo 目录下）：
//   swiftc -parse-as-library -o /tmp/quzhi-tests \
//     UniGo/Services/Quzhi/QuzhiPure.swift \
//     UniGo/Services/Quzhi/KlcxkjCrypto.swift \
//     UniGo/Core/LogRedactor.swift \
//     Tests/QuzhiPureRegression.swift && /tmp/quzhi-tests
// 退出码 0 = 全部通过。

@main
enum QuzhiPureRegression {
    static var failures = 0
    static var total = 0

    static func check(_ condition: Bool, _ name: String) {
        total += 1
        if !condition {
            failures += 1
            print("FAIL: \(name)")
        }
    }

    static func main() {
        bleFrame()
        money()
        crypto()
        settlement()
        redactor()
        policy()
        recharge()
        billStats()
        lowBalance()
        print("QuzhiPureRegression: \(total - failures)/\(total) passed")
        if failures > 0 { exit(1) }
    }

    // MARK: BLE 帧协议

    static func bleFrame() {
        // 组帧：0x23 查询 data=[0]
        let frame = BleFrame.build(cmd: 0x23, data: [0])
        check(frame.count == 9, "帧总长 = data+8")
        check(frame[0] == 0x60 && frame[2] == 4 && frame[3] == 0x80 && frame[4] == 0x23,
              "帧头/len/flag/cmd")
        check(frame[7] == UInt8((0 + 0x80 + 0x23) % 256), "CRC = sum+0x80+cmd")
        check(frame[8] == 0x16, "帧尾 0x16")
        check(BleFrame.verify(frame), "自组帧校验通过")
        check(BleFrame.payloadOf(frame) == [0], "载荷提取")
        check(BleFrame.cmdOf(frame) == 0x23, "命令字提取")

        // 线上帧：# + 大写 HEX + \n，往返一致
        let wire = BleFrame.cmdToWire(cmd: 0x22, data: [0])
        check(wire.first == 0x23 && wire.last == 0x0A, "线上帧首尾")
        check(BleFrame.parseWire(wire) == BleFrame.build(cmd: 0x22, data: [0]),
              "线上帧往返")
        // 篡改 CRC 必须拒绝
        var bad = wire
        bad[bad.count - 3] = bad[bad.count - 3] == 0x41 ? 0x42 : 0x41
        check(BleFrame.parseWire(bad) == nil, "CRC 篡改拒绝")
        check(BleFrame.parseWire([0x23, 0x36]) == nil, "无结尾拒绝")
        check(BleFrame.fromHex("zz") == nil, "非法 hex 拒绝")
        check(BleFrame.fromHex("0a0B") == [0x0A, 0x0B], "hex 大小写都认")
        check(BleFrame.toHex([0xAB, 0x0C]) == "AB0C", "hex 大写输出")
        check(BleFrame.intAt([0x00, 0x00, 0x01, 0x00], 0) == 256, "大端整数")

        // 状态帧解析：长布局 31 字节
        var payload = [UInt8](repeating: 0, count: 31)
        payload[0] = 0x80
        for i in 13..<19 { payload[i] = UInt8(i) }
        payload[19] = 0x02
        payload[24] = 0xAB; payload[25] = 0x12; payload[26] = 0x34; payload[27] = 0x56
        payload[28] = 3; payload[29] = 1; payload[30] = 2
        let state = DeviceStateParser.parse(payload)
        check(state?.state == 3 && state?.hasPendingSettle == true, "长帧 state=3 待结算")
        check(state?.protocolType == "02" && state?.randomNumber == "AB123456",
              "长帧 protocol/random")
        check(state?.mac == "0D0E0F101112", "长帧 MAC")
        // 短布局 28 字节
        var short = [UInt8](repeating: 0, count: 28)
        short[0] = 0x80; short[19] = 0; short[21] = 0x12; short[22] = 0x34
        short[23] = 1; short[24] = 2
        let shortState = DeviceStateParser.parse(short)
        check(shortState?.isIdle == true && shortState?.randomNumber == "1234", "短帧解析")
        check(DeviceStateParser.parse([0x81] + [UInt8](repeating: 0, count: 30)) == nil,
              "首字节非 0x80 拒绝")
        check(DeviceStateParser.parse([0x80, 1, 2]) == nil, "长度不足拒绝")

        // 应答缓冲：只收当前命令首帧
        var buffer = BleReplyBuffer()
        let token = buffer.begin(command: 0x23)
        check(token != nil && buffer.begin(command: 0x22) == nil, "串行命令互斥")
        buffer.offer(command: 0x22, payload: [1])
        check(buffer.take(token!) == nil, "异命令帧不收")
        buffer.offer(command: 0x23, payload: [2])
        buffer.offer(command: 0x23, payload: [3])
        check(buffer.take(token!) == [2], "只收首帧")
        buffer.finish(token!)
        check(buffer.begin(command: 0x22) != nil, "finish 后可再用")

        // 回调守卫：旧连接终止前不可复用
        var guardState = BleCallbackGuard()
        let device = UUID()
        let gen = guardState.begin(device)
        check(gen != nil && guardState.accepts(device, generation: gen!), "守卫接受当前代")
        guardState.retire(device, waitForTerminal: true)
        check(guardState.begin(device) == nil, "退役中不可复用")
        check(guardState.finishRetiring(device), "终止事件确认")
        check(guardState.begin(device) != nil, "终止后可复用")

        // 设备地址
        check(DeviceAddress.normalize("15:90:84:18:65:13") == "159084186513", "MAC 归一化")
        check(DeviceAddress.normalize("123") == nil, "短设备号拒绝")
        check(DeviceAddress.advertisedSN(Data([0, 0, 0xC4, 0x7F, 0x0E, 0xDD, 0x2E, 0x9C]))
              == "C47F0EDD2E9C", "广播 snCode 解析")
        check(DeviceAddress.advertisedSN(Data([1, 0, 1, 2, 3, 4, 5, 6])) == nil,
              "非 0000 前缀拒绝")
        check(DeviceAddress.advertisedSN(Data([0, 0, 1, 2, 3])) == nil, "长度非 8 拒绝")
        let qr = DeviceAddress.parseQRCode("KLCXKJ-Water,G,159084186513")
        check(qr?.model == "G" && qr?.snCode == "159084186513", "二维码解析 G 型")
        check(DeviceAddress.parseQRCode("hello") == nil, "非设备二维码拒绝")
    }

    // MARK: 金额（厘/元分清）

    static func money() {
        check(MoneyFormat.format(2) == "2.00", "整数保留两位")
        check(MoneyFormat.format(2.1) == "2.10", "一位小数补零")
        check(MoneyFormat.format(0.025) == "0.025", "厘精度不四舍五入到分")
        check(MoneyFormat.format(2.94) == "2.94", "常规金额")
        check(MoneyFormat.withSymbol(nil as Double?) == "¥ —", "未知金额不显示 0")
        check(MoneyFormat.milliToYuan(2940 as Int) == 2.94, "钱包 2940 厘 = 2.94 元")
        check(MoneyFormat.milliToYuan(nil as Int?) == nil, "厘 nil 透传")
        check(MoneyFormat.walletYuan(accountRealMoney: 2940, money: 99) == 2.94,
              "钱包优先厘字段")
        check(MoneyFormat.walletYuan(accountRealMoney: nil, money: 2.94) == 2.94,
              "钱包退元字段")
        check(MoneyFormat.walletYuan(accountRealMoney: nil, money: nil) == nil,
              "钱包无字段为 nil")
        check(PreDeductPolicy.resolve(device: 0, response: 5) == 0,
              "设备明确 0 不被响应覆盖")
        check(PreDeductPolicy.resolve(device: nil, response: 5) == 5, "预扣退响应值")
    }

    // MARK: 密码 / 签名 / AES

    static func crypto() {
        // MD5("123456") = e10adc3949ba59abbe56e057f20f883e，末 10 位大写
        check(QuzhiCrypto.encryptPassword("123456") == "57F20F883E", "密码 MD5 末10位大写")
        check(QuzhiCrypto.smsSecret("13812345678") == "3ef40f9d9c6d04e2cc239477698aed54",
              "短信 secret = MD5(1385678klcx)")
        check(BleSign.raw(["b": "2", "a": "1", "c": nil]) == "a1b2",
              "签名 raw 升序且 nil 跳字段")
        check(BleSign.macType(type: 1, a1: 2) == "0102", "macType 两字节小写 hex")
        // 已知向量：loginCode=32 个 a，字段见下
        let sign = BleSign.signRateOrder(
            loginCode: String(repeating: "a", count: 32),
            telephone: "13812345678", deviceId: "143",
            xfModel: "0", randomNumber: "AB12")
        check(sign == "024cadb62e492719ef2d690f2cb2ae3e", "蓝牙下费率嵌套 MD5 签名向量")
        check(BleSign.signParams(sessionKey: "", raw: "x") == nil, "空 loginCode 拒绝签名")
        let upload = BleRequestFields.upload(protocolType: "02", randomNumber: "AB12",
                                             xfData: "AABB", signature: "s")
        check(upload["xfData"] == "aabb" && upload["randomNumber"] == "ab12",
              "上传字段强制小写")
        // AES-128-ECB 向量：明文 "prefix-0A0B" PKCS#7 填充
        check(KlcxkjCrypto.decryptByAes("yraKsAwajOpKXyu5y7RlBw==") == "prefix-0A0B",
              "clData AES 解密")
        check(KlcxkjCrypto.writeBackBytes(clData: "yraKsAwajOpKXyu5y7RlBw==") == [0x0A, 0x0B],
              "写回字节取 - 后段")
        check(KlcxkjCrypto.decryptByAes("") == nil, "空密文拒绝")
    }

    // MARK: 结算三态

    static func settlement() {
        check(SettlementProbe.probeMoney(#"{"success":true,"data":{"consumeMoney":40}}"#)
              == .found(0.04), "consumeMoney 40 厘 = 0.04 元")
        check(SettlementProbe.probeMoney(#"{"success":true,"data":{"consumeMoney":"40"}}"#)
              == .found(0.04), "consumeMoney 字符串同样换算")
        check(SettlementProbe.probeMoney(#"{"success":true,"data":{"consumeMoney":0}}"#)
              == .knownZero, "字段为 0 是 knownZero 不是 unknown")
        check(SettlementProbe.probeMoney(#"{"data":{"consumeMoney":null}}"#) == .unknown,
              "null 字段是 unknown")
        check(SettlementProbe.probeMoney(#"{"data":{"balance":100}}"#) == .unknown,
              "余额字段不当消费金额")
        check(SettlementProbe.probeMoney(#"{"data":{"preDeductMoney":500}}"#) == .unknown,
              "预扣字段不当消费金额")
        check(SettlementProbe.probeMoney(#"{"data":{"serviceFee":3}}"#) == .found(0.003),
              "未知金额字段名兜底并换算")
        check(SettlementProbe.probeMoney(#"{"data":{"serviceFee":0}}"#) == .unknown,
              "兜底命中的 0 不算零消费")
        check(SettlementProbe.probeMoney("不是 JSON") == .unknown, "非 JSON 为 unknown")
        check(SettlementProbe.probeMoney(#"{"success":false,"data":{"consumeMoney":40}}"#)
              == .unknown, "success=false 不采信金额")
        check(SettlementProbe.isUnsettledPreDeductResponse(
            #"{"success":true,"data":{"consumeMoney":0,"preDeductMoney":500,"preDeductMoneyAfter":500}}"#),
            "未结算预扣态识别")
        check(!SettlementProbe.isUnsettledPreDeductResponse(
            #"{"success":true,"data":{"consumeMoney":40,"preDeductMoney":500,"preDeductMoneyAfter":460}}"#),
            "已结算不误判")

        var probe = BillProbe()
        probe.observe(matchedAmount: nil, sawBill: false, succeeded: true)
        check(probe.resolvedAmount(directZero: true) == 0,
              "直答 0 且账单从未出现 = 真零消费")
        var probe2 = BillProbe()
        probe2.observe(matchedAmount: nil, sawBill: true, succeeded: true)
        check(probe2.resolvedAmount(directZero: true) == nil,
              "账单出现但金额未填 = 未结算完")
        var probe3 = BillProbe()
        probe3.observe(matchedAmount: nil, sawBill: false, succeeded: false)
        check(probe3.resolvedAmount(directZero: true) == nil,
              "账单查询失败不能判零消费")
    }

    // MARK: 日志脱敏

    static func redactor() {
        let json = #"{"loginCode":"abc123","errorCode":0,"useCode":"00123456"}"#
        let masked = LogRedactor.mask(json)
        check(!masked.contains("abc123") && !masked.contains("00123456"),
              "JSON 敏感键打码")
        check(masked.contains(#""errorCode":0"#), "errorCode 不误伤")
        let form = "telephone=13812345678&password=secret1&month=2026-12"
        let maskedForm = LogRedactor.mask(form)
        check(!maskedForm.contains("13812345678") && !maskedForm.contains("secret1"),
              "form 敏感键打码")
        check(maskedForm.contains("month=2026-12"), "普通字段保留")
        check(LogRedactor.mask("联系 13812345678 确认").contains("138****5678"),
              "手机号打码")
        // 支付卡类 / 门户扩充键
        let cardPayload = #"{"privateKey":"PK123","sw-Authorization":"Bearer xyz","payCode":"123456"}"#
        let maskedCard = LogRedactor.mask(cardPayload)
        check(!maskedCard.contains("PK123") && !maskedCard.contains("123456"),
              "支付卡类敏感键打码")
        check(!LogRedactor.mask("Cookie: CASTGC=TGT-1; JSESSIONID=abc").contains("TGT-1"),
              "Cookie 整行打码")
        check(!LogRedactor.mask("Authorization: Bearer abc.def-123").contains("abc.def"),
              "Bearer 令牌打码")
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signaturepart"
        check(!LogRedactor.mask("token=\(jwt)").contains("eyJ"), "JWT 打码")
    }

    // MARK: 通道 / 外壳 / 洗澡码 / form

    static func policy() {
        check(ChannelPolicy.primary(isBle: true, communicationTypeId: 4) == .ble,
              "isBle 标记优先于通信类型")
        check(ChannelPolicy.primary(isBle: nil, communicationTypeId: 4) == .cloud,
              "communicationTypeId=4 走云端")
        check(ChannelPolicy.primary(isBle: false, communicationTypeId: nil) == .cloud,
              "未知类型先云端兜底蓝牙")
        check(ChannelPolicy.primary(qrModel: "M") == .ble, "二维码 M 型蓝牙")
        check(ChannelPolicy.primary(qrModel: "G") == .cloud, "二维码 G 型云端")

        check(QuzhiShell.isSuccess(success: true, errorCode: 0), "外壳成功判据")
        check(!QuzhiShell.isSuccess(success: true, errorCode: 8),
              "success=true 但 errorCode=8 不是成功")
        check(!QuzhiShell.isSuccess(success: false, errorCode: 0), "success=false 不是成功")
        check(QuzhiShell.sessionExpiredCode == 8 && QuzhiShell.useCodeQuotaCode == 79,
              "错误码 8/79")

        check(UseCodePolicy.isValidCode("00123456"), "洗澡码保留前导零")
        check(!UseCodePolicy.isValidCode("1234567"), "7 位洗澡码拒绝")
        check(!UseCodePolicy.isValidCode("0012345a"), "非数字洗澡码拒绝")
        let now = Date(timeIntervalSince1970: 1_000_000)
        check(UseCodePolicy.candidateRemaining(
            expiresAt: now.addingTimeInterval(180), now: now) == 180,
            "候选码 180 秒有效")
        check(UseCodePolicy.candidateRemaining(
            expiresAt: now.addingTimeInterval(-5), now: now) == 0,
            "候选码过期归零")

        let encoded = String(data: FormEncoding.encode(["b": "x y", "a": "1&2"]),
                             encoding: .utf8)
        check(encoded == "a=1%262&b=x+y", "form 编码：排序、空格+、&百分号")
    }

    // MARK: 充值签名 / 金额规整（套餐元、钱包厘不混用）

    static func recharge() {
        // 金额规整：去多余小数与前导零
        check(RechargePolicy.normalizeAmount("10.00") == "10", "10.00 规整为 10")
        check(RechargePolicy.normalizeAmount("10.50") == "10.5", "10.50 规整为 10.5")
        check(RechargePolicy.normalizeAmount("0.10") == "0.1", "0.10 规整为 0.1")
        check(RechargePolicy.normalizeAmount("007") == "7", "前导零去掉")
        check(RechargePolicy.normalizeAmount(" 20 ") == "20", "首尾空格去掉")
        check(RechargePolicy.normalizeAmount("0.01") == "0.01", "下限 0.01 合法")
        check(RechargePolicy.normalizeAmount("10000") == "10000", "上限 10000 合法")
        check(RechargePolicy.normalizeAmount("0") == nil, "0 不合法")
        check(RechargePolicy.normalizeAmount("0.001") == nil, "三位小数不合法")
        check(RechargePolicy.normalizeAmount("10000.01") == nil, "超上限不合法")
        check(RechargePolicy.normalizeAmount("-5") == nil, "负数不合法")
        check(RechargePolicy.normalizeAmount("abc") == nil, "非数字不合法")
        check(RechargePolicy.normalizeAmount("1.2.3") == nil, "双小数点不合法")
        check(RechargePolicy.normalizeAmount("") == nil, "空金额不合法")
        check(RechargePolicy.normalizeAmount(yuan: 10.0) == "10", "Double 10 元规整")
        check(RechargePolicy.normalizeAmount(yuan: 10.5) == "10.5", "Double 10.5 元规整")

        // 签名向量（文档 8.3：四字段字典序 key+value + sign-kailu=，MD5 小写）
        // raw = loginCodeabc123payWay2rechargeMoney10telPhone13812345678sign-kailu=
        check(RechargeSign.signature(loginCode: "abc123", payWay: "2",
                                     rechargeMoney: "10", telPhone: "13812345678")
              == "8e54b7021fea9645ecb268e3669bd241", "充值签名向量 1")
        check(RechargeSign.signature(loginCode: String(repeating: "a", count: 32),
                                     payWay: "2", rechargeMoney: "10.5",
                                     telPhone: "13812345678")
              == "a1859c7ac3d30d2790c71db995e5e098", "充值签名向量 2（小数金额）")

        // payWay 含 "2" 才允许支付宝
        check(RechargePolicy.payWayAllowsAlipay("2"), "payWay=2 允许支付宝")
        check(RechargePolicy.payWayAllowsAlipay("1,2"), "payWay=1,2 允许支付宝")
        check(!RechargePolicy.payWayAllowsAlipay("1"), "payWay=1 不允许")
        check(!RechargePolicy.payWayAllowsAlipay("1,3"), "payWay=1,3 不允许")
        check(!RechargePolicy.payWayAllowsAlipay(nil), "payWay 缺失不允许")
        check(!RechargePolicy.payWayAllowsAlipay(""), "payWay 空不允许")
        check(RechargePolicy.payWayAllowsAlipay("12"), "payWay=12 无分隔符含支付宝")
        check(RechargePolicy.payWayAllowsWechat("1"), "payWay=1 允许微信")
        check(RechargePolicy.payWayAllowsWechat("1,2"), "payWay=1,2 允许微信")
        check(!RechargePolicy.payWayAllowsWechat("2"), "payWay=2 不含微信")
        check(RechargePolicy.payWayTokens("1,2") == ["1", "2"], "payWay 拆段")

        // orderInfo 须含 sign= 且非 http 开头
        check(RechargePolicy.isAlipayOrderInfo("app_id=1&sign=abc&sign_type=RSA2"),
              "App Pay 单通过")
        check(!RechargePolicy.isAlipayOrderInfo("https://openapi.alipay.com/gateway.do?sign=abc"),
              "网页支付链接拒绝")
        check(!RechargePolicy.isAlipayOrderInfo("app_id=1&total_amount=10"),
              "无 sign= 拒绝")
        check(!RechargePolicy.isAlipayOrderInfo(nil), "orderInfo 缺失拒绝")
        check(!RechargePolicy.isAlipayOrderInfo("  "), "orderInfo 空白拒绝")

        // 拉起 URL：orderInfo 整体编码一次，& 与 = 不裸露
        let url = RechargePolicy.alipayURLString(orderInfo: "a=1&sign=x y")
        check(url.hasPrefix("alipays://platformapi/startapp?appId=20000067&orderSuffix="),
              "支付宝 scheme 前缀")
        check(url.contains("a%3D1%26sign%3Dx%20y"), "orderInfo 百分号编码")
    }

    // MARK: 月账单汇总（单位：元）

    static func billStats() {
        let summary = BillStats.summarize(amountsYuan: [2.94, 1.06, 6.0])
        check(abs(summary.totalYuan - 10.0) < 0.0001, "月账单总消费求和（元）")
        check(summary.count == 3, "月账单笔数")
        check(abs(summary.averageYuan - 10.0 / 3.0) < 0.0001, "单笔平均")
        check(summary.maxYuan == 6.0, "单笔最高")
        check(BillStats.summarize(amountsYuan: []) == .empty, "空账单汇总为零")
        check(BillStats.summarize(amountsYuan: [0, -1]).count == 0,
              "零/负金额不进汇总")

        check(BillStats.shiftedMonth("2026-12", by: 1) == "2027-01", "月份跨年进位")
        check(BillStats.shiftedMonth("2026-01", by: -1) == "2025-12", "月份跨年回退")
        check(BillStats.shiftedMonth("2026-06", by: 0) == "2026-06", "月份不变")
        check(BillStats.shiftedMonth("2026-13", by: 1) == nil, "非法月份拒绝")
        check(BillStats.shiftedMonth("bad", by: 1) == nil, "非法格式拒绝")
    }

    // MARK: 低余额提醒判定

    static func lowBalance() {
        check(LowBalancePolicy.decide(balanceYuan: 3, thresholdYuan: 5,
                                      lastNotifiedDay: nil, today: "2026-12-24")
              == .notify, "低于阈值未提醒过 → 提醒")
        check(LowBalancePolicy.decide(balanceYuan: 3, thresholdYuan: 5,
                                      lastNotifiedDay: "2026-12-24", today: "2026-12-24")
              == .none, "同一天已提醒 → 不刷屏")
        check(LowBalancePolicy.decide(balanceYuan: 3, thresholdYuan: 5,
                                      lastNotifiedDay: "2026-12-23", today: "2026-12-24")
              == .notify, "次日仍低 → 再提醒")
        check(LowBalancePolicy.decide(balanceYuan: 20, thresholdYuan: 5,
                                      lastNotifiedDay: "2026-12-24", today: "2026-12-24")
              == .reset, "余额回升 → 重置记录")
        check(LowBalancePolicy.decide(balanceYuan: 20, thresholdYuan: 5,
                                      lastNotifiedDay: nil, today: "2026-12-24")
              == .none, "余额正常且无记录 → 无动作")
        check(LowBalancePolicy.decide(balanceYuan: 5, thresholdYuan: 5,
                                      lastNotifiedDay: nil, today: "2026-12-24")
              == .none, "等于阈值不算低余额")
    }
}
