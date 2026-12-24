import Foundation
import UIKit

/// 打开科港 ecard 微信小程序。
///
/// 小程序原始 ID：gh_327eb1422f91（公开信息，见小程序更多资料）。
/// 三条外部直达路线均已于 2026-12-24 真机证伪，不要再启用：
/// 明文 Scheme（科港未在公众平台声明，报「当前页面无法访问」）、
/// 分享链接段拼加密 Scheme 的 t=（ticket 只能由主体服务端生成）、
/// jumpWxa（微信报 universal link 校验不通过）。
/// 定版走剪贴板：复制完整 #小程序 分享链接后打开微信，用户
/// 粘贴到文件传输助手点开，或下拉最近小程序点科港 ecard。
enum EcardMiniProgram {
    static let displayName = "科港 ecard"
    /// 完整分享链接（校园码页复制链接，用户提供；更新只改这一处）。
    static let shareLink = "#小程序://科港Ecard/SJegZsrIctlElkz"
    static let guideText =
        "链接已复制。打开微信后粘贴到文件传输助手点开，或下拉最近小程序点「科港 ecard」。"

    /// 打开校园码：复制分享链接并打开微信；
    /// completion(false) 表示微信未打开。
    @MainActor
    static func openCampusCode(completion: @escaping (Bool) -> Void) {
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
