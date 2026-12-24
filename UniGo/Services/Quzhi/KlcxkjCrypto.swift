import Foundation
import CommonCrypto

// 凯路设备域 AES 解密。移植自 LinYu iOS（MIT）的 KlcxkjCrypto。
// AES-128-ECB，密钥 "20210118klcx@002"，无填充；密文标准 Base64；
// 解密后手动去 PKCS#7，再按 C 字符串截断。
// 结算写回（0x86）数据来自服务端 clData 解密结果，缺了它设备侧
// 离线记录清不掉，下次开阀报「设备正在使用中」。

enum KlcxkjCrypto {
    private static let aesKey = "20210118klcx@002"

    /// 解密设备域数据。明文格式 `<前缀>-<dataHex>`，取 `-` 之后段写回设备。
    static func decryptByAes(_ cipher: String) -> String? {
        guard !cipher.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let decoded = base64Decode(cipher) else { return nil }
        let decrypted: Data
        if decoded.count % 16 == 0 && !decoded.isEmpty {
            decrypted = aesEcbDecrypt(decoded) ?? decoded
        } else {
            decrypted = decoded
        }
        let text = stripPaddingToText(decrypted)
        return text.isEmpty ? nil : text
    }

    /// clData → 0x86 写回字节。
    static func writeBackBytes(clData: String) -> [UInt8]? {
        guard let plain = decryptByAes(clData) else { return nil }
        let hexPart = plain.contains("-")
            ? String(plain.split(separator: "-", maxSplits: 1).last ?? "") : plain
        guard let bytes = BleFrame.fromHex(hexPart), !bytes.isEmpty else { return nil }
        return bytes
    }

    private static func aesEcbDecrypt(_ data: Data) -> Data? {
        let keyData = Data(aesKey.utf8)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var outLength = 0
        let status = out.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            guard let outPtr = outBytes.bindMemory(to: UInt8.self).baseAddress else {
                return CCCryptorStatus(kCCMemoryFailure)
            }
            return data.withUnsafeBytes { dataBytes -> CCCryptorStatus in
                guard let dataPtr = dataBytes.bindMemory(to: UInt8.self).baseAddress else {
                    return CCCryptorStatus(kCCMemoryFailure)
                }
                return keyData.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                    guard let keyPtr = keyBytes.bindMemory(to: UInt8.self).baseAddress else {
                        return CCCryptorStatus(kCCMemoryFailure)
                    }
                    return CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr, keyData.count,
                        nil,
                        dataPtr, data.count,
                        outPtr, outCapacity,
                        &outLength
                    )
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else { return nil }
        return out.prefix(outLength)
    }

    private static func stripPaddingToText(_ data: Data) -> String {
        let n = data.count
        guard n > 0 else { return "" }
        var effective = data
        let last = Int(data[n - 1])
        if last >= 1 && last <= n {
            let start = n - last
            for i in stride(from: n - 1, through: start, by: -1) {
                if Int(data[i]) != last { return "" }
            }
            effective = data.prefix(n - last)
        }
        let zeroIndex = effective.firstIndex(of: 0) ?? effective.count
        let bytes = effective.prefix(zeroIndex)
        return String(data: Data(bytes), encoding: .utf8) ?? ""
    }

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

    private static func base64Decode(_ input: String) -> Data? {
        var out = Data()
        var quad = [Int](repeating: 0, count: 4)
        var cnt = 0
        for ch in input {
            if ch == "=" || !alphabet.contains(ch) { break }
            guard let v = alphabet.firstIndex(of: ch) else { continue }
            quad[cnt] = v
            cnt += 1
            if cnt == 4 {
                out.append(UInt8(((quad[0] << 2) | ((quad[1] & 0x30) >> 4)) & 0xFF))
                out.append(UInt8((((quad[1] & 0x0F) << 4) | ((quad[2] & 0x3C) >> 2)) & 0xFF))
                out.append(UInt8((((quad[2] & 0x03) << 6) | quad[3]) & 0xFF))
                cnt = 0
            }
        }
        if cnt == 2 {
            out.append(UInt8(((quad[0] << 2) | ((quad[1] & 0x30) >> 4)) & 0xFF))
        } else if cnt == 3 {
            out.append(UInt8(((quad[0] << 2) | ((quad[1] & 0x30) >> 4)) & 0xFF))
            out.append(UInt8((((quad[1] & 0x0F) << 4) | ((quad[2] & 0x3C) >> 2)) & 0xFF))
        }
        return out.isEmpty ? nil : out
    }
}
