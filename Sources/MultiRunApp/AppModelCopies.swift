import AppKit
import MultiRunCore

extension AppModel {
    @discardableResult
    func duplicate(_ profile: Profile, name: String, quit: Bool, withHistory: Bool) async throws -> AccountCopyResult {
        return try await accountOperation {
            guard copyingProfiles.insert(profile.id).inserted else { throw MultiRunError(L("这个分身正在复制，请等待本次复制完成。", "This profile is already being duplicated. Wait for it to finish.")) }
            beginOperation(); updateNotices()
            defer { copyingProfiles.remove(profile.id); updateNotices() }
            let result = try await controller.duplicate(profile, name: name, quit: quit, withHistory: withHistory)
            synchronizeLaunchers(userInitiated: true)
            let outcome = profile.client == .claude
                ? L("已复制为“\(result.profile.name)”。两边暂时登录着同一个 Claude 账号。", "Duplicated as “\(result.profile.name)”. For now, both are signed in to the same Claude account.")
                : L("已复制为“\(result.profile.name)”。请在新分身里登录，登录信息没有复制。", "Duplicated as “\(result.profile.name)”. Sign-in data wasn’t copied, so you’ll need to sign in to the new profile.")
            report(([outcome] + result.notices).joined(separator: "\n"))
            return result
        }
    }
    func suggestedDuplicateName(_ profile: Profile) -> String {
        ProfileStore.availableName(profile.name + L(" 副本", " Copy"), usedNames: profiles.filter { $0.client == profile.client }.map(\.name))
    }
    func confirmDuplicate(_ profile: Profile) {
        let alert = NSAlert()
        alert.messageText = L("把“\(profile.name)”复制成新分身", "Duplicate “\(profile.name)” as a new profile")
        alert.informativeText = profile.client == .claude
            ? L("会复制登录和本机会话，两边暂时登录着同一个账号。桌面端需先退出；终端中的 Claude Code 可以保持运行。", "Sign-ins and chats on this Mac are copied, so both are signed in to the same account for now. Quit the desktop app first; Claude Code in Terminal can keep running.")
            : L("只复制设置时可以保持客户端和终端运行，不复制登录、记忆和数据库。勾选会话历史后，需要先退出客户端并关闭使用该目录的终端。请在新分身里登录。", "Copying only settings leaves the client and Terminal running, and doesn’t copy sign-ins, memory, or databases. To include chat history, first quit the client and close Terminal windows that use this folder. You’ll need to sign in to the new profile.")
        var controls: [NSView] = []
        let name = NSTextField(string: suggestedDuplicateName(profile)); name.setAccessibilityLabel(L("新分身名称", "New profile name")); name.frame.size = NSSize(width: 280, height: 24)
        controls.append(name)
        let history = NSButton(checkboxWithTitle: L("同时复制会话历史", "Also copy chat history"), target: nil, action: nil); history.state = .off
        if profile.client == .codex {
            history.frame.size = NSSize(width: 280, height: 24); controls.append(history)
            let warning = NSTextField(wrappingLabelWithString: L("旧会话没有账号标记；新分身登录别的账号也会看到。", "Old chats aren’t tied to an account. A new profile signed in to another account can still see them."))
            // 两种语言行数不同，高度按内容算。
            warning.frame.size = NSSize(width: 280, height: warning.sizeThatFits(NSSize(width: 280, height: CGFloat.greatestFiniteMagnitude)).height); controls.append(warning)
        }
        alert.accessoryView = DialogAttachments.vertical(controls, width: 280)
        let running = state(profile) == .running || state(profile) == .stopping
        alert.addButton(withTitle: running && profile.client == .claude ? L("退出并复制", "Quit and Duplicate") : L("复制", "Duplicate")); alert.addButton(withTitle: L("取消", "Cancel"))
        let options = CopyDialogOptions(alert: alert, isRunning: running)
        if profile.client == .codex { history.target = options; history.action = #selector(CopyDialogOptions.changed(_:)) }
        guard withExtendedLifetime(options, { present(alert) }) == .alertFirstButtonReturn else { return }
        accountTask { [self] in
            try await duplicate(profile, name: name.stringValue, quit: running && (profile.client == .claude || history.state == .on), withHistory: profile.client == .codex && history.state == .on)
        }
    }
}
