import SwiftUI

/// 我的：三个账号体系分别登录（门户 / 趣智 / 科港 ecard）与设置。
/// 凭证只进 Keychain，门户不存密码。当前为占位。
struct ProfileView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("账号") {
                    Label("信息门户", systemImage: "building.columns")
                    Label("趣智校园", systemImage: "drop")
                    Label("科港 ecard", systemImage: "creditcard")
                }
                Section("设置") {
                    Label("通知", systemImage: "bell")
                    Label("关于 UniGo", systemImage: "info.circle")
                }
            }
            .navigationTitle("我的")
        }
    }
}
