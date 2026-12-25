import SwiftUI
import UIKit

/// 底部 Tab：首页 / 课表 / 热水 / 我的。
///
/// 直接用系统原生 TabView，iOS 26 上自动获得悬浮胶囊式
/// Liquid Glass Tab 栏，不自绘导航栏。
struct RootTabView: View {
    @State private var showNotice = !AppNotice.hasConsented
    @State private var selectedTab = 0
    @State private var showWaterConfirm = false
    @ObservedObject private var quzhi = QuzhiService.shared

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("首页", systemImage: "house", value: 0) {
                HomeView()
            }
            Tab("课表", systemImage: "calendar", value: 1) {
                ScheduleView()
            }
            Tab("热水", systemImage: "drop.fill", value: 2) {
                NavigationStack {
                    WaterView()
                }
            }
            Tab("我的", systemImage: "person.crop.circle", value: 3) {
                ProfileView()
            }
        }
        .onOpenURL { url in
            if url.scheme == "unigo", url.host == "water" {
                selectedTab = 2
                showWaterConfirm = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if WaterControlRequest.consume() {
                selectedTab = 2
                showWaterConfirm = true
            }
        }
        .alert(quzhi.isWaterRunning ? "关闭热水？" : "开启热水？", isPresented: $showWaterConfirm) {
            Button("取消", role: .cancel) {}
            Button(quzhi.isWaterRunning ? "关水" : "开水") {
                Task { @MainActor in
                    guard quzhi.isLoggedIn else { return }
                    if quzhi.isWaterRunning {
                        _ = try? await quzhi.stopWater()
                    } else if let device = quzhi.devices.first {
                        try? await quzhi.startWater(device: device)
                    }
                }
            }
        } message: {
            Text(quzhi.isLoggedIn ? "在热水页确认后执行。" : "请先登录趣智校园。")
        }
        // Home Indicator 闲置自动隐藏，上滑手势时再出现。
        .persistentSystemOverlays(.hidden)
        // 首次启动告知：勾选同意后进入。
        .sheet(isPresented: $showNotice) {
            AppNoticeView(requiresConsent: true) {
                showNotice = false
            }
        }
    }
}
