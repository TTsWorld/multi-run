import AppKit
import Combine
import MultiRunCore

extension AppModel {
    func openAll(_ client: ClientKind) {
        beginOperation()
        accountTask { let errors = await self.controller.openAll(client); if !errors.isEmpty { self.report(errors.joined(separator: "\n")) } }
    }
    func quitAll(_ client: ClientKind) {
        beginOperation()
        accountTask { let errors = await self.controller.quitAll(client); if !errors.isEmpty { self.report(errors.joined(separator: "\n")) } }
    }
    func move(_ profile: Profile, to value: ProfileStore.Move) {
        do { try store.move(profile, to: value); refresh() } catch { report(error.localizedDescription) }
    }
    // 只在同一组里换位置。
    func canMove(_ profile: Profile, up: Bool) -> Bool {
        let same = profiles.filter { $0.client == profile.client && $0.group == profile.group }
        return (up ? same.first : same.last)?.id != profile.id
    }
    // 拖动换位置：告诉数据层"放在哪一个前面"，命令行同时改了列表也不会放错。
    func move(in section: [Profile], from source: IndexSet, to destination: Int) {
        guard let index = source.first, destination != index, destination != index + 1 else { return }
        move(section[index], to: .before(destination < section.count ? section[destination].id : nil))
    }
    @discardableResult
    func copyAlias(_ profile: Profile, terminal: Bool) -> Bool {
        guard let official = locator.find(profile.client) else { return false }
        do {
            let directories = store.directories(for: profile)
            let app = profile.origin == .system ? official.url : RuntimeStore(root: store.paths.runtimes).current(for: profile.id) ?? official.url
            let text = try terminal ? ShellAlias.terminal(profile: profile, directories: directories, application: official.url) : ShellAlias.open(profile: profile, application: app, directories: directories)
            userActions.copy(text)
            return true
        } catch { report(error.localizedDescription); return false }
    }
    func open(_ profile: Profile) {
        beginOperation()
        accountTask { _ = try await self.controller.open(profile) }
    }
    func quit(_ profile: Profile) {
        beginOperation()
        accountTask { try await self.controller.quit(profile) }
    }

    func nextColor(_ client: ClientKind) -> Int { store.nextColor(client: client, in: profiles) }

    func createProfile(_ client: ClientKind, name: String, color: Int? = nil) throws {
        guard available(client) else { throw MultiRunError(L("没有找到 \(ClientSpec(client).applicationName)，请先安装客户端后重试。", "\(ClientSpec(client).applicationName) wasn’t found. Install the client and try again.")) }
        beginOperation()
        _ = try store.create(client: client, name: name, color: color)
        try controller.refresh()
        relay?.profilesDidChange()
    }

    func remove(_ profile: Profile) async {
        beginOperation()
        do {
            try await accountOperation { try await controller.remove(profile); relay?.profilesDidChange() }
            report(L("已从列表移除“\(profile.name)”，数据还留着。要找回，点 ⋯ → 从其他工具导入。", "Removed “\(profile.name)” from the list. Its data is still on this Mac. To get it back, click ⋯ → Import from Other Tools."))
        }
        catch { report(error.localizedDescription) }
    }
    func confirmDelete(_ profile: Profile) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("删除分身“\(profile.name)”？", "Delete the profile “\(profile.name)”?")
        let account = profile.client == .claude ? "Claude" : "ChatGPT"
        alert.informativeText = L("它在本机的登录信息和会话可以移到废纸篓，之后还能恢复；也可以留在原处，以后再导入回来。你的 \(account) 账号不受影响。请先退出它，并关闭用它打开的终端。", "You can move its sign-in and chats on this Mac to the Trash and restore them later, or keep the data and import it again. Your \(account) account isn’t affected. Quit the profile first, and close any Terminal windows opened with it.")
        alert.addButton(withTitle: L("移到废纸篓", "Move to Trash"))
        alert.addButton(withTitle: L("只从列表移除，保留数据", "Remove from List, Keep Data"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        // 三个都不是默认按钮，按回车不会误删；Esc 是取消。
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[2].keyEquivalent = "\u{1b}"
        switch present(alert) {
        case .alertFirstButtonReturn: accountTask { await self.delete(profile) }
        case .alertSecondButtonReturn: accountTask { await self.remove(profile) }
        default: break
        }
    }

    func delete(_ profile: Profile) async {
        beginOperation()
        do {
            try await accountOperation {
                try await controller.delete(profile)
                relay?.profilesDidChange()
            }
        }
        catch { report(error.localizedDescription) }
    }

    // 自建的是它自己的那个目录，默认的和导入的是传给客户端的数据目录。
    func dataFolder(_ profile: Profile) -> URL? {
        profile.origin == .managed ? store.managedRoot(for: profile) : store.actualDirectories(for: profile).data
    }
    func reveal(_ profile: Profile) {
        beginOperation()
        if let url = dataFolder(profile) { userActions.reveal(url) }
    }
    func canOpenTerminal(_ profile: Profile) -> Bool { profile.origin != .imported || profile.importedHome != nil || profile.group != nil }
    func terminal(_ profile: Profile, close: @escaping () -> Void) {
        beginOperation()
        accountTask { [self] in
            if profile.client == .codex {
                let messages = try controller.reconcileForTerminal(profile)
                if !messages.isEmpty { report(messages.joined(separator: "\n")) }
            }
            let url = try TerminalSession.write(profile: profile, store: store, directory: store.paths.support.appendingPathComponent("Terminal"), application: locator.find(profile.client)?.url)
            guard openTerminalScript(url) else { throw MultiRunError(L("无法打开终端脚本，请在访达中检查 .command 文件的默认打开方式。", "Couldn’t open the Terminal script. In Finder, check which app opens .command files.")) }
            close()
        }
    }

}
