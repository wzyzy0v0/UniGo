import SwiftUI
import UIKit

/// 底部 Tab：首页 / 课表 / 热水 / 我的。
///
/// 直接用系统原生 TabView，iOS 26 上自动获得悬浮胶囊式
/// Liquid Glass Tab 栏，不自绘导航栏。
struct RootTabView: View {
    @State private var showNotice = !AppNotice.hasConsented
    @State private var selectedTab = 0
    @ObservedObject private var quzhi = QuzhiService.shared
    @Environment(\.scenePhase) private var scenePhase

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
                toggleWaterDirectly()
            }
        }
        // 控制中心/小组件拉起：冷启动时 didBecomeActive 可能早于
        // 视图订阅，故出现与回前台时都补消费一次标记。
        .onAppear { consumeWaterControlRequest() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                consumeWaterControlRequest()
                let courses = (ScheduleCache.load()?.courses ?? [])
                    + ManualCourseStore.load()
                CourseLiveActivityManager.shared.refresh(courses: courses)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            consumeWaterControlRequest()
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

    private func consumeWaterControlRequest() {
        if WaterControlRequest.consume() {
            toggleWaterDirectly()
        }
    }

    /// 控制中心/小组件/深链开水：不二次确认，直接执行。
    private func toggleWaterDirectly() {
        selectedTab = 2
        Task { @MainActor in
            guard quzhi.isLoggedIn, !quzhi.isBusy else { return }
            if quzhi.isWaterRunning {
                _ = try? await quzhi.stopWater()
            } else if let device = quzhi.devices.first {
                try? await quzhi.startWater(device: device)
            }
        }
    }
}
