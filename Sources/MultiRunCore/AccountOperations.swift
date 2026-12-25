import Foundation
import Darwin

public enum GroupSeed: Sendable { case empty, defaultAccount, profile(Profile) }
public struct AccountCopyResult: Sendable {
    public let profile: Profile
    public let notices: [String]
}
public final class AccountOperations: @unchecked Sendable {
    public let store: ProfileStore
    let openFiles: any OpenFilesInspecting
    let links: SharedLinks
    let tree: CloneTree
    let copier: ProfileCopier

    public init(store: ProfileStore, openFiles: any OpenFilesInspecting = OpenFiles(), links: SharedLinks = SharedLinks(),
                tree: CloneTree = CloneTree()) {
        self.store = store; self.openFiles = openFiles; self.links = links; self.tree = tree
        copier = ProfileCopier(tree: tree, openFiles: openFiles)
        store.directoryIsInUse = { directory in
            try openFiles.requireUnused(directory)
            return false
        }
        store.leaveGroup = { [weak self] profile in
            guard let self else { return }
            var own = profile; own.group = nil
            _ = try self.reconcile(own)
        }
    }
    public func requireUnused(_ profile: Profile) throws {
        let directories = profile.origin == .system ? store.actualDirectories(for: profile) : store.ownDirectories(for: profile)
        let urls = profile.origin == .managed ? [store.managedRoot(for: profile)] : [directories.data, directories.home].compactMap { $0 }
        for url in urls {
            try openFiles.requireUnused(url)
        }
    }
    func selectedGroup(_ profile: Profile, in groups: [ProfileGroup]) throws -> ProfileGroup? {
        guard case .group(let id) = profile.group else { return nil }
        guard let group = groups.first(where: { $0.id == id && $0.client == profile.client }) else { throw MultiRunError(L("分身的分组已经不存在，请重新选择分组。", "The profile’s group no longer exists. Choose a group again.")) }
        try validateGroup(group)
        return group
    }
    public func reconcile(_ profile: Profile) throws -> [String] {
        let groups = try store.loadGroups().filter { $0.client == profile.client }
        let group = try selectedGroup(profile, in: groups)
        guard profile.client == .codex, profile.origin == .managed else { return [] }
        try store.validateOwnership(profile)
        return try links.reconcile(home: store.ownDirectories(for: profile).home!, own: store.managedRoot(for: profile).appendingPathComponent("own"),
                                   sharedHome: group.map { store.groupHome(client: .codex, id: $0.id) }, defaultHome: store.paths.defaultDirectories(for: .codex).home!,
                                   defaultAccount: profile.group == .defaultAccount,
                                   knownGroupHomes: groups.map { store.groupHome(client: .codex, id: $0.id) }).map(\.message)
    }
    public func changeGroup(_ profile: Profile, to reference: GroupReference?) throws -> [String] {
        guard profile.origin != .system, !(profile.client == .codex && profile.origin == .imported) else {
            throw MultiRunError(L("默认的和导入的 Codex 分身不能加入分组。", "The default and imported Codex profiles can’t join a group."))
        }
        try requireUnused(profile)
        var changed = profile; changed.group = reference
        let groups = try store.loadGroups()
        try store.validateGroups(groups, profiles: [changed])
        if case .group(let id) = reference, let group = groups.first(where: { $0.id == id }) { try validateGroup(group) }
        let notices = try reconcile(changed)
        do { try store.setGroup(profile, to: reference) }
        catch { _ = try? reconcile(profile); throw error }
        return notices
    }
    public func proposedDuplicate(_ source: Profile, name: String) throws -> Profile {
        if source.origin == .managed { try store.validateOwnership(source) }
        _ = try selectedGroup(source, in: store.loadGroups())
        var profile = try store.proposedManagedProfile(client: source.client, name: name, in: store.load())
        profile.group = source.group
        return profile
    }
    func duplicate(_ source: Profile, as profile: Profile, withHistory: Bool) throws -> AccountCopyResult {
        try FileSafety.privateDirectory(store.paths.profiles)
        let own = source.origin == .system ? store.actualDirectories(for: source) : store.ownDirectories(for: source)
        let groupHomes = try store.loadGroups().filter { $0.client == source.client }.map { store.groupHome(client: $0.client, id: $0.id) }
            + [store.paths.defaultDirectories(for: source.client).home!]
        let input = ProfileCopySource(client: source.client, data: own.data, home: own.home, grouped: source.group != nil,
                                      own: source.origin == .managed ? store.managedRoot(for: source).appendingPathComponent("own") : nil,
                                      groupHomes: groupHomes,
                                      defaultClaudeJSON: source.origin == .system && source.client == .claude ? store.paths.userHome.appendingPathComponent(".claude.json") : nil)
        let target = try copier.copy(input, to: store.paths.profiles, folderName: profile.folder!, withHistory: withHistory) { partial in
            try FileSafety.atomicWrite(JSONEncoder().encode(self.store.owner(for: profile)), to: partial.appendingPathComponent("owner.json"))
        }
        do {
            let notices = try reconcile(profile)
            try store.withLoadedCatalog { catalog in
                _ = try store.validName(profile.name, client: profile.client, in: catalog.profiles)
                guard !catalog.profiles.contains(where: { $0.id == profile.id }) else { throw MultiRunError(L("新分身的 ID 已被占用，请重试。", "The new profile’s ID is already taken. Try again.")) }
                try store.validateGroups(catalog.groups, profiles: [profile])
                try store.save(ProfileStore.Catalog(profiles: catalog.profiles + [profile], groups: catalog.groups))
            }
            return AccountCopyResult(profile: profile, notices: notices)
        } catch {
            if (try? store.validateOwnership(profile)) != nil { try? FileManager.default.removeItem(at: target) }
            throw error
        }
    }
    public func cleanupPartials() throws {
        _ = try store.load()
        guard try FileSafety.exists(store.paths.profiles) else { return }
        _ = try copier.cleanupPartials(in: store.paths.profiles)
    }
}
