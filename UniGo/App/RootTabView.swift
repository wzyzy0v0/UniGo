import SwiftUI

/// 底部 Tab：首页 / 课表 / 生活 / 我的。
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
            Tab("生活", systemImage: "cup.and.saucer") {
                LifeView()
            }
            Tab("我的", systemImage: "person.crop.circle") {
                ProfileView()
            }
        }
    }
}
