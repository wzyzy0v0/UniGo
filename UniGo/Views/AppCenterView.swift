import SwiftUI
import UIKit
import WebKit

/// 应用中心：借鉴门户「我的应用 / 应用中心」（#/appcenter，
/// 2026-12-25 实地扒取）的入口聚合。注册表只放已确认的直达
/// 地址；校历/校车为 CMS 静态页、直达地址未抓到，入口先落到
/// 门户应用中心，待真机校准后补直达。
///
/// 校外访问口径：门户应用直达子域名无一自动走 WebVPN；
/// 教务、智慧学工校外受限（需先登录 WebVPN），其余直达入口
/// 校外能否打开未逐一确认，行内如实标注，不打包票。
/// 成绩/考试/空教室/电费在门户无独立入口，不在此伪造入口，
/// 经教务系统或 UniGo 导入功能使用。
struct AppCenterView: View {
    @State private var searchText = ""
    @State private var selectedApp: CampusApp?

    var body: some View {
        List {
            ForEach(CampusApp.Category.allCases, id: \.self) { category in
                let apps = filteredApps(in: category)
                if !apps.isEmpty {
                    Section(category.rawValue) {
                        ForEach(apps) { app in
                            Button {
                                selectedApp = app
                            } label: {
                                appRow(app)
                            }
                        }
                    }
                }
            }
            Section {
                Text("成绩、考试、空教室、电费在门户没有独立入口："
                    + "校外先登录 WebVPN 再进教务系统，或用 UniGo 的"
                    + "课表/成绩/考试导入。直达地址不自动走 WebVPN。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("应用中心")
        .searchable(text: $searchText, prompt: "搜索应用")
        .sheet(item: $selectedApp) { app in
            CampusAppWebView(app: app)
        }
    }

    private func filteredApps(in category: CampusApp.Category) -> [CampusApp] {
        CampusApp.registry.filter { app in
            app.category == category
                && (searchText.isEmpty
                    || app.name.contains(searchText)
                    || app.note.contains(searchText))
        }
    }

    private func appRow(_ app: CampusApp) -> some View {
        HStack(spacing: 12) {
            Image(systemName: app.systemImage)
                .font(.title3)
                .frame(width: 32)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .foregroundStyle(.primary)
                    accessBadge(app.access)
                }
                Text(app.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func accessBadge(_ access: CampusApp.Access) -> some View {
        switch access {
        case .restricted:
            badge("需 WebVPN", color: .orange)
        case .direct:
            badge("直达", color: .secondary)
        case .portal:
            badge("门户内", color: .secondary)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
            .foregroundStyle(color)
    }
}

/// 应用注册表条目（名称/分类/图标/跳转/校外受限标记）。
struct CampusApp: Identifiable {
    enum Category: String, CaseIterable {
        case academic = "教务学习"
        case life = "生活服务"
        case campus = "校园信息"
    }

    enum Access {
        /// 校外受限，需先登录 WebVPN（直达地址不自动走 WebVPN）
        case restricted
        /// 直达子域名（校外能否打开未逐一确认）
        case direct
        /// 门户内页面（校外可直达门户）
        case portal
    }

    var id: String
    var name: String
    var category: Category
    var systemImage: String
    /// 直达地址；nil 表示直达未校准，先打开门户应用中心
    var url: URL?
    var access: Access
    var note: String

    var targetURL: URL {
        url ?? PortalConfig.portalAppCenterURL
    }

    static let registry: [CampusApp] = [
        CampusApp(
            id: "academic", name: "教务系统", category: .academic,
            systemImage: "book",
            url: URL(string: "https://jwxt.just.edu.cn/sso/Sudylogin"),
            access: .restricted,
            note: "课表/成绩/考试/选课；校外先登录 WebVPN"
        ),
        CampusApp(
            id: "portal-schedule", name: "个人日程", category: .academic,
            systemImage: "calendar",
            url: PortalConfig.portalScheduleURL,
            access: .portal,
            note: "门户日程：我的日程/当天课程/我的日历"
        ),
        CampusApp(
            id: "library", name: "网上图书馆", category: .academic,
            systemImage: "books.vertical",
            url: URL(string: "https://lib.just.edu.cn/"),
            access: .direct,
            note: "网上图书馆入口，电子资源直达"
        ),
        CampusApp(
            id: "payment", name: "缴费平台", category: .life,
            systemImage: "creditcard",
            url: URL(string: "https://jfpt.just.edu.cn/"),
            access: .direct,
            note: "直达子域名，不自动走 WebVPN"
        ),
        CampusApp(
            id: "student-affairs", name: "智慧学工", category: .life,
            systemImage: "person.2",
            url: URL(string: "https://stuhome.just.edu.cn/"),
            access: .restricted,
            note: "校外有限制页提示，需走 VPN"
        ),
        CampusApp(
            id: "welcome", name: "迎新系统", category: .life,
            systemImage: "sparkles",
            url: URL(string: "https://yingxin.just.edu.cn/"),
            access: .direct,
            note: "直达子域名，不自动走 WebVPN"
        ),
        CampusApp(
            id: "portal", name: "信息门户", category: .campus,
            systemImage: "building.columns",
            url: PortalConfig.portalAppCenterURL,
            access: .portal,
            note: "门户应用中心（校外可直达）"
        ),
        CampusApp(
            id: "map", name: "校园地图", category: .campus,
            systemImage: "map",
            url: URL(string: "https://gis.just.edu.cn/"),
            access: .direct,
            note: "直达子域名，不自动走 WebVPN"
        ),
        CampusApp(
            id: "calendar", name: "校历", category: .campus,
            systemImage: "calendar.badge.clock",
            url: nil,
            access: .portal,
            note: "CMS 静态页，直达地址待校准，先开门户应用中心"
        ),
        CampusApp(
            id: "shuttle", name: "校车", category: .campus,
            systemImage: "bus",
            url: nil,
            access: .portal,
            note: "CMS 静态页，直达地址待校准，先开门户应用中心"
        ),
        CampusApp(
            id: "webvpn", name: "WebVPN 登录", category: .campus,
            systemImage: "lock.shield",
            url: PortalConfig.webVPNLoginURL,
            access: .portal,
            note: "校外访问教务等受限系统前先登录"
        ),
    ]
}

/// 应用跳转容器：App 内 WebView 打开（复用门户/CAS 登录态的
/// 默认数据存储），也可转系统浏览器。受限应用顶部提示先走
/// WebVPN，并给一键打开 WebVPN 登录。
private struct CampusAppWebView: View {
    var app: CampusApp
    @Environment(\.dismiss) private var dismiss
    @State private var currentURL: URL
    @State private var isLoading = true

    init(app: CampusApp) {
        self.app = app
        _currentURL = State(initialValue: app.targetURL)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if app.access == .restricted {
                    HStack(spacing: 8) {
                        Label(
                            "校外需先登录 WebVPN，此直达地址不自动走 WebVPN",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        Spacer()
                        Button("打开 WebVPN") {
                            currentURL = PortalConfig.webVPNLoginURL
                        }
                        .font(.footnote)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground))
                }
                ZStack {
                    CampusWebView(url: currentURL, isLoading: $isLoading)
                    if isLoading {
                        ProgressView()
                            .controlSize(.large)
                            .padding(20)
                            .background(
                                .regularMaterial,
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                    }
                }
            }
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIApplication.shared.open(currentURL)
                    } label: {
                        Label("在浏览器打开", systemImage: "safari")
                    }
                }
            }
        }
    }
}

private struct CampusWebView: UIViewRepresentable {
    var url: URL
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        WebViewNewWindow.configure(configuration)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.loadedURL = url
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // 仅在目标地址变化时加载（如点「打开 WebVPN」），
        // 页面内跳转不被 update 打断。
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var isLoading: Bool
        var loadedURL: URL?

        init(isLoading: Binding<Bool>) {
            _isLoading = isLoading
        }

        /// 子系统 window.open 新窗口：在当前页加载。
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            WebViewNewWindow.loadInCurrentWebView(
                navigationAction.request, in: webView)
        }

        func webView(
            _ webView: WKWebView,
            didStartProvisionalNavigation navigation: WKNavigation!
        ) {
            isLoading = true
        }

        func webView(
            _ webView: WKWebView, didFinish navigation: WKNavigation!
        ) {
            isLoading = false
            // 登录后打开教务时顺手捕获 WebVPN 改写基址供导入复用。
            if let url = webView.url {
                _ = PortalConfig.captureWebVPNAcademicBase(
                    from: url.absoluteString
                )
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            isLoading = false
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!, withError error: Error
        ) {
            isLoading = false
        }
    }
}
