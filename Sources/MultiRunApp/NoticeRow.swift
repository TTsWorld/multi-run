import SwiftUI
import MultiRunCore

struct NoticeRow: View {
    let text: String
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .help(text)
            Button { model.dismissNotice(text) } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .help(L("关闭提示", "Dismiss message"))
                .accessibilityLabel(L("关闭提示", "Dismiss message"))
        }
    }

    init(text: String, model: AppModel) {
        self.text = text
        self.model = model
    }
}
