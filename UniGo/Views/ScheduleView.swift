import SwiftUI

/// 课表：数据来自信息门户/教务（混合登录，官方 CAS 页登录后复用会话）。
/// 待接接口，当前为占位。
struct ScheduleView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "暂无课表",
                systemImage: "calendar.badge.exclamationmark",
                description: Text("登录信息门户后同步课表")
            )
            .navigationTitle("课表")
        }
    }
}
