import SwiftUI

/// 底部 Tab：首页 / 课表 / 热水 / 我的。
///
/// 直接用系统原生 TabView，iOS 26 上自动获得悬浮胶囊式
/// Liquid Glass Tab 栏，不自绘导航栏。
struct RootTabView: View {
    var body: some View {
        TabView {
            Tab("首页", systemImage: "house") {
                HomeView()
            }
            Tab("课表", systemImage: "calendar") {
                ScheduleView()
            }
            Tab("热水", systemImage: "drop.fill") {
                NavigationStack {
                    WaterView()
                }
            }
            Tab("我的", systemImage: "person.crop.circle") {
                ProfileView()
            }
        }
        // Home Indicator 闲置自动隐藏，上滑手势时再出现。
        .persistentSystemOverlays(.hidden)
    }
}
