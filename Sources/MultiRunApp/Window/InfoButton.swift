import SwiftUI
import MultiRunCore

// ⓘ 图标：悬停看说明，点一下用气泡显示同样的内容，免得点了没反应。
struct InfoButton: View {
    let text: String
    let label: String
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { Image(systemName: "info.circle") }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .help(text)
            .accessibilityLabel(label)
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                // 气泡沿用所在位置的字体和行数限制（列表的段标题只给一行），这里要改回正文。
                Text(text).font(.body).foregroundStyle(.primary).lineSpacing(3).lineLimit(nil)
                    .frame(width: 340, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            }
    }

    static func group(_ client: ClientKind) -> InfoButton {
        let lines: [String]
        switch client {
        case .claude:
            lines = [L("共用：CLAUDE.md、记忆、skills、插件和设置，Claude Code 的会话历史，终端里 Claude Code 的登录。", "Shared: CLAUDE.md, memory, skills, plugins, and settings, Claude Code session history, and the Claude Code sign-in in Terminal."),
                     L("仍然分开：桌面端的登录和聊天。", "Still separate: desktop sign-ins and chats.")]
        case .codex:
            lines = [L("共用：AGENTS.md、规则、prompts，自己装的技能。", "Shared: AGENTS.md, rules, prompts, and skills you installed."),
                     L("仍然分开：登录、会话、记忆、config.toml、插件。", "Still separate: sign-ins, chats, memory, config.toml, and plugins.")]
        }
        return InfoButton(text: (lines + [L("退出分组就恢复自己原来的。", "Leaving the group brings back your own.")]).joined(separator: "\n"),
                          label: L("分组说明", "About groups"))
    }
}
