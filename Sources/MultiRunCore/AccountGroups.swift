import Foundation
import Darwin

extension AccountOperations {
    private struct GroupOwner: Codable, Equatable { let application: String; let groupID: UUID; let client: ClientKind }
    public func groupRoot(_ group: ProfileGroup) -> URL { store.groupHome(client: group.client, id: group.id).deletingLastPathComponent() }
    public func validateGroup(_ group: ProfileGroup) throws {
        let root = groupRoot(group)
        try FileSafety.require(store.paths.profiles, type: S_IFDIR)
        try FileSafety.require(root, type: S_IFDIR)
        try FileSafety.require(root.appendingPathComponent("home"), type: S_IFDIR)
        let file = root.appendingPathComponent("owner.json")
        try FileSafety.require(file, type: S_IFREG)
        let wanted = GroupOwner(application: "MultiRun", groupID: group.id, client: group.client)
        guard (try? JSONDecoder().decode(GroupOwner.self, from: Data(contentsOf: file))) == wanted else {
            throw MultiRunError(L("无法确认分组目录归属：\(file.path)。请恢复归属证明后重试。", "Can’t confirm who owns the group folder: \(file.path). Restore its ownership record and try again."))
        }
    }
    public func createGroup(client: ClientKind, name raw: String, seed: GroupSeed) throws -> ProfileGroup {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        try FileSafety.privateDirectory(store.paths.profiles)
        var group: ProfileGroup
        var root: URL
        repeat {
            group = ProfileGroup(client: client, name: name); root = groupRoot(group)
        } while try FileSafety.exists(root)
        try store.validateNewGroup(group)
        let origin: URL?
        switch seed {
        case .empty: origin = nil
        case .defaultAccount:
            origin = store.paths.defaultDirectories(for: client).home
        case .profile(let source):
            guard source.client == client else { throw MultiRunError(L("分组来源必须属于同一种客户端。", "The group’s source must be the same client.")) }
            try store.validateForLaunch(source)
            _ = try selectedGroup(source, in: store.loadGroups())
            guard let home = store.actualDirectories(for: source).home else {
                throw MultiRunError(L("这个导入的分身没有独立的设置目录，请选择默认账号的设置或空白。", "This imported profile has no settings folder of its own. Start from the default account’s settings or an empty group."))
            }
            origin = home
        }
        guard mkdir(root.path, 0o700) == 0 else { throw MultiRunError(L("无法创建分组目录，请检查目录权限后重试。", "Couldn’t create the group folder. Check the folder permissions and try again.")) }
        do {
            let home = root.appendingPathComponent("home")
            if let origin, try FileSafety.exists(origin) {
                let items: Set<String> = client == .claude ? ["CLAUDE.md", "skills", "plugins", "agents", "commands", "settings.json"] : Set(SharedLinks.items + ["skills"])
                try tree.copy(from: origin, to: home, includingTopLevel: items, excludingPaths: ["skills/.system"])
                if client == .claude {
                    // 只改指向已复制目录的路径；hooks 等没复制的仍要指向来源。
                    let files = ["plugins/known_marketplaces.json", "plugins/installed_plugins.json", "settings.json"]
                    for folder in ["plugins", "skills", "agents", "commands"] {
                        try PathRewriter.rewrite(in: home, files: files, from: origin.appendingPathComponent(folder), to: home.appendingPathComponent(folder))
                    }
                }
            } else { try FileSafety.privateDirectory(home) }
            if client == .codex {
                for item in ["rules", "prompts", "skills"] { try FileSafety.privateDirectory(home.appendingPathComponent(item)) }
            }
            try FileSafety.atomicWrite(JSONEncoder().encode(GroupOwner(application: "MultiRun", groupID: group.id, client: client)), to: root.appendingPathComponent("owner.json"))
            try store.withLoadedCatalog { catalog in
                try store.validateGroups(catalog.groups + [group], profiles: catalog.profiles)
                try store.save(ProfileStore.Catalog(profiles: catalog.profiles, groups: catalog.groups + [group]))
            }
            return group
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    public func deleteGroup(_ group: ProfileGroup) throws {
        let lock = try store.acquireProfileLock(group.id)
        try withExtendedLifetime(lock) {
            let loaded = try store.withLoadedCatalog { $0 }
            guard loaded.groups.contains(where: { $0.id == group.id && $0.client == group.client }) else { throw MultiRunError(L("分组已经不存在，请刷新后重试。", "The group no longer exists. Refresh and try again.")) }
            guard !loaded.profiles.contains(where: { $0.group == .group(group.id) }) else { throw MultiRunError(L("分组仍有成员，请先让所有分身退出分组。", "The group still has members. Remove every profile from the group first.")) }
            try validateGroup(group)
            try openFiles.requireUnused(groupRoot(group))
            try store.withLoadedCatalog { catalog in
                guard catalog.groups.contains(where: { $0.id == group.id && $0.client == group.client }) else { throw MultiRunError(L("分组已经不存在，请刷新后重试。", "The group no longer exists. Refresh and try again.")) }
                guard !catalog.profiles.contains(where: { $0.group == .group(group.id) }) else { throw MultiRunError(L("分组仍有成员，请先让所有分身退出分组。", "The group still has members. Remove every profile from the group first.")) }
                try validateGroup(group)
                let old = groupRoot(group), discarded = try store.trash(old)
                do { try store.save(ProfileStore.Catalog(profiles: catalog.profiles, groups: catalog.groups.filter { $0.id != group.id })) }
                catch { try FileManager.default.moveItem(at: discarded, to: old); throw error }
            }
        }
    }
}
