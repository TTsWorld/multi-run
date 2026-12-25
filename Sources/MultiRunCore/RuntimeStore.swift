// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit
import Darwin

public final class RuntimeStore {
    public let root: URL
    private let clone: (URL, URL) throws -> Void
    private let setIcon: (NSImage, URL) throws -> Void
    private let move: (URL, URL) throws -> Void
    private let remove: (URL) throws -> Void
    private let fm = FileManager.default

    private struct Stamp: Codable, Equatable {
        let format: Int
        let color: Int
        let initial: String
    }
    private struct Version {
        let number: String
        let build: String
        func isOlder(than other: Version) -> Bool {
            let order = number.compare(other.number, options: .numeric)
            return order == .orderedAscending || (order == .orderedSame && build.compare(other.build, options: .numeric) == .orderedAscending)
        }
    }

    public init(root: URL, clone: ((URL, URL) throws -> Void)? = nil,
                setIcon: ((NSImage, URL) throws -> Void)? = nil,
                move: ((URL, URL) throws -> Void)? = nil, remove: ((URL) throws -> Void)? = nil) {
        self.root = root.standardizedFileURL
        self.clone = clone ?? { source, destination in
            guard clonefile(source.resolvingSymlinksInPath().path, destination.path, 0) == 0 else {
                throw MultiRunError(L("磁盘无法克隆客户端，将使用官方 App。", "This disk can’t clone the client, so the official app will be used."))
            }
        }
        self.setIcon = setIcon ?? { image, app in
            guard NSWorkspace.shared.setIcon(image, forFile: app.path, options: []) else {
                throw MultiRunError(L("系统不允许设置副本图标，将保留现有副本。", "macOS didn’t allow setting the copy’s icon. The existing copy is kept."))
            }
        }
        self.move = move ?? { try FileManager.default.moveItem(at: $0, to: $1) }
        self.remove = remove ?? { try FileManager.default.removeItem(at: $0) }
    }

    public static func owner(of application: URL, root: URL) -> UUID? {
        let app = application.standardizedFileURL
        let parent = app.deletingLastPathComponent()
        guard app.pathExtension.lowercased() == "app", FileSafety.samePath(parent.deletingLastPathComponent(), root),
              FileSafety.info(app).map({ $0.st_mode & S_IFMT == S_IFDIR }) ?? true,
              FileSafety.info(parent).map({ $0.st_mode & S_IFMT == S_IFDIR }) ?? true,
              FileSafety.info(root).map({ $0.st_mode & S_IFMT == S_IFDIR }) ?? true else { return nil }
        return UUID(uuidString: parent.lastPathComponent)
    }

    public func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    public func current(for id: UUID) -> URL? {
        guard let entries = try? fm.contentsOfDirectory(at: directory(for: id), includingPropertiesForKeys: nil) else { return nil }
        return entries.sorted { $0.path < $1.path }.first {
            !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension.lowercased() == "app" && FileSafety.info($0).map { $0.st_mode & S_IFMT == S_IFDIR } == true
        }
    }

    public func target(for profile: Profile) -> URL {
        let name = "\(ClientSpec(profile.client).title) \(profile.name)"
        return directory(for: profile.id).appendingPathComponent(LauncherStore.fileName(name), isDirectory: true)
    }

    public func application(for profile: Profile, official: URL, profileIsRunning: Bool = false,
                            isRunning: (URL) -> Bool) -> URL {
        guard profile.origin != .system else { return official }
        cleanupTemporaryCopies(for: profile.id, isRunning: isRunning)
        var old = current(for: profile.id)
        if profileIsRunning || old.map(isRunning) == true { return old ?? official }
        do {
            try FileSafety.privateDirectory(root)
            try FileSafety.privateDirectory(directory(for: profile.id))
        } catch { return official }
        let target = target(for: profile)
        let stampURL = directory(for: profile.id).appendingPathComponent("stamp.json")
        // 底图改为资源目录里的图标，已有副本的旧图也必须重画。
        let desired = Stamp(format: 3, color: profile.color, initial: profile.initial)
        let previous = (try? Data(contentsOf: stampURL)).flatMap { try? JSONDecoder().decode(Stamp.self, from: $0) }
        guard let officialVersion = version(official) else { return old ?? official }
        let rebuild = old.flatMap(version).map { $0.isOlder(than: officialVersion) } ?? true
        if !rebuild, let existing = old {
            if existing.path != target.path {
                do { try move(existing, target); old = target }
                catch { return replace(profile: profile, source: existing, iconSource: official, old: existing, target: target, stamp: desired) ?? existing }
            }
            if previous == desired, hasIcon(old!) { return old! }
            do {
                try applyIcon(profile, official: official, app: old!)
                try FileSafety.atomicWrite(JSONEncoder().encode(desired), to: stampURL)
                return old!
            } catch {
                return replace(profile: profile, source: old!, iconSource: official, old: old, target: target, stamp: desired) ?? old!
            }
        }
        return replace(profile: profile, source: official, iconSource: official, old: old, target: target, stamp: desired) ?? old ?? official
    }

