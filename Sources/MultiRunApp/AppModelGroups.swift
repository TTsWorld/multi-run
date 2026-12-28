import AppKit
import MultiRunCore

struct ProfileRun: Identifiable {
    let id: GroupReference?
    let title: String?
    var profiles: [Profile]
}

extension AppModel {
    func groupTitle(_ reference: GroupReference?) -> String {
        switch reference {
        case nil: return L("未分组", "No Group")
        case .defaultAccount: return L("默认账号", "Default account")
        case .group(let id): return groups.first { $0.id == id }?.name ?? L("分组", "Group")
        }
    }
    // 没分组的在最上面，不写标题。窗口里空的自建分组也占一段。
    func profileRuns(_ client: ClientKind, includingEmpty: Bool = false) -> [ProfileRun] {
        let own = groups.filter { $0.client == client }.map { GroupReference.group($0.id) }
        return ([nil, .defaultAccount] + own).compactMap { reference in
            let members = profiles.filter { $0.client == client && $0.group == reference }
            guard !members.isEmpty || includingEmpty && own.contains(where: { $0 == reference }) else { return nil }
            return ProfileRun(id: reference, title: reference.map(groupTitle), profiles: members)
        }
    }
    @discardableResult
    func createGroup(for profile: Profile, name: String, seed: GroupSeed, quit: Bool) async throws -> ProfileGroup {
        return try await accountOperation {
            let group = try await createGroup(profile.client, name: name, seed: seed)
            do {
                let messages = try await controller.changeGroup(profile, to: .group(group.id), quit: quit)
                if !messages.isEmpty { report(messages.joined(separator: "\n")) }
            } catch { throw MultiRunError(L("分组“\(group.name)”已创建，但这个分身未能加入：\(error.localizedDescription)", "The group “\(group.name)” was created, but this profile couldn’t join it: \(error.localizedDescription)")) }
            return group
        }
    }
    func createGroup(_ client: ClientKind, name: String, seed: GroupSeed) async throws -> ProfileGroup {
        try await accountOperation { try await controller.createGroup(client: client, name: name, seed: seed) }
    }
    func deleteGroup(_ group: ProfileGroup) async throws {
        try await accountOperation {
            let accounts = controller.accounts
            try await Task.detached(priority: .utility) { try accounts.deleteGroup(group) }.value
            try controller.refresh()
        }
    }
    func confirmDeleteGroup(_ group: ProfileGroup) {
        let alert = NSAlert()
        alert.messageText = L("删除空分组“\(group.name)”？", "Delete the empty group “\(group.name)”?")
        alert.informativeText = group.client == .claude
            ? L("共用的设置、Claude Code 会话历史和记忆会移到废纸篓，清空之前可以恢复。", "Its shared settings, Claude Code session history, and memory will be moved to the Trash. You can restore them until you empty it.")
            : L("共用的设置和技能会移到废纸篓，清空之前可以恢复。", "Its shared settings and skills will be moved to the Trash. You can restore them until you empty it.")
        alert.addButton(withTitle: L("移到废纸篓", "Move to Trash")); alert.addButton(withTitle: L("取消", "Cancel"))
        guard present(alert) == .alertFirstButtonReturn else { return }
        accountTask { try await self.deleteGroup(group) }
    }
}
