import SwiftUI
import UIKit

/// UniGo —— 江苏科技大学张家港校区校园整合 App（非官方）。
///
/// 首版模块：热水（趣智校园）+ 课表（信息门户）+ 校园卡（科港 ecard）。
/// 最低 iOS 26，界面遵循 Apple HIG：Liquid Glass 只用于导航/控制层，
/// 内容层用系统标准材质；配色用系统语义色 + systemBlue tint。
@main
struct UniGoApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
                .tint(.blue)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    Task { @MainActor in
                        guard WaterControlRequest.consume() else { return }
                        let service = QuzhiService.shared
                        guard service.isLoggedIn else { return }
                        if service.isWaterRunning {
                            _ = try? await service.stopWater()
                        } else if let device = service.devices.first {
                            try? await service.startWater(device: device)
                        }
                    }
                }
        }
    }
}
