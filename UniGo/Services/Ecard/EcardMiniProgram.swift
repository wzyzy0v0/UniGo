import Foundation
import LocalAuthentication
import UIKit
import os

/// 打开科港 ecard 微信小程序。
///
/// 科港 ecard 未在微信公众平台声明明文 Scheme，加密 Scheme 的
/// ticket 只能由小程序主体服务端生成，第三方 App 无法用
/// weixin://dl/business 直达（2026-12-24 真机实测两种写法均
/// 显示「当前页面无法访问」）。改走剪贴板路线：复制完整
/// #小程序 分享链接后打开微信，用户粘贴到文件传输助手点开，
/// 或下拉最近小程序点科港 ecard。
enum EcardMiniProgram {
    static let displayName = "科港 ecard"
    /// 完整分享链接（校园码页复制链接，用户提供；更新只改这一处）。
    static let shareLink = "#小程序://科港Ecard/SJegZsrIctlElkz"
    /// 小程序原始 ID（gh_ 开头，用户从小程序更多资料提供后填入）。
    /// 非空时优先 jumpWxa 一键直达校园码页，剪贴板降为兜底。
    static let originalID = ""
    static let guideText =
        "链接已复制。打开微信后粘贴到文件传输助手点开，或下拉最近小程序点「科港 ecard」。"

    /// 打开校园码：有原始 ID 先试 jumpWxa 直达
    /// pages/codefd/codefd，微信未拉起再走剪贴板。
    @MainActor
    static func openCampusCode(completion: @escaping (Bool) -> Void) {
        guard !originalID.isEmpty,
              let url = URL(string:
                "weixin://app/wxd930ea5d5a258f4f/jumpWxa/"
                + "?userName=\(originalID)&path=pages/codefd/codefd.html")
        else {
            openViaClipboard(completion: completion)
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in
                if success { completion(true) }
                else { openViaClipboard(completion: completion) }
            }
        }
    }

    /// 复制分享链接并打开微信；completion(false) 表示微信未打开。
    @MainActor
    static func openViaClipboard(completion: @escaping (Bool) -> Void) {
        UIPasteboard.general.string = shareLink
        guard let url = URL(string: "weixin://") else {
            completion(false)
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            Task { @MainActor in completion(success) }
        }
    }
}

/// 校园码身份验证：Face ID 优先，失败可回退设备密码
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
