import SwiftUI
import UIKit

/// 应用中心：学校各系统直达入口，点按直接打开目标地址，
/// 不经中间页。教务已捕获 WebVPN 改写基址时直达教务首页，
/// 未捕获时直达 WebVPN 登录。
struct AppCenterView: View {
    @State private var searchText = ""

    var body: some View {
        List {
            ForEach(CampusApp.Category.allCases, id: \.self) { category in
                let apps = filteredApps(in: category)
                if !apps.isEmpty {
                    Section(category.rawValue) {
                        ForEach(apps) { app in
                            Button {
                                UIApplication.shared.open(app.targetURL)
                            } label: {
                                appRow(app)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("应用中心")
        .searchable(text: $searchText, prompt: "搜索应用")
    }

    private func filteredApps(in category: CampusApp.Category) -> [CampusApp] {
        CampusApp.registry.filter { app in
            app.category == category
                && (searchText.isEmpty || app.name.contains(searchText))
        }
    }

    private func appRow(_ app: CampusApp) -> some View {
        HStack(spacing: 12) {
            Image(systemName: app.systemImage)
                .font(.title3)
                .frame(width: 32)
                .foregroundStyle(Color.accentColor)
            Text(app.name)
                .foregroundStyle(.primary)
            if app.access == .restricted {
                Text("需 WebVPN")
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.orange.opacity(0.12), in: Capsule())
                    .foregroundStyle(.orange)
            }
            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

/// 应用注册表条目（名称/分类/图标/直达地址/校外受限标记）。
struct CampusApp: Identifiable {
    enum Category: String, CaseIterable {
        case academic = "教务学习"
        case life = "生活服务"
        case campus = "校园信息"
    }

    enum Access {
        /// 校外受限，需先登录 WebVPN
        case restricted
        /// 直达子域名
        case direct
        /// 门户内页面
        case portal
    }

    var id: String
    var name: String
    var category: Category
    var systemImage: String
    var url: URL
    var access: Access

    /// 点按直达地址。教务优先用已捕获的 WebVPN 改写基址
    /// 直达教务首页；未捕获时直达 WebVPN 登录，不落提示页。
    var targetURL: URL {
        if id == "academic" {
            if let base = PortalConfig.webVPNAcademicBase,
               let direct = URL(string: base + "/index_initMenu.html") {
                return direct
            }
            return PortalConfig.webVPNLoginURL
        }
        return url
    }

    static let registry: [CampusApp] = [
        CampusApp(
            id: "academic", name: "教务系统", category: .academic,
            systemImage: "book",
            url: URL(string: "https://jwxt.just.edu.cn/sso/Sudylogin")!,
            access: .restricted
        ),
        CampusApp(
            id: "portal-schedule", name: "个人日程", category: .academic,
            systemImage: "calendar",
            url: PortalConfig.portalScheduleURL,
            access: .portal
        ),
        CampusApp(
            id: "library", name: "网上图书馆", category: .academic,
            systemImage: "books.vertical",
            url: URL(string: "https://lib.just.edu.cn/")!,
            access: .direct
        ),
        CampusApp(
            id: "payment", name: "缴费平台", category: .life,
            systemImage: "creditcard",
            url: URL(string: "https://jfpt.just.edu.cn/")!,
            access: .direct
        ),
        CampusApp(
            id: "student-affairs", name: "智慧学工", category: .life,
            systemImage: "person.2",
            url: URL(string: "https://stuhome.just.edu.cn/")!,
            access: .restricted
        ),
        CampusApp(
            id: "portal", name: "信息门户", category: .campus,
            systemImage: "building.columns",
            url: PortalConfig.portalAppCenterURL,
            access: .portal
        ),
        CampusApp(
            id: "webvpn", name: "WebVPN 登录", category: .campus,
            systemImage: "lock.shield",
            url: PortalConfig.webVPNLoginURL,
            access: .portal
        ),
    ]
}
