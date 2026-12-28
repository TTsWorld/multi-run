import Foundation
import Darwin

public final class ProfileStore {
    public let paths: MultiRunPaths
    let makeID: () -> UUID
    private let writeCatalog: (Data, URL) throws -> Void
    private let fm = FileManager.default
    private let trashSystem: any TrashSystem
    public var directoryIsInUse: (URL) throws -> Bool
    public var leaveGroup: ((Profile) throws -> Void)?

    struct Catalog: Codable {
        let version: Int
        var profiles: [Profile]
        var groups: [ProfileGroup]
        init(profiles: [Profile], groups: [ProfileGroup] = []) { version = 1; self.profiles = profiles; self.groups = groups }
        private enum CodingKeys: String, CodingKey { case version, profiles, groups }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            profiles = try c.decode([Profile].self, forKey: .profiles)
            groups = try c.decodeIfPresent([ProfileGroup].self, forKey: .groups) ?? []
        }
    }
    private struct Removed: Codable { let name: String; let color: Int }
    struct Owner: Codable, Equatable {
        let application: String
        let profileID: UUID
        let client: ClientKind
    }

    public init(paths: MultiRunPaths = MultiRunPaths(), makeID: @escaping () -> UUID = UUID.init,
                writeCatalog: ((Data, URL) throws -> Void)? = nil,
                directoryIsInUse: ((URL) throws -> Bool)? = nil, trash: (any TrashSystem)? = nil) {
        self.paths = paths
        self.directoryIsInUse = directoryIsInUse ?? { directory in
            try OpenFiles().requireUnused(directory)
            return false
        }
        trashSystem = trash ?? (paths.isIsolated
            ? RecordingTrash(directory: paths.isolatedRoot!.appendingPathComponent("Trash"), recorder: SystemCallRecorder(file: paths.systemCalls))
            : SystemTrash())
        self.makeID = makeID
        self.writeCatalog = writeCatalog ?? { try FileSafety.atomicWrite($0, to: $1) }
    }

    public func load() throws -> [Profile] { try withLoadedProfiles { $0 } }
    // 显示顺序的列表。
    public func listed() throws -> [Profile] { try withLoadedCatalog { Profile.panelOrder($0.profiles, groups: $0.groups) } }
    public func loadGroups() throws -> [ProfileGroup] { try withLoadedCatalog { $0.groups } }

    // 每次在同一把文件锁内重读列表，不能用某个窗口缓存的列表覆盖其他进程的修改。
    func withLoadedProfiles<T>(_ operation: ([Profile]) throws -> T) throws -> T {
        try withLoadedCatalog { try operation($0.profiles) }
    }

    func withLoadedCatalog<T>(_ operation: (Catalog) throws -> T) throws -> T {
        if try FileSafety.exists(paths.support) {
            try FileSafety.require(paths.support, type: S_IFDIR)
            // 已损坏的列表连锁文件、目录权限都不再改；加锁后仍要重读，防止并发覆盖。
            _ = try read()
        }
        try FileSafety.privateDirectory(paths.support)
        let lock = try FileLock(url: paths.support.appendingPathComponent("profiles.lock"), wait: true)
        return try withExtendedLifetime(lock) { try operation(read()) }
    }

    private func read() throws -> Catalog {
        do {
            guard try FileSafety.exists(paths.catalog) else { return Catalog(profiles: ClientKind.allCases.map(Profile.system)) }
            try FileSafety.require(paths.catalog, type: S_IFREG)
            let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: paths.catalog))
            guard catalog.version == 1 else { throw MultiRunError(L("版本不支持", "Unsupported version")) }
            var profiles = catalog.profiles
            for client in ClientKind.allCases where !profiles.contains(where: { $0.id == Profile.system(client).id }) {
                let index = profiles.firstIndex { $0.client == client } ?? profiles.endIndex
                profiles.insert(.system(client), at: index)
            }
            try validateGroups(catalog.groups, profiles: profiles)
            guard Set(profiles.map(\.id)).count == profiles.count else { throw MultiRunError(L("ID 重复", "Duplicate ID")) }
            for profile in profiles {
                guard (0..<8).contains(profile.color),
                      !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      (profile.origin == .system || !ClientKind.allCases.contains(where: { Profile.system($0).id == profile.id })) else {
                    throw MultiRunError(L("分身内容不正确", "Invalid profile entry"))
                }
                switch profile.origin {
                case .managed:
                    guard profile.folder == Profile.folderName(client: profile.client, id: profile.id),
                          profile.importedData == nil, profile.importedHome == nil else { throw MultiRunError(L("目录不正确", "Invalid folder")) }
                case .imported:
                    guard profile.folder == nil, let data = profile.importedData, data.hasPrefix("/"),
                          profile.importedHome == nil || profile.importedHome!.hasPrefix("/") else { throw MultiRunError(L("导入路径不正确", "Invalid import path")) }
                case .system:
                    guard profile.id == Profile.system(profile.client).id, profile.folder == nil,
                          profile.importedData == nil, profile.importedHome == nil, profile.group == nil else {
                        throw MultiRunError(L("默认的那一项内容不正确", "Invalid default entry"))
                    }
                }
                // "默认账号"现在只在输入时拦：读列表时拒绝会让以前起过这个名字的整份列表打不开。
                guard profile.origin == .system || !Profile.isDefaultName(profile.name) else { throw MultiRunError(L("分身内容不正确", "Invalid profile entry")) }
                _ = try validName(profile.name, client: profile.client, in: profiles.filter { $0.id != profile.id }, allowReserved: true)
            }
            guard Set(profiles.compactMap(\.folder)).count == profiles.filter({ $0.origin == .managed }).count else {
                throw MultiRunError(L("目录重复", "Duplicate folder"))
            }
            return Catalog(profiles: profiles, groups: catalog.groups)
        } catch {
            throw MultiRunError(L("分身列表无法读取：\(paths.catalog.path)。已停止写入和清理，请恢复有效的列表后重试；原文件未被覆盖。", "Can’t read the profile list: \(paths.catalog.path). Nothing was written or cleaned up, and the original file is unchanged. Restore a valid list and try again."))
        }
    }

    func save(_ profiles: [Profile]) throws {
        try save(Catalog(profiles: profiles, groups: read().groups))
    }

    func save(_ catalog: Catalog) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writeCatalog(encoder.encode(catalog), paths.catalog)
    }

    func validName(_ raw: String, client: ClientKind, in profiles: [Profile], allowReserved: Bool = false) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MultiRunError(L("分身名称不能为空，请填写名称。", "The profile name is empty. Enter a name.")) }
        guard allowReserved || !Profile.isReservedName(name),
              !profiles.contains(where: { $0.client == client && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MultiRunError(L("\(ClientSpec(client).title) 已经有同名分身，请换一个名称。", "\(ClientSpec(client).title) already has a profile with this name. Choose another name."))
        }
        return name
    }

    public func nextColor(client: ClientKind, in profiles: [Profile]) -> Int {
        let used = Set(profiles.filter { $0.client == client }.map(\.color))
        return (0..<8).first { !used.contains($0) } ?? 0
    }

    public static func availableName(_ raw: String, usedNames: [String]) -> String {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = base
        var number = 2
        while Profile.isReservedName(name)
                || usedNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    @discardableResult
    public func create(client: ClientKind, name raw: String, color: Int? = nil) throws -> Profile {
        try withLoadedProfiles { profiles in
            let name = try validName(raw, client: client, in: profiles)
            if let color, !(0..<8).contains(color) { throw MultiRunError(L("颜色无效，请从调色板中重新选择。", "That color isn’t valid. Choose one from the palette.")) }
            try FileSafety.privateDirectory(paths.profiles)
            var profile: Profile
            var root: URL
            while true {
                profile = try proposedManagedProfile(client: client, name: name, in: profiles)
                if let color { profile.color = color }
                root = managedRoot(for: profile)
                if mkdir(root.path, 0o700) == 0 { break }
                if errno == EEXIST { continue }
                throw MultiRunError(L("无法创建分身目录：\(root.path)。请检查权限和磁盘空间。", "Couldn’t create the profile folder: \(root.path). Check its permissions and your disk space, then try again."))
            }
            do {
                try FileSafety.privateDirectory(root)
                try FileSafety.privateDirectory(root.appendingPathComponent("data"))
                try FileSafety.privateDirectory(root.appendingPathComponent("home"))
                try FileSafety.atomicWrite(JSONEncoder().encode(owner(for: profile)), to: root.appendingPathComponent("owner.json"))
                try save(profiles + [profile])
                return profile
            } catch {
                try? fm.removeItem(at: root)
                throw error
            }
        }
    }

    func proposedManagedProfile(client: ClientKind, name: String, in profiles: [Profile]) throws -> Profile {
        let name = try validName(name, client: client, in: profiles)
        while true {
            let id = makeID()
            let profile = Profile(id: id, client: client, origin: .managed, name: name,
                                  color: nextColor(client: client, in: profiles), folder: Profile.folderName(client: client, id: id))
            if profiles.contains(where: { $0.id == id }) || ClientKind.allCases.contains(where: { Profile.system($0).id == id }) { continue }
            if try FileSafety.exists(managedRoot(for: profile)) { continue }
            let home = FileSafety.realPath(paths.profiles) + "/" + profile.folder! + "/home"
            guard client != .codex || home.utf8.count <= 60 else {
                throw MultiRunError(L("Codex 的 home 真实路径超过 60 字节：\(home)。请把分身的根目录放到更短的路径后重试。", "The real path of this Codex home is longer than 60 bytes: \(home). Move the profiles folder to a shorter path and try again."))
            }
            return profile
        }
    }
    public func trash(_ url: URL) throws -> URL { try trashSystem.moveToTrash(url) }

    @discardableResult
    public func importProfile(client: ClientKind, name raw: String, data: URL, home: URL? = nil) throws -> Profile {
        try withLoadedProfiles { profiles in
            guard !isManagedPath(data) else { throw MultiRunError(L("Multi-run 自己的分身目录不能这样导入，请用“从其他工具导入…”找回。", "Folders created by Multi-run can’t be imported this way. Use “Import from Other Tools…” to bring them back.")) }
            let proposed = Self.availableName(raw, usedNames: profiles.filter { $0.client == client }.map(\.name))
            let name = try validName(proposed, client: client, in: profiles)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: data.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw MultiRunError(L("导入目录不存在：\(data.path)。请确认来源工具的数据仍在原处。", "The folder to import doesn’t exist: \(data.path). Make sure the other tool’s data is still there."))
            }
            guard !profiles.contains(where: { actualDirectories(for: $0).data.map { FileSafety.samePath($0, data) } ?? false }) else {
                throw MultiRunError(L("这个目录已在分身列表里，无需重复导入。", "This folder is already in the profile list."))
            }
            if client == .codex {
                var directory: ObjCBool = false
                guard let home, fm.fileExists(atPath: home.path, isDirectory: &directory), directory.boolValue else {
                    throw MultiRunError(L("Codex 的设置目录不存在，请确认来源工具的设置后重试。", "The Codex settings folder doesn’t exist. Check the settings in the other tool and try again."))
                }
                guard !FileSafety.samePath(home, paths.defaultDirectories(for: .codex).home!),
                      !profiles.contains(where: { actualDirectories(for: $0).home.map { FileSafety.samePath($0, home) } ?? false }) else {
                    throw MultiRunError(L("这个 Codex 设置目录已被使用，不能让两个窗口共用登录信息。请使用独立的 codexHome。", "This Codex settings folder is already in use, and two windows can’t share one sign-in. Use a separate codexHome."))
                }
            }
            let profile = Profile(client: client, origin: .imported, name: name,
                                  color: nextColor(client: client, in: profiles), importedData: data.standardizedFileURL.path,
                                  importedHome: home?.standardizedFileURL.path)
            try save(profiles + [profile])
            return profile
        }
    }

    public func rename(_ profile: Profile, to name: String) throws { try apply(ProfileChanges(name: name), to: profile) }
    public func setColor(_ profile: Profile, to color: Int) throws { try apply(ProfileChanges(color: color), to: profile) }

    // 同一把锁里重读、校验、写一次：要么全成功，要么都不变；没改的项保持列表里现在的值。
    public func apply(_ changes: ProfileChanges, to profile: Profile) throws {
        try update(profile) { current, others in try change(&current, by: changes, among: others) }
    }
    // 只做 apply 的检查，什么都不写。
    public func validate(_ changes: ProfileChanges, to profile: Profile) throws {
        try withLoadedProfiles { profiles in
            var current = profiles[try index(of: profile, in: profiles)]
            try change(&current, by: changes, among: profiles.filter { $0.id != profile.id })
        }
    }
    private func change(_ profile: inout Profile, by changes: ProfileChanges, among others: [Profile]) throws {
        if let name = changes.name { profile.name = try validName(name, client: profile.client, in: others, allowReserved: profile.origin == .system) }
        if let color = changes.color {
            guard (0..<8).contains(color) else { throw MultiRunError(L("颜色无效，请从调色板中重新选择。", "That color isn’t valid. Choose one from the palette.")) }
            profile.color = color
        }
        if let value = changes.opensAtLaunch { profile.opensAtLaunch = value }
        if let value = changes.launcher { profile.launcher = value }
        if let value = changes.launcherName {
            let name = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !LauncherStore.isReservedName(name) else {
                throw MultiRunError(L("启动器不能与官方 App 同名，请换一个名称。", "A launcher can’t have the same name as the official app. Choose another name."))
            }
            profile.launcherName = name.isEmpty ? nil : name
        }
    }
    // 拨动总开关后全有或全没有。
    public func clearLauncherChoices() throws {
        try withLoadedProfiles { loaded in
            guard loaded.contains(where: { $0.launcher != nil }) else { return }
            try save(loaded.map { var profile = $0; profile.launcher = nil; return profile })
        }
    }

    private func update(_ profile: Profile, change: (inout Profile, [Profile]) throws -> Void) throws {
        try withLoadedProfiles { loaded in
            var profiles = loaded
            let index = try index(of: profile, in: profiles)
            let others = profiles.filter { $0.id != profile.id }
            try change(&profiles[index], others)
            try save(profiles)
        }
    }

    private func index(of profile: Profile, in profiles: [Profile]) throws -> Int {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id && $0.client == profile.client && $0.origin == profile.origin }) else {
            throw MultiRunError(L("分身已不在列表中，请刷新后重试。", "This profile is no longer in the list. Refresh and try again."))
        }
        return index
    }

    public func directories(for profile: Profile) -> ProfileDirectories {
        if profile.client == .claude, profile.origin != .system, let group = profile.group {
            let data = ownDirectories(for: profile).data
            switch group {
            case .defaultAccount: return ProfileDirectories(data: data, home: nil)
            case .group(let id): return ProfileDirectories(data: data, home: groupHome(client: .claude, id: id))
            }
        }
        return ownDirectories(for: profile)
    }

    public func actualDirectories(for profile: Profile) -> ProfileDirectories {
        if profile.origin == .system { return paths.defaultDirectories(for: profile.client) }
        let directories = directories(for: profile)
        if profile.client == .claude && profile.group == .defaultAccount {
            return ProfileDirectories(data: directories.data, home: paths.defaultDirectories(for: .claude).home)
        }
        return directories
    }

    public func ownDirectories(for profile: Profile) -> ProfileDirectories {
        switch profile.origin {
        case .system: return ProfileDirectories(data: nil, home: nil)
        case .managed:
            let root = managedRoot(for: profile)
            return ProfileDirectories(data: root.appendingPathComponent("data"), home: root.appendingPathComponent("home"))
        case .imported:
            return ProfileDirectories(data: profile.importedData.map { URL(fileURLWithPath: $0) },
                                      home: profile.importedHome.map { URL(fileURLWithPath: $0) })
        }
    }

    public func managedRoot(for profile: Profile) -> URL {
        paths.profiles.appendingPathComponent(Profile.folderName(client: profile.client, id: profile.id))
    }

    func owner(for profile: Profile) -> Owner { Owner(application: "MultiRun", profileID: profile.id, client: profile.client) }

    public func validateForLaunch(_ profile: Profile) throws {
        let loaded = try load()
        _ = try index(of: profile, in: loaded)
        guard profile.origin == .managed else { return }
        try validateOwnership(profile)
    }

    public func validateOwnership(_ profile: Profile) throws {
        guard profile.origin == .managed, profile.folder == Profile.folderName(client: profile.client, id: profile.id) else {
            throw MultiRunError(L("无法确认分身目录归属，请恢复分身列表后重试。", "Can’t confirm who owns this profile folder. Restore the profile list and try again."))
        }
        let root = managedRoot(for: profile)
        try FileSafety.require(paths.profiles, type: S_IFDIR)
        try FileSafety.require(root, type: S_IFDIR)
        try FileSafety.require(root.appendingPathComponent("data"), type: S_IFDIR)
        try FileSafety.require(root.appendingPathComponent("home"), type: S_IFDIR)
        let file = root.appendingPathComponent("owner.json")
        try FileSafety.require(file, type: S_IFREG)
        guard let stored = try? JSONDecoder().decode(Owner.self, from: Data(contentsOf: file)), stored == owner(for: profile) else {
            throw MultiRunError(L("归属证明不匹配：\(file.path)。请恢复原文件，操作已停止。", "The ownership record doesn’t match: \(file.path). The operation was stopped. Restore the original file."))
        }
    }

    public func acquireProfileLock(_ id: UUID) throws -> FileLock {
        _ = try load()
        try FileSafety.privateDirectory(paths.locks)
        return try FileLock(url: paths.locks.appendingPathComponent("\(id.uuidString).lock"))
    }

    public func managerIsRunning() throws -> Bool {
        let url = paths.support.appendingPathComponent("manager.lock")
        guard try FileSafety.exists(url) else { return false }
        do { let lock = try FileLock(url: url); return withExtendedLifetime(lock) { false } }
        catch FileLockFailure.busy { return true }
    }

    public func acquireManagerLock() throws -> FileLock {
        try FileSafety.privateDirectory(paths.support)
        return try FileLock(url: paths.support.appendingPathComponent("manager.lock"))
    }

    func removeLocked(_ profile: Profile, isRunning: (Profile) throws -> Bool) throws {
        guard let current = try load().first(where: { $0.id == profile.id && $0.origin == profile.origin }) else {
            throw MultiRunError(L("分身已不在列表中，请刷新后重试。", "This profile is no longer in the list. Refresh and try again."))
        }
        guard current.origin != .system else { throw MultiRunError(L("默认的不能从列表移除。", "The default one can’t be removed from the list.")) }
        guard try !isRunning(current) else { throw MultiRunError(L("分身仍在运行，请先退出客户端后再移除。", "The profile is still running. Quit the client before removing it.")) }
        if current.origin == .managed {
            try validateOwnership(current)
            try requireUnusedDirectory(managedRoot(for: current))
            if current.group != nil {
                guard let leaveGroup else { throw MultiRunError(L("没有设置退出分组的处理程序。", "No handler is set for leaving the group.")) }
                try leaveGroup(current)
            }
        }
        try withLoadedProfiles { profiles in
            let latest = profiles[try index(of: profile, in: profiles)]
            let removed = managedRoot(for: latest).appendingPathComponent("removed.json")
            if latest.origin == .managed {
                try FileSafety.atomicWrite(JSONEncoder().encode(Removed(name: latest.name, color: latest.color)), to: removed)
            }
            do { try save(profiles.filter { $0.id != latest.id }) }
            catch { if latest.origin == .managed { try? fm.removeItem(at: removed) }; throw error }
            forgetLaunch(latest.id)
        }
    }

    public func recoverableProfiles(existing: [Profile]) -> [Profile] {
        guard FileSafety.info(paths.profiles).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else { return [] }
        let roots = (try? fm.contentsOfDirectory(at: paths.profiles, includingPropertiesForKeys: nil)) ?? []
        return roots.sorted { $0.path < $1.path }.compactMap { root in
            guard FileSafety.info(root).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
                  FileSafety.info(root.appendingPathComponent("owner.json")).map({ $0.st_mode & S_IFMT == S_IFREG }) == true,
                  let bytes = try? Data(contentsOf: root.appendingPathComponent("owner.json")),
                  let owner = try? JSONDecoder().decode(Owner.self, from: bytes), owner.application == "MultiRun",
                  !existing.contains(where: { $0.id == owner.profileID }) else { return nil }
            let removed = (try? Data(contentsOf: root.appendingPathComponent("removed.json"))).flatMap { try? JSONDecoder().decode(Removed.self, from: $0) }
            let profile = Profile(id: owner.profileID, client: owner.client, origin: .managed,
                                  name: removed?.name ?? root.lastPathComponent, color: removed?.color ?? 0, folder: root.lastPathComponent)
            guard (0..<8).contains(profile.color), (try? validateOwnership(profile)) != nil,
                  !existing.contains(where: { actualDirectories(for: $0).data.map { FileSafety.samePath($0, ownDirectories(for: profile).data!) } ?? false }) else { return nil }
            return profile
        }
    }

    func isManagedPath(_ url: URL) -> Bool {
        let root = paths.profiles.standardizedFileURL.path, real = FileSafety.realPath(paths.profiles)
        return url.standardizedFileURL.path == root || url.standardizedFileURL.path.hasPrefix(root + "/")
            || FileSafety.realPath(url) == real || FileSafety.realPath(url).hasPrefix(real + "/")
    }

    @discardableResult
    public func recover(_ profile: Profile) throws -> Profile {
        let lock = try acquireProfileLock(profile.id)
        return try withExtendedLifetime(lock) {
            try withLoadedProfiles { profiles in
                guard !profiles.contains(where: { $0.id == profile.id }),
                      let candidate = recoverableProfiles(existing: profiles).first(where: { $0.id == profile.id }) else {
                    throw MultiRunError(L("这个分身无法找回，请重新扫描并确认归属证明仍然有效。", "This profile can’t be restored. Scan again and make sure its ownership record is still valid."))
                }
                var restored = candidate
                restored.name = Self.availableName(candidate.name, usedNames: profiles.filter { $0.client == candidate.client }.map(\.name))
                try save(profiles + [restored])
                try? fm.removeItem(at: managedRoot(for: restored).appendingPathComponent("removed.json"))
                return restored
            }
        }
    }

    // before 是"放在哪一个前面"，nil 是最后。
    public enum Move { case up, down, position(Int), before(UUID?) }
    // 只在同一组里换位置：成员互换它们自己占的位置，别的组不动。
    public func move(_ profile: Profile, to destination: Move) throws {
        try withLoadedCatalog { catalog in
            var profiles = catalog.profiles
            let index = try index(of: profile, in: profiles)
            let group = profiles[index].group
            let positions = profiles.indices.filter { profiles[$0].client == profile.client && profiles[$0].group == group }
            var ordered = positions.map { profiles[$0] }
            let source = positions.firstIndex(of: index)!
            let moved = ordered.remove(at: source)
            switch destination {
            case .up: ordered.insert(moved, at: max(0, source - 1))
            case .down: ordered.insert(moved, at: min(ordered.count, source + 1))
            case .position(let number):
                // 序号是整个列表里的，和 list 打印的一致。
                let first = Profile.panelOrder(profiles, groups: catalog.groups).firstIndex { $0.client == profile.client && $0.group == group }! + 1
                let last = first + ordered.count
                guard (first...last).contains(number) else {
                    throw MultiRunError(L("排序序号超出范围，它所在分组可用的序号是 \(first) 到 \(last)。", "That position is out of range. Positions in its group run from \(first) to \(last)."))
                }
                ordered.insert(moved, at: number - first)
            case .before(nil): ordered.append(moved)
            case .before(let target?):
                if target == moved.id { return }
                guard let position = ordered.firstIndex(where: { $0.id == target }) else {
                    throw MultiRunError(L("只能在同一组里换位置。列表可能刚被改过，请再试一次。", "Profiles can only be reordered within their group. The list may have just changed. Try again."))
                }
                ordered.insert(moved, at: position)
            }
            for (position, item) in zip(positions, ordered) { profiles[position] = item }
            try save(ProfileStore.Catalog(profiles: profiles, groups: catalog.groups))
        }
    }

    public func groupHome(client: ClientKind, id: UUID) -> URL {
        paths.profiles.appendingPathComponent("\(client.rawValue)-g-\(id.uuidString.prefix(8).lowercased())/home")
    }
    // 分组模块持有配置锁并改好链接后再提交列表，避免在数据层重复加锁。
    public func setGroup(_ profile: Profile, to group: GroupReference?) throws {
        try update(profile) { current, _ in
            current.group = group
            try validateGroups(read().groups, profiles: [current])
        }
    }
    // 新分组的名称检查，创建前和弹窗里共用。读列表时只按旧的保留名称拦，新建时两种语言的叫法都不能用。
    public func validateNewGroup(_ group: ProfileGroup) throws {
        guard !Profile.isReservedName(group.name.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Self.invalidGroupName() }
        try validateGroups(try loadGroups() + [group], profiles: [])
    }
    private static func invalidGroupName() -> MultiRunError {
        MultiRunError(L("分组名称为空、重名或使用了保留名称，请换一个名称。", "The group name is empty, already used, or reserved. Choose another name."))
    }
    func validateGroups(_ groups: [ProfileGroup], profiles: [Profile]) throws {
        guard Set(groups.map(\.id)).count == groups.count else { throw MultiRunError(L("分组 ID 重复。", "Duplicate group ID.")) }
        for group in groups {
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != L("默认账号", "Default account", in: .chinese), name.caseInsensitiveCompare("default") != .orderedSame,
                  !groups.contains(where: { $0.id != group.id && $0.client == group.client && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw Self.invalidGroupName()
            }
        }
        for profile in profiles {
            guard let reference = profile.group else { continue }
            guard profile.origin != .system, !(profile.origin == .imported && profile.client == .codex) else {
                throw MultiRunError(L("默认的和导入的 Codex 分身不能加入分组。", "The default and imported Codex profiles can’t join a group."))
            }
            if case .group(let id) = reference {
                guard groups.contains(where: { $0.id == id && $0.client == profile.client }) else { throw MultiRunError(L("分身引用的分组不存在或属于其他客户端。", "The profile’s group doesn’t exist or belongs to another client.")) }
            }
        }
    }
    private func requireUnusedDirectory(_ root: URL) throws {
        guard try !directoryIsInUse(root) else { throw directoryInUseError() }
    }

    func deleteLocked(_ profile: Profile, isRunning: (Profile) throws -> Bool, trash: ((URL) throws -> URL)?) throws {
        let trash = trash ?? trashSystem.moveToTrash
        // 占用扫描可能遍历大量进程，期间不能挡住其他配置的列表操作。
        let loaded = try load(), current = loaded[try index(of: profile, in: loaded)]
        guard current.origin == .managed else { throw MultiRunError(L("只能删除 Multi-run 创建的分身；导入的分身请从列表移除。", "Only profiles created by Multi-run can be deleted. Remove imported profiles from the list instead.")) }
        guard try !isRunning(current) else { throw MultiRunError(L("分身仍在运行，请先退出客户端后再删除。", "The profile is still running. Quit the client before deleting it.")) }
        try FileSafety.require(paths.profiles, type: S_IFDIR)
        let root = managedRoot(for: current)
        guard root.deletingLastPathComponent().standardizedFileURL.path == paths.profiles.standardizedFileURL.path else {
            throw MultiRunError(L("分身不在自有根目录下，已停止删除。请恢复原目录。", "The profile isn’t inside Multi-run’s folder, so it wasn’t deleted. Restore the original folder."))
        }
        if try FileSafety.exists(root) {
            try requireUnusedSingleton(ownDirectories(for: current).data!)
            try requireUnusedDirectory(root)
            try validateOwnership(current)
        }
        try withLoadedProfiles { profiles in
            _ = try index(of: current, in: profiles)
            if try !FileSafety.exists(root) {
                try save(profiles.filter { $0.id != current.id })
                forgetLaunch(current.id)
                return
            }
            try validateOwnership(current)
            let destination = try trash(root)
            do { try save(profiles.filter { $0.id != current.id }) }
            catch {
                do { try fm.moveItem(at: destination, to: root) }
                catch { throw MultiRunError(L("列表保存失败，目录无法移回。请将 \(destination.path) 恢复到 \(root.path) 后重试。", "Couldn’t save the list or move the folder back. Move \(destination.path) back to \(root.path), then try again.")) }
                throw error
            }
            forgetLaunch(current.id)
        }
    }

    private func requireUnusedSingleton(_ data: URL) throws {
        let lock = data.appendingPathComponent("SingletonLock")
        guard try FileSafety.exists(lock) else { return }
        guard let target = try? fm.destinationOfSymbolicLink(atPath: lock.path),
              let dash = target.lastIndex(of: "-"), let pid = pid_t(target[target.index(after: dash)...]), pid > 0 else {
            throw MultiRunError(L("无法确认客户端锁是否闲置：\(lock.path)。请确认客户端退出后重试。", "Can’t tell whether the client’s lock is free: \(lock.path). Make sure the client has quit and try again."))
        }
        guard kill(pid, 0) != 0 && errno == ESRCH else {
            throw MultiRunError(L("客户端锁仍指向运行中的进程，请先退出使用此目录的客户端。", "The client’s lock still points to a running process. Quit the client that uses this folder first."))
        }
    }

}

// 一次写入的几项设置，只放用户改过的。launcher 和 launcherName 的内层 nil 表示恢复默认。
public struct ProfileChanges: Equatable, Sendable {
    public var name: String?
    public var color: Int?
    public var opensAtLaunch: Bool?
    public var launcher: Bool??
    public var launcherName: String??
    public init(name: String? = nil, color: Int? = nil, opensAtLaunch: Bool? = nil, launcher: Bool?? = nil, launcherName: String?? = nil) {
        self.name = name; self.color = color; self.opensAtLaunch = opensAtLaunch
        self.launcher = launcher; self.launcherName = launcherName
    }
}
