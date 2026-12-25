// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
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
        self.init(synchronize: { CFPreferencesAppSynchronize("com.apple.dock" as CFString) },
                  readEntries: { CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] },
                  writeEntries: { CFPreferencesSetAppValue("persistent-apps" as CFString, $0 as CFArray, "com.apple.dock" as CFString) },
                  run: { url, arguments in
                      let process = Process(); process.executableURL = url; process.arguments = arguments
                      try process.run(); process.waitUntilExit()
                      guard process.terminationStatus == 0 else { throw MultiRunError(L("程序坞已更新，但重启失败，请稍后重试。", "The Dock was updated but couldn’t restart. Try again in a moment.")) }
                  })
    }
    init(synchronize: @escaping () -> Bool, readEntries: @escaping () -> [[String: Any]]?,
         writeEntries: @escaping ([[String: Any]]) -> Void, run: @escaping (URL, [String]) throws -> Void) {
        self.synchronize = synchronize; self.readEntries = readEntries; self.writeEntries = writeEntries; self.run = run
    }
    public func read() throws -> [[String: Any]] {
        guard synchronize(), let entries = readEntries() else { throw MultiRunError(L("无法读取程序坞列表，已停止修改。请稍后重试。", "Can’t read the Dock’s list, so nothing was changed. Try again in a moment.")) }
        return entries
    }
    public func write(_ entries: [[String: Any]]) throws {
        writeEntries(entries)
        guard synchronize() else { throw MultiRunError(L("程序坞列表保存失败，请稍后重试。", "Couldn’t save the Dock’s list. Try again in a moment.")) }
    }
    public func restart() throws {
        // 正常退出会把程序坞进程内的旧列表写回偏好文件，覆盖刚保存的条目。
        try run(URL(fileURLWithPath: "/usr/bin/killall"), ["Dock"])
    }
}

public final class RecordingDockSystem: DockSystem {
    public var entries: [[String: Any]]?
    public var failWrite = false
    private let recorder: SystemCallRecorder
    public init(recorder: SystemCallRecorder, entries: [[String: Any]]? = []) { self.recorder = recorder; self.entries = entries }
    public func read() throws -> [[String: Any]] {
        recorder.record("dock.read")
        guard let entries else { throw MultiRunError(L("无法读取程序坞列表，已停止修改。", "Can’t read the Dock’s list, so nothing was changed.")) }; return entries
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
    private let system: DockSystem
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private var owned: Set<String>
    private var pending: [(index: Int, entry: [String: Any])] = []
    private var generation = 0
    public var hasPendingRestore: Bool { !pending.isEmpty }

    // ownedApplications 取同步前后 LauncherStore 的结果，删除后的旧路径也才能确认归属。
    public init(ownedApplications: [URL], system: DockSystem,
                schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, action in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action) }) {
        owned = Set(ownedApplications.map { $0.standardizedFileURL.path }); self.schedule = schedule
        self.system = system
    }

    public func includeOwnedApplications(_ applications: [URL]) {
        owned.formUnion(applications.map { $0.standardizedFileURL.path })
    }

    public static func path(of entry: [String: Any]) -> String? {
        guard let tile = entry["tile-data"] as? [String: Any], let file = tile["file-data"] as? [String: Any],
              let text = file["_CFURLString"] as? String else { return nil }
        let value = text.hasPrefix("file:") ? URL(string: text)?.path : text
        return value.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    }
    public static func entry(for application: URL) -> [String: Any] {
        ["tile-type": "file-tile", "tile-data": ["file-label": application.deletingPathExtension().lastPathComponent,
         "file-data": ["_CFURLString": application.absoluteString, "_CFURLStringType": 15]]]
    }
    public func paths() throws -> Set<String> {
        Set(try system.read().compactMap(Self.path(of:))).union(pending.compactMap { Self.path(of: $0.entry) })
    }
    public func add(_ application: URL) throws {
        guard owned.contains(application.standardizedFileURL.path) else { throw MultiRunError(L("只能添加 Multi-run 自己的启动器。", "Only Multi-run’s own launchers can be added.")) }
        try restorePending()
        var entries = try system.read()
        guard !entries.contains(where: { Self.path(of: $0) == application.standardizedFileURL.path }) else { return }
        entries.append(Self.entry(for: application)); try save(entries)
    }
    public func update(moved: [(from: URL, to: URL)] = [], removed: [URL] = [], refresh: [URL] = []) throws {
        try restorePending()
        var moves: [String: URL] = [:]
        for pair in moved where owned.contains(pair.from.standardizedFileURL.path) {
            moves[pair.from.standardizedFileURL.path] = pair.to; owned.insert(pair.to.standardizedFileURL.path)
        }
        let gone = Set(removed.map { $0.standardizedFileURL.path }).intersection(owned)
        let redo = Set(refresh.map { $0.standardizedFileURL.path }).intersection(owned)
        let current = try system.read()
        var list: [[String: Any]] = [], restore: [(Int, [String: Any])] = []
        var changed = false
        var finalIndex = 0
        for entry in current {
            guard let path = Self.path(of: entry), owned.contains(path) else { list.append(entry); finalIndex += 1; continue }
            if gone.contains(path) { changed = true; continue }
            let to = moves[path]
            let finalPath = to?.standardizedFileURL.path ?? path
            let final = to != nil || redo.contains(finalPath) ? Self.entry(for: URL(fileURLWithPath: finalPath)) : entry
            if redo.contains(finalPath) { restore.append((finalIndex, final)); changed = true }
            else { list.append(final); if to != nil { changed = true } }
            finalIndex += 1
        }
        guard changed else { return }
        // 保存成功后再安排恢复；失败不能把仍在程序坞里的条目当成已取下。
        try save(list)
        pending = restore
        if !pending.isEmpty {
            generation += 1
            let token = generation
            schedule(3) { [self] in
                guard self.generation == token else { return }
                try? self.restorePending()
            }
        }
    }
    public func restorePending() throws {
        guard !pending.isEmpty else { return }
        var current = try system.read()
        var have = Set(current.compactMap(Self.path(of:)))
        var changed = false
        for (index, entry) in pending {
            guard let path = Self.path(of: entry), !have.contains(path) else { continue }
            current.insert(entry, at: min(index, current.count)); have.insert(path); changed = true
        }
        if changed { try save(current) }
        pending.removeAll(); generation += 1
    }
    private func save(_ entries: [[String: Any]]) throws { try system.write(entries); try system.restart() }
}