    private func version(_ app: URL) -> Version? {
        guard let info = ClientLocator.info(app), let version = info["CFBundleShortVersionString"] as? String else { return nil }
        return Version(number: version, build: info["CFBundleVersion"] as? String ?? "0")
    }

    private func hasIcon(_ app: URL) -> Bool { FileSafety.info(app.appendingPathComponent("Icon\r")) != nil }

    private func applyIcon(_ profile: Profile, official: URL, app: URL) throws {
        let base = ProfileIcon.baseImage(for: official)
        try setIcon(ProfileIcon.image(base: base, color: profile.color, initial: profile.initial), app)
    }

    private func replace(profile: Profile, source: URL, iconSource: URL, old: URL?, target: URL, stamp: Stamp) -> URL? {
        let directory = directory(for: profile.id)
        let temp = directory.appendingPathComponent(".new-\(UUID().uuidString).app")
        let backup = directory.appendingPathComponent(".old-\(UUID().uuidString).app")
        let stampURL = directory.appendingPathComponent("stamp.json")
        var movedOld = false
        var installed = false
        defer { try? fm.removeItem(at: temp) }
        do {
            try clone(source, temp)
            try applyIcon(profile, official: iconSource, app: temp)
            if let old { try move(old, backup); movedOld = true }
            try move(temp, target)
            installed = true
            try FileSafety.atomicWrite(JSONEncoder().encode(stamp), to: stampURL)
            if movedOld { try? fm.removeItem(at: backup) }
            return target
        } catch {
            if installed { try? fm.removeItem(at: target) }
            if movedOld, let old {
                // 回滚不使用测试用的故障注入动作，尽量恢复原副本的原路径。
                do { try fm.moveItem(at: backup, to: old) }
                catch { return backup }
            }
            return nil
        }
    }

    private func cleanupTemporaryCopies(for id: UUID, isRunning: (URL) -> Bool) {
        guard FileSafety.info(root).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              FileSafety.info(directory(for: id)).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              let entries = try? fm.contentsOfDirectory(at: directory(for: id), includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard (name.hasPrefix(".old-") || name.hasPrefix(".new-")), entry.pathExtension.lowercased() == "app",
                  UUID(uuidString: String(entry.deletingPathExtension().lastPathComponent.dropFirst(5))) != nil,
                  FileSafety.info(entry).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
                  !isRunning(entry) else { continue }
            try? remove(entry)
        }
    }

    @discardableResult
    public func cleanup(using store: ProfileStore, isRunning: (URL) -> Bool) throws -> [String] {
        var detached: [URL] = []
        var warnings: [String] = []
        try store.withLoadedProfiles { profiles in
            guard try FileSafety.exists(store.paths.catalog) else { return }
            guard FileSafety.info(root) != nil else { return }
            try FileSafety.require(root, type: S_IFDIR)
            let ids = Set(profiles.map(\.id))
            for directory in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                let removed = isRemovedDirectory(directory.lastPathComponent)
                let id = UUID(uuidString: directory.lastPathComponent)
                guard removed || id.map({ !ids.contains($0) }) == true,
                      FileSafety.info(directory).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else { continue }
                do {
                    let apps = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "app" }
                    guard !apps.contains(where: isRunning) else { continue }
                    if removed { detached.append(directory) }
                    else if let id {
                        let destination = root.appendingPathComponent(".removed-\(id.uuidString)-\(UUID().uuidString)")
                        try move(directory, destination)
                        detached.append(destination)
                    }
                } catch { warnings.append(L("无法清理副本：\(directory.path)。请检查目录权限后重试。", "Couldn’t clean up an app copy: \(directory.path). Check the folder permissions and try again.")) }
            }
        }
        // 大目录的递归删除不能占用列表锁。
        for directory in detached {
            do {
                guard FileSafety.info(directory).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else { continue }
                let apps = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "app" }
                guard !apps.contains(where: isRunning) else { continue }
                try remove(directory)
            }
            catch { warnings.append(L("副本清理失败：\(directory.path)。操作已经完成，可稍后手动清理此缓存。", "Couldn’t clean up an app copy: \(directory.path). The operation finished; you can delete this cache later.")) }
        }
        return warnings
    }

    private func isRemovedDirectory(_ name: String) -> Bool {
        guard name.hasPrefix(".removed-") else { return false }
        let suffix = name.dropFirst(".removed-".count)
        return suffix.count == 73 && suffix[suffix.index(suffix.startIndex, offsetBy: 36)] == "-"
            && UUID(uuidString: String(suffix.prefix(36))) != nil
            && UUID(uuidString: String(suffix.suffix(36))) != nil
    }
}
