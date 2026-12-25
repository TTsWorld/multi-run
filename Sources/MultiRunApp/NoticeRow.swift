// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import SwiftUI
import MultiRunCore

// 面板和窗口里的同一条提示。
struct NoticeRow: View {
    let text: String
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).help(text).textSelection(.enabled)
            if text == model.signInNotice && model.signIn.isActive {
                Button(L("完成", "Done")) { model.signIn.finish() }.controlSize(.small).accessibilityLabel(L("完成登录", "Finish signing in"))
            }
            Button { model.dismissNotice(text) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help(L("关闭提示", "Dismiss message")).accessibilityLabel(L("关闭提示", "Dismiss message"))
        }
    }
}
