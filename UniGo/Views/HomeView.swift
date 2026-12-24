import SwiftUI
import UIKit

/// 首页：今日课程、热水一键跳转、校园码一键跳转。
struct HomeView: View {
    @ObservedObject private var quzhi = QuzhiService.shared
    @State private var snapshot = WidgetSharedStore.read()
    @State private var showingManualOpenHint = false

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
                    NavigationLink {
                        WaterView()
                    } label: {
                        if quzhi.isLoggedIn {
                            LabeledContent(
                                "宿舍热水",
                                value: quzhi.isWaterRunning
                                    ? "用水进行中"
                                    : (quzhi.balanceYuan.map { String(format: "¥%.2f", $0) } ?? "—")
                            )
                        } else {
                            Label("宿舍热水", systemImage: "drop")
                        }
                    }
                }
                Section("校园卡") {
                    if EcardTokenStore.hasValidToken {
                        NavigationLink {
                            EcardView()
                        } label: {
                            Label("校园码", systemImage: "qrcode")
                        }
                    } else {
                        Button {
                            showingManualOpenHint = true
                        } label: {
                            Label("校园码", systemImage: "qrcode")
                        }
                    }
                    NavigationLink {
                        EcardView()
                    } label: {
                        Label("科港 ecard", systemImage: "creditcard")
                    }
                }
            }
            .navigationTitle("UniGo")
            .refreshable {
                if quzhi.isLoggedIn { await quzhi.refreshAll() }
                snapshot = WidgetSharedStore.read()
            }
            .onAppear { snapshot = WidgetSharedStore.read() }
            .alert("打开校园码", isPresented: $showingManualOpenHint) {
                Button("复制链接并打开微信") {
                    EcardMiniProgram.openViaClipboard { _ in }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(EcardMiniProgram.guideText)
            }
        }
    }
}
