import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// 用水实时活动（灵动岛 / 锁屏）主 App 侧管理：start / update / end。
// 属性用 Shared/WaterLiveActivityAttributes（orderId + deviceName + startedAt）。
// pushType: nil 纯本地更新，自签安装可用，无需 APNs 证书。
// 思路借鉴 LinYu iOS（MIT）的 WaterLiveActivityManager。

@MainActor
final class WaterLiveActivityManager {
    static let shared = WaterLiveActivityManager()
    private init() {}

    /// 开始或更新用水活动。后台不能新建活动，此时静默跳过，
    /// 回到前台后由 QuzhiService 再次调用补建。
    func startOrUpdate(order: ActiveWaterOrder) {
        #if canImport(ActivityKit)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = WaterLiveActivityAttributes.ContentState(
            deviceName: order.deviceName, startedAt: order.startedAt)
        let content = ActivityContent(state: state,
                                      staleDate: order.startedAt.addingTimeInterval(4 * 3600))
        let existing = Activity<WaterLiveActivityAttributes>.activities
        if let match = existing.first(where: {
            $0.attributes.orderId == order.orderIdForActivity &&
                ($0.activityState == .active || $0.activityState == .stale)
        }) {
            Task { await match.update(content) }
            return
        }
        for activity in existing {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        do {
            _ = try Activity<WaterLiveActivityAttributes>.request(
                attributes: WaterLiveActivityAttributes(orderId: order.orderIdForActivity),
                content: content,
                pushType: nil)
        } catch {
            QuzhiLog.warn("启动实时活动失败")
        }
        #endif
    }

    func endAll() {
        #if canImport(ActivityKit)
        for activity in Activity<WaterLiveActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
    }
}

extension ActiveWaterOrder {
    /// 活动标识：订单号可能为空（蓝牙通道），退回设备 + 开始时间。
    var orderIdForActivity: String {
        orderNo.isEmpty ? "\(snCode)-\(Int(startedAt.timeIntervalSince1970))" : orderNo
    }
}
