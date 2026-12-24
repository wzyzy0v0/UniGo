import Foundation

// 日志脱敏。借鉴 LinYu iOS（MIT，https://github.com/yehu-imei/linyu-ios）
// 的 LogRedactor，并扩充科港 ecard 与信息门户的敏感键。
// 纪律：接口层日志只记路径、状态码、耗时，不记请求体；
// 即便如此，任何要落日志/导出的文本先过一遍 mask。

enum LogRedactor {
    private static let sensitiveKeys = [
        // 趣智校园
        "loginCode", "password", "oldPassword", "newPassword", "useCode",
        "code", "smsCode", "signature", "sign", "secret",
        "randomNumber", "random", "telephone", "telPhone", "newTelephone",
        "userId", "accountId", "snCode", "macAddress", "orderNo",
        // 科港 ecard
        "sw-Authorization", "privateKey", "publicKey", "payCode",
        "paymentCode", "qrCode", "offlineCode", "ssltype", "verno",
        "cardNo", "cardNumber", "accountNo", "bankCardNo", "idCard",
        // 信息门户 / CAS
        "cookie", "Cookie", "CASTGC", "JSESSIONID", "ticket",
        "execution", "lt", "_eventId",
        // 通用凭证
        "token", "accessToken", "refreshToken", "idToken", "jwt",
        "Authorization", "apiKey", "api_key", "client_secret",
        "name", "realName", "studentName", "studentNumber", "idCardNumber",
    ].joined(separator: "|")

    static func mask(_ text: String) -> String {
        var out = text
        // 手机号打码：138****5678
        out = out.replacingOccurrences(
            of: #"(?<!\d)(1[3-9]\d)\d{4}(\d{4})(?!\d)"#,
            with: "$1****$2", options: .regularExpression)
        // Bearer 令牌
        out = out.replacingOccurrences(
            of: #"(?i)(Bearer\s+)[A-Za-z0-9._\-+/=]+"#,
            with: "$1***", options: .regularExpression)
        // JWT 三段式
        out = out.replacingOccurrences(
            of: #"\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\b"#,
            with: "***", options: .regularExpression)
        // JSON 形态："key": "value" / "key": 123
        let json = #"(?i)("(?:\#(sensitiveKeys))"\s*:\s*)(?:"(?:\\.|[^"\\])*(?:"|$)|[^,}\s\]]+)"#
        out = out.replacingOccurrences(of: json, with: "$1\"***\"", options: .regularExpression)
        // form / query 形态：key=value&...
        let form = #"(?i)(?<![\p{L}\p{N}_])((?:\#(sensitiveKeys))=)[^&\r\n{}]+"#
        out = out.replacingOccurrences(of: form, with: "$1***", options: .regularExpression)
        // Cookie 头形态：Cookie: a=b; c=d（整行打码，键名不在敏感表里也一样）
        out = out.replacingOccurrences(
            of: #"(?i)((?:Set-)?Cookie\s*:\s*)[^\r\n]+"#,
            with: "$1***", options: .regularExpression)
        return out
    }

    /// 导出日志时逐行过滤：只保留主记录行，剔除历史版本的原始载荷行，并再脱敏一遍。
    /// 借鉴 LinYu LogRedactor.exportLines。
    static func exportLines(_ history: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let record = #"^\[(?:\d{2}-\d{2} )?\d{2}:\d{2}:\d{2}\.\d{3}\] \[[IWE]\] "#
        let legacyPayload = #"结算原始响应|收帧非法|原始响应|requestBody|responseBody"#
        return history.split(whereSeparator: \.isNewline).filter {
            $0.range(of: record, options: .regularExpression) != nil &&
                $0.range(of: legacyPayload, options: .regularExpression) == nil
        }.suffix(limit).map { mask(String($0)) }
    }
}
