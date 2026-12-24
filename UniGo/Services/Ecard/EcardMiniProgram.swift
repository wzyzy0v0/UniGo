import Foundation
import LocalAuthentication
import UIKit
import os

/// 跳转科港 ecard 微信小程序（定版主路径：充值、付款日常走小程序）。
///
/// iOS 拉起指定小程序的公开方式只有微信开放平台 OpenSDK
/// （WXLaunchMiniProgramReq，需本 App 在开放平台注册），UniGo 未接入。
/// 这里尝试 weixin:// URL scheme 直达，失败则提示手动打开；
/// scheme 是否直达科港 ecard 待真机验证，不宣称已打通。
/// 集成提醒：若改用 canOpenURL 预检，需在 Info.plist 的
/// LSApplicationQueriesSchemes 中声明 weixin（project.yml 维护，本模块不改）。
enum EcardMiniProgram {
    /// 科港 ecard 小程序 AppID（逆向文档样本）。
    static let appId = "wx7f2ccbf6c76408c1"
    static let displayName = "科港 ecard"

    private static let log = Logger(subsystem: "com.wzyzy0v0.unigo", category: "ecard")

    /// 尝试打开小程序；completion(true) 只表示微信被拉起，
    /// 是否直达科港 ecard 待真机验证。false 时 UI 应提示手动打开。
    @MainActor
    static func open(completion: @escaping (Bool) -> Void) {
        let candidates = [
            "weixin://dl/business/?appid=\(appId)",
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
