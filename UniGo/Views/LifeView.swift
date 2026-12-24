import SwiftUI

/// 生活：热水（趣智校园，云端 + BLE 双通道）、校园卡（科港 ecard）。
struct LifeView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("热水") {
                    NavigationLink {
                        WaterView()
                    } label: {
                        Label("宿舍热水", systemImage: "drop.fill")
                    }
                }
                Section("校园卡") {
                    NavigationLink {
                        EcardView()
                    } label: {
                        Label("科港 ecard", systemImage: "creditcard")
                    }
                }
            }
            .navigationTitle("生活")
        }
    }
}
