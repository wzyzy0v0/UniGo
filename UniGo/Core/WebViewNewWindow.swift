import WebKit

/// WKWebView 新窗口处理。
///
/// 门户「我的应用」等卡片用 window.open / target=_blank 打开
/// 子系统（如教务系统）。WKWebView 默认不处理新窗口请求，
/// 未实现 WKUIDelegate.createWebViewWith 时点击会被系统直接
/// 丢弃，表现为卡片高亮但无跳转（2026-12-25 真机反馈）。
/// 统一在当前 WebView 内加载新窗口请求，保持登录态与
/// WebVPN 改写链路不断。
enum WebViewNewWindow {
    /// 允许页面脚本自动打开窗口（window.open），
    /// 否则非用户手势触发的打开会被拦截。
    static func configure(_ configuration: WKWebViewConfiguration) {
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
    }

    /// createWebViewWith 的统一实现：http/https 请求在当前
    /// WebView 加载并返回 nil（不创建新 WebView）。
    static func loadInCurrentWebView(
        _ request: URLRequest,
        in webView: WKWebView
    ) -> WKWebView? {
        if let scheme = request.url?.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            webView.load(request)
        }
        return nil
    }
}
