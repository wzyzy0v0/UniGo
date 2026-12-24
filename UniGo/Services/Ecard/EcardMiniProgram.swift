import Foundation
import LocalAuthentication
import UIKit
import os

/// 跳转科港 ecard 微信小程序（定版主路径：充值、付款日常走小程序）。
///
/// 使用微信明文 URL Scheme 拉起小程序：
/// weixin://dl/business/?appid=APPID&path=PATH&env_version=release
/// path 为必填项，缺失时微信显示「当前页面无法访问」。
/// 明文 Scheme 需小程序主体在公众平台声明「明文 Scheme 拉起此小程序」；
/// 未声明时微信同样显示无法访问，UI 保留复制名称手动搜索入口。
/// 不依赖 Universal Link 与关联域名，侧载重签改 bundle id 不受影响。
enum EcardMiniProgram {
    /// 科港 ecard 小程序 AppID（逆向文档样本）。
    static let appId = "wx7f2ccbf6c76408c1"
    static let displayName = "科港 ecard"

    private static let log = Logger(subsystem: "com.wzyzy0v0.unigo", category: "ecard")

    /// 小程序入口页（app-config.json 的 entryPagePath）。
    static let entryPath = "pages/index/index"

    /// 尝试打开小程序；completion(true) 只表示微信被拉起，
    /// 是否直达科港 ecard 待真机验证。false 时 UI 应提示手动打开。
    @MainActor
    static func open(completion: @escaping (Bool) -> Void) {
        let path = entryPath.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics
        ) ?? entryPath
        let candidates = [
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
