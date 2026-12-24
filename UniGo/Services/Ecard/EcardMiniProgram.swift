import Foundation
import LocalAuthentication
import UIKit
import os

/// 跳转科港 ecard 微信小程序（定版主路径：充值、付款日常走小程序）。
///
/// 拉起小程序优先用用户提供的小程序分享链接（#小程序:// 形式），
/// 其路径段即加密 URL Scheme 的 ticket：
/// weixin://dl/business/?t=TICKET
/// 兜底明文 URL Scheme（appid + path，path 必填，缺失时微信显示
/// 「当前页面无法访问」；明文 Scheme 需小程序主体在公众平台声明）。
/// 不依赖 Universal Link 与关联域名，侧载重签改 bundle id 不受影响。
/// ticket 不写日志。
enum EcardMiniProgram {
    /// 科港 ecard 小程序 AppID（逆向文档样本）。
    static let appId = "wx7f2ccbf6c76408c1"
    static let displayName = "科港 ecard"
    /// 用户提供的小程序分享链接路径段（加密 Scheme ticket）。
    static let shareTicket = "SJegZsrIctlElkz"

    private static let log = Logger(subsystem: "com.wzyzy0v0.unigo", category: "ecard")

    /// 小程序入口页（app-config.json 的 entryPagePath）。
    static let entryPath = "pages/index/index"
    /// 校园码二维码页（funcPart 的 qrcodeFD 入口，解包代码 path 字段；
    /// pages/codefd/offline 为双离线码，pages/payCode/payCode 为支付码）。
    static let campusCodePath = "pages/codefd/codefd"

    /// 尝试打开小程序；completion(true) 只表示微信被拉起，
    /// 是否直达科港 ecard 待真机验证。false 时 UI 应提示手动打开。
    @MainActor
    static func open(
        path targetPath: String = entryPath,
        completion: @escaping (Bool) -> Void
    ) {
        let path = targetPath.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics
        ) ?? targetPath
        let candidates = [
            "weixin://dl/business/?t=\(shareTicket)",
            "weixin://dl/business/?appid=\(appId)&path=\(path)&env_version=release",
            "weixin://",
        ]
        openNext(candidates[...], completion: completion)
    }

    @MainActor
    private static func openNext(
        _ candidates: ArraySlice<String>,
        completion: @escaping (Bool) -> Void
    ) {
        guard let first = candidates.first, let url = URL(string: first) else {
            completion(false)
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in
                if success {
                    log.info("wechat opened via url scheme")
                    completion(true)
                } else if candidates.count > 1 {
                    openNext(candidates.dropFirst(), completion: completion)
                } else {
                    log.error("wechat url scheme open failed")
                    completion(false)
                }
            }
        }
    }
}

/// 付款码身份验证：Face ID 优先，失败可回退设备密码
/// （.deviceOwnerAuthentication 标准用法）。
enum EcardBiometricGate {
    /// 验证通过返回 true；用户取消、验证失败、无可用方式均返回 false。
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "输入密码"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            ) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}
