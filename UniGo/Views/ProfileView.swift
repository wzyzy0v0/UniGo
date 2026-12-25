import SwiftUI
import UserNotifications

/// 我的：三个账号体系分别登录（门户 / 趣智 / 科港 ecard）与设置。
/// 凭证只进 Keychain，门户不存密码。
struct ProfileView: View {
    @ObservedObject private var quzhi = QuzhiService.shared
    @State private var ecardHasToken = EcardTokenStore.hasValidToken
    @State private var showPortalLogin = false
    @State private var showNotice = false
    @State private var showClearConfirm = false
    @State private var notificationStatus = "未设置"

    var body: some View {
        NavigationStack {
            List {
                Section("账号") {
                    Button {
                        showPortalLogin = true
                    } label: {
                        LabeledContent {
                            Text("官方页登录").foregroundStyle(.secondary)
                        } label: {
                            Label("信息门户", systemImage: "building.columns")
                        }
                    }
                    // 热水与校园卡的功能入口只在「生活」页，这里只显示账号状态。
                    LabeledContent {
                        Text(quzhi.isLoggedIn ? quzhi.maskedTelephone : "未登录")
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("趣智校园", systemImage: "drop")
                    }
                    LabeledContent {
                        Text(ecardHasToken ? "令牌有效" : "未导入")
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("科港 ecard", systemImage: "creditcard")
                    }
                }
                Section("设置") {
                    Button {
                        Task { await requestNotifications() }
                    } label: {
                        LabeledContent {
                            Text(notificationStatus).foregroundStyle(.secondary)
                        } label: {
                            Label("通知", systemImage: "bell")
                        }
                    }
                    LabeledContent {
                        Text("0.2.0").foregroundStyle(.secondary)
                    } label: {
                        Label("关于 UniGo", systemImage: "info.circle")
                    }
                }
                Section("声明与数据") {
                    Button {
                        showNotice = true
                    } label: {
                        Label("使用声明", systemImage: "doc.text")
                    }
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清除本地数据", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("我的")
            .onAppear {
                ecardHasToken = EcardTokenStore.hasValidToken
                Task { await refreshNotificationStatus() }
            }
            .sheet(isPresented: $showPortalLogin) {
                PortalLoginView(onSuccess: { showPortalLogin = false },
                                onCancel: { showPortalLogin = false })
            }
            .sheet(isPresented: $showNotice) {
                AppNoticeView()
            }
            .confirmationDialog(
                "清除本地数据？",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("清除全部本地数据", role: .destructive) {
                    Task {
                        await AppNotice.clearLocalData()
                        ecardHasToken = false
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本机保存的账号凭证、课表缓存与网页登录态，三个账号需重新登录。")
            }
        }
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notificationStatus = "已开启"
        case .denied: notificationStatus = "已关闭"
        default: notificationStatus = "未设置"
        }
    }

    private func requestNotifications() async {
        _ = try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])
        await refreshNotificationStatus()
    }
}
