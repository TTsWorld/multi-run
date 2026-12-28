import Foundation
import CoreFoundation

public protocol DockSystem {
    func read() throws -> [[String: Any]]
    func write(_ entries: [[String: Any]]) throws
    func restart() throws
}

public struct MacDockSystem: DockSystem {
    private let synchronize: () -> Bool
    private let readEntries: () -> [[String: Any]]?
    private let writeEntries: ([[String: Any]]) -> Void
    private let run: (URL, [String]) throws -> Void

    public init() {
        let domain = "com.apple.dock" as CFString
        let key = "persistent-apps" as CFString
        self.init(synchronize: { CFPreferencesAppSynchronize(domain) },
                  readEntries: { CFPreferencesCopyAppValue(key, domain) as? [[String: Any]] },
                  writeEntries: { CFPreferencesSetAppValue(key, $0 as CFArray, domain) },
                  run: { url, arguments in
                      let process = Process()
                      process.executableURL = url; process.arguments = arguments
                      process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
                      try process.run(); process.waitUntilExit()
                      guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
                  })
    }

    init(synchronize: @escaping () -> Bool, readEntries: @escaping () -> [[String: Any]]?,
         writeEntries: @escaping ([[String: Any]]) -> Void, run: @escaping (URL, [String]) throws -> Void) {
        self.synchronize = synchronize; self.readEntries = readEntries; self.writeEntries = writeEntries; self.run = run
    }

    public func read() throws -> [[String: Any]] {
        guard synchronize(), let entries = readEntries() else {
            throw MultiRunError(L("无法读取程序坞列表，已停止修改。请稍后重试。", "Can’t read the Dock’s list, so nothing was changed. Try again in a moment."))
        }
        return entries
    }

    public func write(_ entries: [[String: Any]]) throws {
        writeEntries(entries)
        guard synchronize() else {
            throw MultiRunError(L("程序坞列表保存失败，请稍后重试。", "Couldn’t save the Dock’s list. Try again in a moment."))
        }
    }

    public func restart() throws {
        // 默认信号会让程序坞在退出时把内存里的旧列表写回去，盖掉刚保存的，图标就丢了。
        do { try run(URL(fileURLWithPath: "/usr/bin/killall"), ["-KILL", "Dock"]) }
        catch { throw MultiRunError(L("程序坞已更新，但重启失败，请稍后重试。", "The Dock was updated but couldn’t restart. Try again in a moment.")) }
    }
}

public final class RecordingDockSystem: DockSystem {
    public var entries: [[String: Any]]?
    public var failWrite: Bool = false
    private let recorder: SystemCallRecorder
    public init(recorder: SystemCallRecorder, entries: [[String: Any]]? = []) {
        self.recorder = recorder; self.entries = entries
    }
    public func read() throws -> [[String: Any]] {
        recorder.record("dock.read")
        guard let entries else {
            throw MultiRunError(L("无法读取程序坞列表，已停止修改。", "Can’t read the Dock’s list, so nothing was changed."))
        }
        return entries
    }
    public func write(_ entries: [[String: Any]]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
        recorder.record("dock.write", [String(decoding: data, as: UTF8.self)])
        guard !failWrite else { throw MultiRunError(L("程序坞列表保存失败。", "Couldn’t save the Dock’s list.")) }
        self.entries = entries
    }
    public func restart() throws { recorder.record("dock.restart") }
}

public final class DockTiles {
    private struct Tile {
        let index: Int
        let path: String
        let entry: [String: Any]
    }
    private struct Restore {
        let id = UUID()
        let tiles: [Tile]
    }
    private var pending: Restore?
    private var owned: Set<String>
    private let system: DockSystem
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    public var hasPendingRestore: Bool { pending != nil }

