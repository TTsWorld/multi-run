import SwiftUI
import MultiRunCore

struct AboutPage: View {
    let version: String
    let openRepository: () -> Void
    let openLicense: () -> Void

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityLabel(L("Multi-run 图标", "Multi-run icon"))
                    Text("Multi-run").font(.title2.bold())
                    Text(L("版本 \(version)", "Version \(version)")).foregroundStyle(.secondary).textSelection(.enabled)
                    Text(L("同一个应用，开多个分身，各登各的账号。", "Run several profiles of the same app, each with its own account."))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            Section {
                LabeledContent(L("支持的应用", "Supported apps"), value: ClientKind.allCases.map { ClientSpec($0).title }.joined(separator: L("、", ", ")))
                LabeledContent("GitHub") {
                    Button("TTsWorld/multi-run", action: openRepository).buttonStyle(.link)
                }
                LabeledContent {
                    Button(L("查看许可", "View License"), action: openLicense)
                } label: {
                    Text(L("第三方声明", "Third-party notices"))
                    Text(L("MultiClaude（Apache-2.0）", "MultiClaude (Apache-2.0)"))
                }
            }
        }
        .formStyle(.grouped)
    }
}
