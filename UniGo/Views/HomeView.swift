import SwiftUI

/// 首页：今日课程、热水状态、校园卡余额速览。
struct HomeView: View {
    @ObservedObject private var quzhi = QuzhiService.shared
    @State private var snapshot = WidgetSharedStore.read()

    var body: some View {
        NavigationStack {
            List {
                Section("今日课程") {
                    if let name = snapshot.nextCourseName {
                        Label {
                            VStack(alignment: .leading) {
                                Text(name)
                                if let time = snapshot.nextCourseTime {
                                    Text(time).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: "calendar")
                        }
                    } else {
                        Label("登录信息门户后显示", systemImage: "calendar")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("热水") {
                    if quzhi.isLoggedIn {
                        LabeledContent("趣智余额", value: quzhi.balanceYuan.map { String(format: "¥%.2f", $0) } ?? "—")
                        if quzhi.isWaterRunning {
                            Label("用水进行中", systemImage: "drop.fill")
                                .foregroundStyle(.blue)
                        }
                    } else {
                        Label("登录趣智校园后显示", systemImage: "drop")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("校园卡") {
                    if let balance = snapshot.ecardBalance {
                        LabeledContent("校园卡余额", value: "¥\(balance)")
                    } else {
                        Label("导入令牌后显示余额", systemImage: "creditcard")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("UniGo")
            .refreshable {
                if quzhi.isLoggedIn { await quzhi.refreshAll() }
                snapshot = WidgetSharedStore.read()
            }
            .onAppear { snapshot = WidgetSharedStore.read() }
        }
    }
}
