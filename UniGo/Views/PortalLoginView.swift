import SwiftUI
import WebKit

/// 学校官方 WebVPN 登录容器。
///
/// 张家港校区教务必须经 WebVPN 访问（2026-12-24 用户确认），
/// 容器先打开官方 WebVPN 登录页（vpn.just.edu.cn），用户在页面内
/// 自己输入账密；登录后自动打开 WebVPN 改写的教务首页，
/// 中途若跳统一身份认证页，继续在同一容器内完成登录。
/// App 不注入脚本、不读取表单、不接触密码。完成后提取
/// *.just.edu.cn 的会话 Cookie 存 Keychain，供原生请求复用。
///
/// 成功判定（导航检测）：
/// 1. 页面离开 CAS、落到门户或教务等学校域名 → 成功；
/// 2. CAS 无 service 参数时登录后可能停在 ids2 的成功页，
///    检测到 TGC 类 Cookie 后主动跳转门户建立门户会话，
///    门户加载完成 → 成功；
/// 3. 自动判定未触发时，用户可点右上角「完成」手动确认，
///    只要已提取到学校域名 Cookie 即视为登录成功。
struct PortalLoginView: View {
    var onSuccess: () -> Void
    var onCancel: () -> Void

    @State private var isLoading = true
    @State private var hint: String?
    @State private var finishRequested = false

    var body: some View {
        NavigationStack {
            ZStack {
                PortalWebView(
                    finishRequested: $finishRequested,
                    isLoading: $isLoading,
                    onSuccess: onSuccess,
                    onHint: { hint = $0 }
                )
                if isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .navigationTitle("WebVPN 登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { finishRequested = true }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 4) {
                    if let hint {
                        Text(hint)
                            .foregroundStyle(.orange)
                    }
                    Text("在江苏科技大学 WebVPN 官方页面登录，UniGo 不接触你的密码")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
    }
}

/// WKWebView 包装：持久化数据存储 + 登录成功导航检测。
private struct PortalWebView: UIViewRepresentable {
    @Binding var finishRequested: Bool
    @Binding var isLoading: Bool
    var onSuccess: () -> Void
    var onHint: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSuccess: onSuccess, onHint: onHint, setLoading: { isLoading = $0 })
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 持久化存储：登录态跨 App 重启保留，会话未过期时可免密跳过。
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView
        webView.load(URLRequest(url: PortalConfig.webVPNLoginURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if finishRequested {
            // 避免在视图更新周期内改状态，异步复位。
            DispatchQueue.main.async { finishRequested = false }
            context.coordinator.finishManually()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        private let onSuccess: () -> Void
        private let onHint: (String?) -> Void
        private let setLoading: (Bool) -> Void
        /// 是否已判定成功，防止重复回调
        private var didFinish = false
        /// 是否已因 CAS 成功页主动跳转过门户
        private var didRedirectToPortal = false
        /// WebVPN 登录后是否已打开教务首页建立会话
        private var didOpenAcademic = false

        init(
            onSuccess: @escaping () -> Void,
            onHint: @escaping (String?) -> Void,
            setLoading: @escaping (Bool) -> Void
        ) {
            self.onSuccess = onSuccess
            self.onHint = onHint
            self.setLoading = setLoading
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            setLoading(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            setLoading(false)
            guard !didFinish, let url = webView.url else { return }
            evaluate(url: url)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            setLoading(false)
            reportFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            setLoading(false)
            // 重定向链中被新导航打断属正常现象，不提示。
            if (error as NSError).code == NSURLErrorCancelled { return }
            reportFailure(error)
        }

        /// 用户点「完成」：已提取到学校 Cookie 即成功，否则提示继续登录。
        func finishManually() {
            guard !didFinish else { return }
            Task { @MainActor in
                let count = await PortalSessionStore.harvestFromWebView()
                if count > 0 {
                    self.succeed()
                } else {
                    self.onHint("尚未检测到登录状态，请先在页面中完成登录")
                }
            }
        }

        // MARK: - 成功判定

        private func evaluate(url: URL) {
            guard let host = url.host?.lowercased() else { return }

            // WebVPN 网关：登录页停留等待用户输入；离开登录路径
            // （进入 /dana/home 等）视为 WebVPN 登录成功，随即打开
            // 改写后的教务首页，顺带完成统一身份认证。
            if host == PortalConfig.webVPNHost {
                let path = url.path.lowercased()
                if path.contains("/dana-na/auth/") { return }
                if !didOpenAcademic {
                    didOpenAcademic = true
                    webView?.load(URLRequest(url: PortalConfig.webVPNAcademicURL))
                } else if path.contains("danainfo=") || url.absoluteString.lowercased().contains("danainfo=") {
                    Task { @MainActor in
                        let count = await PortalSessionStore.harvestFromWebView()
                        if count > 0 { self.succeed() }
                    }
                }
                return
            }

            if host == PortalConfig.casHost {
                // 仍在 CAS：登录页本身不处理；离开登录路径（如成功页）
                // 且已有 TGC Cookie 时，跳转门户建立门户会话。
                let path = url.path.lowercased()
                guard !path.contains("/cas/login"), !didRedirectToPortal else { return }
                Task { @MainActor in
                    let cookies = await PortalSessionStore.webViewCookies()
                    let hasTicketGranting = cookies.contains {
                        PortalSessionStore.isSchoolDomain($0.domain)
                            && ($0.name.uppercased().contains("TGC")
                                || $0.name.uppercased().contains("CASTGC"))
                    }
                    if hasTicketGranting {
                        self.didRedirectToPortal = true
                        self.webView?.load(URLRequest(url: PortalConfig.portalURL))
                    }
                }
                return
            }

            // 落到门户 / 教务等学校域名，且不在登录路径上 → 登录成功。
            if PortalSessionStore.isSchoolDomain(host),
               !url.path.lowercased().contains("/cas/login") {
                Task { @MainActor in
                    let count = await PortalSessionStore.harvestFromWebView()
                    if count > 0 {
                        self.succeed()
                    } else {
                        self.onHint("已进入门户但未取到会话，请点右上角「完成」重试")
                    }
                }
            }
        }

        private func succeed() {
            guard !didFinish else { return }
            didFinish = true
            onHint(nil)
            onSuccess()
        }

        private func reportFailure(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                onHint("页面加载失败，请检查网络后下拉重试或重新打开")
            }
        }
    }
}