    public init(ownedApplications: [URL], system: DockSystem,
                schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, action in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
                }) {
        owned = Set(ownedApplications.map(FileSafety.realPath)); self.system = system; self.schedule = schedule
    }

    public func includeOwnedApplications(_ applications: [URL]) {
        owned.formUnion(applications.map(FileSafety.realPath))
    }

    public static func path(of entry: [String: Any]) -> String? {
        guard let data = entry["tile-data"] as? [String: Any], let file = data["file-data"] as? [String: Any],
              let value = file["_CFURLString"] as? String else { return nil }
        if value.hasPrefix("file:") {
            guard value.removingPercentEncoding != nil, let url = URL(string: value), url.isFileURL,
                  url.path.hasPrefix("/"), url.host == nil || url.host == "" || url.host?.lowercased() == "localhost" else { return nil }
            return url.standardizedFileURL.path
        }
        guard value.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: value).standardizedFileURL.path
    }

    private static func canonicalPath(of entry: [String: Any]) -> String? {
        path(of: entry).map { FileSafety.realPath(URL(fileURLWithPath: $0)) }
    }

    public static func entry(for application: URL) -> [String: Any] {
        ["tile-type": "file-tile", "tile-data": ["file-label": application.deletingPathExtension().lastPathComponent,
                                               "file-data": ["_CFURLString": application.absoluteString, "_CFURLStringType": 15]]]
    }

    public func paths() throws -> Set<String> {
        Set(try system.read().compactMap(Self.path)).union(pending?.tiles.compactMap { Self.path(of: $0.entry) } ?? [])
    }

    public func add(_ application: URL) throws {
        let path = FileSafety.realPath(application)
        guard owned.contains(path) else { throw MultiRunError(L("只能添加 MultiRun 自己的启动器。", "Only MultiRun’s own launchers can be added.")) }
        try restorePending()
        var entries = try system.read()
        guard !entries.contains(where: { Self.canonicalPath(of: $0) == path }) else { return }
        entries.append(Self.entry(for: application))
        try system.write(entries); try system.restart()
    }

    public func update(moved: [(from: URL, to: URL)] = [], removed: [URL] = [], refresh: [URL] = []) throws {
        var destinations: [String: URL] = [:]
        for move in moved where owned.contains(FileSafety.realPath(move.from)) {
            destinations[FileSafety.realPath(move.from)] = move.to
        }
        let removals = Set(removed.map(FileSafety.realPath)).intersection(owned)
        let refreshes = Set(refresh.map(FileSafety.realPath)).intersection(owned.union(destinations.values.map(FileSafety.realPath)))
        guard !destinations.isEmpty || !removals.isEmpty || !refreshes.isEmpty else { return }
        try restorePending()
        let entries = try system.read()
        var next: [[String: Any]] = []
        var tiles: [Tile] = []
        var changed = false
        for entry in entries {
            guard let path = Self.canonicalPath(of: entry) else { next.append(entry); continue }
            if removals.contains(path) { changed = true; continue }
            let destination = destinations[path]
            let newPath = destination.map(FileSafety.realPath) ?? path
            let newEntry = destination.map(Self.entry) ?? entry
            if refreshes.contains(newPath) {
                tiles.append(Tile(index: next.count + tiles.count, path: newPath, entry: Self.entry(for: URL(fileURLWithPath: newPath))))
                changed = true
            } else {
                next.append(newEntry)
                if destination != nil { changed = true }
            }
        }
        if changed {
            try system.write(next)
            if !tiles.isEmpty {
                let restore = Restore(tiles: tiles)
                pending = restore
                schedule(3) { [self] in
                    guard pending?.id == restore.id else { return }
                    try? restorePending()
                }
            }
        }
        owned.formUnion(destinations.values.map(FileSafety.realPath))
        if changed { try system.restart() }
    }

    public func restorePending() throws {
        guard let pending else { return }
        var entries = try system.read()
        var present = Set(entries.compactMap(Self.canonicalPath))
        var changed = false
        for tile in pending.tiles where present.insert(tile.path).inserted {
            entries.insert(tile.entry, at: min(tile.index, entries.count)); changed = true
        }
        if changed { try system.write(entries) }
        self.pending = nil
        if changed { try system.restart() }
    }
}
