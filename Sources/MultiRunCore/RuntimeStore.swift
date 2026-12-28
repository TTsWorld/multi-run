import AppKit
import Darwin

public final class RuntimeStore {
    private struct Stamp: Codable, Equatable {
        var format = 3
        let color: Int
        let initial: String
    }
    private enum ReplacementState { case staged, displaced, published }
    private let fm = FileManager.default
    private let clone: (URL, URL) throws -> Void
    private let setIcon: (NSImage, URL) throws -> Void
    private let move: (URL, URL) throws -> Void
    private let remove: (URL) throws -> Void
    public let root: URL

    public init(root: URL, clone: ((URL, URL) throws -> Void)? = nil,
                setIcon: ((NSImage, URL) throws -> Void)? = nil,
                move: ((URL, URL) throws -> Void)? = nil, remove: ((URL) throws -> Void)? = nil) {
        self.root = root
        self.clone = clone ?? { from, to in
            guard clonefile(from.path, to.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        self.setIcon = setIcon ?? { image, app in
            guard NSWorkspace.shared.setIcon(image, forFile: app.path, options: []) else { throw CocoaError(.fileWriteUnknown) }
        }
        self.move = move ?? FileManager.default.moveItem
        self.remove = remove ?? AccountsPartialDirectory.remove
    }

    private static func realDirectory(_ url: URL) -> Bool {
        FileSafety.info(url).map { $0.st_mode & S_IFMT == S_IFDIR } == true
    }

    public static func owner(of application: URL, root: URL) -> UUID? {
        let parent = application.deletingLastPathComponent()
        let grandparent = parent.deletingLastPathComponent()
        guard application.pathExtension.lowercased() == "app",
              let id = UUID(uuidString: parent.lastPathComponent),
              FileSafety.realPath(grandparent) == FileSafety.realPath(root) else { return nil }
        // 根路径可以有系统别名；配置目录和 App 本身必须是真实目录。
        for url in [parent, application] {
            if let info = FileSafety.info(url), info.st_mode & S_IFMT != S_IFDIR { return nil }
        }
        if let info = FileSafety.info(root), info.st_mode & S_IFMT != S_IFDIR { return nil }
        return id
    }

    public func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func apps(in directory: URL, includingHidden: Bool = false) -> [URL] {
        guard Self.realDirectory(root), Self.realDirectory(directory) else { return [] }
        return ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: includingHidden ? [] : [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension.lowercased() == "app" && (includingHidden || !$0.lastPathComponent.hasPrefix(".")) && Self.realDirectory($0) }
            .sorted { $0.path < $1.path }
    }

    public func current(for id: UUID) -> URL? { apps(in: directory(for: id)).first }
    public func target(for profile: Profile) -> URL {
        directory(for: profile.id).appendingPathComponent(LauncherStore.fileName(ClientSpec(profile.client).title + " " + profile.name), isDirectory: true)
    }

    private func temporary(_ prefix: String, in directory: URL) -> URL {
        directory.appendingPathComponent(".\(prefix)-\(UUID().uuidString).app")
    }

    private func isTemporary(_ app: URL) -> Bool {
        let name = app.deletingPathExtension().lastPathComponent
        return [".new-", ".old-"].contains { name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil }
            && app.pathExtension == "app"
    }

    private func older(_ app: URL, than officialInfo: [String: Any]) -> Bool {
        let info = ClientLocator.info(app) ?? [:]
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let a = info[key].map { String(describing: $0) } ?? "0"
            let b = officialInfo[key].map { String(describing: $0) } ?? "0"
            let comparison = a.compare(b, options: .numeric)
            if comparison != .orderedSame { return comparison == .orderedAscending }
        }
        return false
    }

    public func application(for profile: Profile, official: URL, profileIsRunning: Bool = false,
                            isRunning: (URL) -> Bool) -> URL {
        guard profile.origin != .system else { return official }
        let parent = directory(for: profile.id)
        var old = current(for: profile.id)
        if let old, FileSafety.samePath(old, official) { return official }
        let all = apps(in: parent, includingHidden: true)
        if old == nil, let backup = all.first(where: {
            isTemporary($0) && $0.lastPathComponent.hasPrefix(".old-") && ClientLocator.info($0) != nil
        }) {
            // 上次替换若在恢复前中断，唯一的旧包可能还在隐藏目录中。
            if profileIsRunning || all.contains(where: isRunning) { return backup }
            let destination = target(for: profile)
            do { try move(backup, destination); old = destination }
            catch { return backup }
        }
        for app in all where isTemporary(app) && Self.realDirectory(app) && !isRunning(app) { try? remove(app) }
        if profileIsRunning || all.contains(where: isRunning) { return old ?? official }
        guard let officialInfo = ClientLocator.info(official),
              let version = officialInfo["CFBundleShortVersionString"] as? String, !version.isEmpty else { return old ?? official }

        let destination = target(for: profile)
        let stampFile = parent.appendingPathComponent("stamp.json")
        let stamp = Stamp(color: profile.color, initial: profile.initial)
        do {
            try FileSafety.privateDirectory(root)
            try FileSafety.privateDirectory(parent)
            if try FileSafety.exists(stampFile) { try FileSafety.require(stampFile, type: S_IFREG) }
            let bytes = try JSONEncoder().encode(stamp)
            if let old, !older(old, than: officialInfo) {
                let previous = (try? Data(contentsOf: stampFile)).flatMap { try? JSONDecoder().decode(Stamp.self, from: $0) }
                if old.path == destination.path && previous == stamp && fm.fileExists(atPath: old.appendingPathComponent("Icon\r").path) { return old }
                let icon = ProfileIcon.image(base: ProfileIcon.baseImage(for: official), color: profile.color, initial: profile.initial)
                do {
                    try restyle(old, to: destination, icon: icon, stamp: bytes, stampFile: stampFile)
                    return destination
                } catch {
                    let location = Self.realDirectory(old) ? old : destination
                    return replace(old: location, source: location, target: destination, icon: icon, stamp: bytes, stampFile: stampFile)
                }
            }
            let icon = ProfileIcon.image(base: ProfileIcon.baseImage(for: official), color: profile.color, initial: profile.initial)
            return replace(old: old, source: official, target: destination, icon: icon, stamp: bytes, stampFile: stampFile)
        } catch {
            return old ?? official
        }
    }

    private func restyle(_ old: URL, to destination: URL, icon: NSImage, stamp: Data, stampFile: URL) throws {
        let marker = old.appendingPathComponent("Icon\r")
        let backup = old.deletingLastPathComponent().appendingPathComponent(".icon-\(UUID().uuidString)")
        let hadIcon = try FileSafety.exists(marker)
        defer { try? fm.removeItem(at: backup) }
        if hadIcon {
            try FileSafety.require(marker, type: S_IFREG)
            try fm.copyItem(at: marker, to: backup)
        }
        // Finder 的自定义图标由资源文件和根目录的 FinderInfo 一起表示。
        let attribute = "com.apple.FinderInfo"
        var finderInfo = Data(count: 32)
        let count = finderInfo.withUnsafeMutableBytes {
            getxattr(old.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard count >= 0 || errno == ENOATTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var location = old
        if old.path != destination.path { try move(old, destination); location = destination }
        do {
            try setIcon(icon, location)
            try FileSafety.atomicWrite(stamp, to: stampFile)
        } catch {
            let currentMarker = location.appendingPathComponent("Icon\r")
            if hadIcon { _ = rename(backup.path, currentMarker.path) }
            else if FileSafety.info(currentMarker) != nil { try? fm.removeItem(at: currentMarker) }
            if count < 0 { _ = removexattr(location.path, attribute, XATTR_NOFOLLOW) }
            else {
                _ = finderInfo.withUnsafeBytes {
                    setxattr(location.path, attribute, $0.baseAddress, count, 0, XATTR_NOFOLLOW)
                }
            }
            if location.path != old.path { try? move(location, old) }
            throw error
        }
    }

    private func replace(old: URL?, source: URL, target: URL, icon: NSImage, stamp: Data, stampFile: URL) -> URL {
        let parent = target.deletingLastPathComponent()
        let staged = temporary("new", in: parent)
        let backup = temporary("old", in: parent)
        defer { if FileSafety.info(staged) != nil { try? remove(staged) } }
        do {
            try clone(URL(fileURLWithPath: FileSafety.realPath(source)), staged)
        } catch {
            AccountsDiagnostics.write(L("磁盘无法克隆客户端，将使用官方 App。", "This disk can’t clone the client, so the official app will be used."))
            return old ?? source
        }
        do {
            try FileSafety.require(staged, type: S_IFDIR)
            let marker = staged.appendingPathComponent("Icon\r")
            if FileSafety.info(marker).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true { try fm.removeItem(at: marker) }
            try setIcon(icon, staged)
        } catch {
            AccountsDiagnostics.write(L("系统不允许设置副本图标，将保留现有副本。", "macOS didn’t allow setting the copy’s icon. The existing copy is kept."))
            return old ?? source
        }
        var state = ReplacementState.staged
        do {
            if let old { try move(old, backup); state = .displaced }
            try move(staged, target); state = .published
            try FileSafety.atomicWrite(stamp, to: stampFile)
        } catch {
            if state == .published {
                do { try move(target, staged) }
                catch { try? remove(target) }
            }
            if let old, state != .staged {
                do { try move(backup, old) }
                catch { return backup }
            }
            return old ?? source
        }
        if old != nil { try? remove(backup) }
        return target
    }

    private func removedDirectory(_ name: String) -> Bool {
        guard name.hasPrefix(".removed-") else { return false }
        let tail = String(name.dropFirst(".removed-".count))
        guard tail.count == 73, tail[tail.index(tail.startIndex, offsetBy: 36)] == "-" else { return false }
        return UUID(uuidString: String(tail.prefix(36))) != nil && UUID(uuidString: String(tail.suffix(36))) != nil
    }

    private func running(in directory: URL, isRunning: (URL) -> Bool) throws -> Bool {
        // 读失败时不能把目录当作闲置。
        for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where Self.realDirectory(url) {
            if url.pathExtension.lowercased() == "app", isRunning(url) { return true }
        }
        return false
    }

    @discardableResult
    public func cleanup(using store: ProfileStore, isRunning: (URL) -> Bool) throws -> [String] {
        guard try FileSafety.exists(store.paths.catalog) else { return [] }
        var warnings: [String] = []
        let isolated: [URL] = try store.withLoadedProfiles { profiles in
            guard try FileSafety.exists(store.paths.catalog), Self.realDirectory(root) else { return [] }
            var result: [URL] = []
            let ids = Set(profiles.map(\.id))
            let children: [URL]
            do { children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
            catch {
                warnings.append(L("无法清理副本：\(root.path)。请检查目录权限后重试。", "Couldn’t clean up an app copy: \(root.path). Check the folder permissions and try again."))
                return []
            }
            for url in children.sorted(by: { $0.path < $1.path }) {
                guard Self.realDirectory(url) else { continue }
                let id = UUID(uuidString: url.lastPathComponent)
                guard removedDirectory(url.lastPathComponent) || id.map({ !ids.contains($0) }) == true else { continue }
                do {
                    guard try !running(in: url, isRunning: isRunning) else { continue }
                    if let id {
                        let destination = root.appendingPathComponent(".removed-\(id.uuidString)-\(UUID().uuidString)")
                        try move(url, destination); result.append(destination)
                    } else { result.append(url) }
                } catch {
                    warnings.append(L("无法清理副本：\(url.path)。请检查目录权限后重试。", "Couldn’t clean up an app copy: \(url.path). Check the folder permissions and try again."))
                }
            }
            return result
        }
        for url in isolated where Self.realDirectory(root) && Self.realDirectory(url) {
            do {
                guard try !running(in: url, isRunning: isRunning) else { continue }
                try remove(url)
            } catch {
                warnings.append(L("副本清理失败：\(url.path)。操作已经完成，可稍后手动清理此缓存。", "Couldn’t clean up an app copy: \(url.path). The operation finished; you can delete this cache later."))
            }
        }
        return warnings
    }
}
