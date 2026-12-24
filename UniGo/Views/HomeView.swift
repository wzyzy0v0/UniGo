import SwiftUI

/// 首页：今日课程、热水状态、校园卡余额速览。
/// 数据接入后由 Portal / Quzhi / Ecard 三个服务填充，当前为占位。
struct HomeView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("今日课程") {
                    Label("登录信息门户后显示", systemImage: "calendar")
                        .foregroundStyle(.secondary)
                }
                Section("热水") {
                    Label("登录趣智校园后显示", systemImage: "drop")
                        .foregroundStyle(.secondary)
                }
                Section("校园卡") {
                    Label("登录科港 ecard 后显示", systemImage: "creditcard")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("UniGo")
        }
    }
}
