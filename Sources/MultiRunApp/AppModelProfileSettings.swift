import AppKit
import MultiRunCore

enum SettingsOutcome: Equatable {
    case saved, cancelled
    // 原因写在弹窗里，什么都没改。
    case failed(String)
}

extension AppModel {
    func settingsForm(for profile: Profile) -> ProfileSettingsForm {
        ProfileSettingsForm(profile: profile, launcher: profile.launcher ?? settings.launcherApps, docked: isDocked(profile))
    }
    // 菜单和面板里的"分身设置…"。最后才收起面板：面板一收起，等着安装的更新可能抢在窗口打开之前重启。
    func editSettings(_ profile: Profile, closingPanel close: () -> Void) {
        page = .accounts(profile.client)
        showWindow()
        sheet = .profileSettings(profile.id)
        close()
    }

    func saveSettings(_ form: ProfileSettingsForm) -> SettingsOutcome {
        beginOperation()
        let changes = form.changes(launcherDefault: settings.launcherApps)
        let profile: Profile
        var newGroup: String?
        do {
            try controller.refresh()
            guard let current = profiles.first(where: { $0.id == form.id }) else { throw MultiRunError(L("分身已不在列表中，请刷新后重试。", "This profile is no longer in the list. Refresh and try again.")) }
            profile = current
            try store.validate(changes, to: profile)
            if form.groupChanged && form.values.group == .new {
                let name = form.groupName.trimmingCharacters(in: .whitespacesAndNewlines)
                try store.validateNewGroup(ProfileGroup(client: profile.client, name: name))
                newGroup = name
            }
        } catch { return .failed(error.localizedDescription) }
        let running = state(profile) == .running || state(profile) == .stopping
        if form.groupChanged && running && !confirmGroupChange(profile) { return .cancelled }
        do {
            if changes != ProfileChanges() { try store.apply(changes, to: profile) }
            try controller.refresh()
        } catch { return .failed(error.localizedDescription) }
        let updated = profiles.first { $0.id == profile.id } ?? profile
        synchronizeLaunchers(userInitiated: true)
        if form.values.docked != form.original.docked {
            do {
                if form.values.docked { try accountLaunchers.addToDock(updated) }
                else { try accountLaunchers.removeFromDock(updated) }
                objectWillChange.send()
            } catch { report(error.localizedDescription) }
        }
        if form.groupChanged { changeGroup(updated, to: form.values.group.reference, newGroup: newGroup, seed: form.seed, quit: running) }
        return .saved
    }

    private func confirmGroupChange(_ profile: Profile) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("更改“\(profile.name)”的分组？", "Change the group of “\(profile.name)”?")
        alert.informativeText = L("需要先退出这个分身，再更改共享设置；完成后会重新打开。请先关闭使用它的终端。", "Quit this profile before changing its shared settings. It reopens afterward. Close any Terminal windows that use it first.")
        alert.addButton(withTitle: L("退出并更改", "Quit and Change")); alert.addButton(withTitle: L("取消", "Cancel"))
        return present(alert) == .alertFirstButtonReturn
    }
    // 在后台做，进度看列表里那一行，出错用提示行说明。
    private func changeGroup(_ profile: Profile, to reference: GroupReference?, newGroup: String?, seed: ProfileSettingsForm.Seed, quit: Bool) {
        accountTask { [self] in
            if let newGroup {
                let initial: GroupSeed = seed == .empty ? .empty : seed == .defaultAccount ? .defaultAccount : .profile(profile)
                try await createGroup(for: profile, name: newGroup, seed: initial, quit: quit)
            } else {
                let messages = try await controller.changeGroup(profile, to: reference, quit: quit)
                if !messages.isEmpty { report(messages.joined(separator: "\n")) }
            }
            synchronizeLaunchers(userInitiated: true)
        }
    }
}
