import SwiftUI

/// 使用声明页：首次启动勾选同意后进入；我的页可重看同一文本。
struct AppNoticeView: View {
    /// 是否要求勾选同意（首次启动为 true，重看为 false）。
    var requiresConsent = false
    var onAgree: (() -> Void)?

    @State private var checked = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(AppNotice.paragraphs, id: \.self) { paragraph in
                        Text(paragraph)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                    if requiresConsent {
                        Button {
                            checked.toggle()
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(checked ? Color.accentColor : .secondary)
                                Text("我已阅读并同意上述声明")
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(checked ? [.isSelected] : [])
                    }
                }
                .padding()
            }
            .navigationTitle(AppNotice.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if requiresConsent {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("同意并进入") {
                            AppNotice.recordConsent()
                            onAgree?()
                        }
                        .disabled(!checked)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(requiresConsent)
    }
}
