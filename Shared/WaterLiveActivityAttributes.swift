import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// 用水实时活动（灵动岛 / 锁屏）的属性与状态。
/// 思路借鉴 LinYu iOS（MIT）的 WaterLiveActivityAttributes。
struct WaterLiveActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 设备名称（展示用）
        var deviceName: String
        /// 开始用水时间
        var startedAt: Date
    }

    /// 订单标识（非敏感，仅用于区分活动）
    var orderId: String
}
#endif
