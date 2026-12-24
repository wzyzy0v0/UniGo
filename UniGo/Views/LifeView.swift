import SwiftUI

/// 生活：热水（趣智校园，云端 + BLE 双通道）、校园卡（科港 ecard）。
/// 待接接口，当前为占位。开阀涉及真实扣费，接入顺序先只读、后开阀真机验证。
struct LifeView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("热水") {
                    Label("开水 / 关水", systemImage: "drop.fill")
                    Label("余额与账单", systemImage: "list.bullet.rectangle")
                    Label("使用码", systemImage: "number.square")
                }
                Section("校园卡") {
                    Label("余额与账单", systemImage: "creditcard")
                    Label("充值", systemImage: "plus.circle")
                    Label("付款码", systemImage: "qrcode")
                }
            }
            .navigationTitle("生活")
        }
    }
}
