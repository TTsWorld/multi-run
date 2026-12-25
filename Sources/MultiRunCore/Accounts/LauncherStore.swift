// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import CoreServices
import CryptoKit
import Darwin

public protocol LauncherSystem {
    func register(_ application: URL) throws
}

public struct MacLauncherSystem: LauncherSystem {
    public init() {}
    public func register(_ application: URL) throws {
        guard LSRegisterURL(application as CFURL, true) == noErr else { throw MultiRunError(L("启动器已生成，但系统登记失败，请稍后重试。", "The launcher was created, but macOS couldn’t register it. Try again in a moment.")) }
    }
}

public struct RecordingLauncherSystem: LauncherSystem {
    private let recorder: SystemCallRecorder
    public init(recorder: SystemCallRecorder) { self.recorder = recorder }
    public func register(_ application: URL) throws { recorder.record("launcher.register", [application.path]) }
}

public struct LauncherDefinition {
    public let id: UUID
    public let client: ClientKind
    public let name: String
    public let launcherName: String?
    public let application: URL
    public let arguments: [String]
    public let environment: [String: String]
    public let icon: Data
    public let copyDirectory: URL?
    public init(id: UUID, client: ClientKind, name: String, launcherName: String? = nil, application: URL,
                arguments: [String], environment: [String: String], icon: Data, copyDirectory: URL? = nil) {
        self.id = id; self.client = client; self.name = name; self.launcherName = launcherName
        self.application = application; self.arguments = arguments; self.environment = environment; self.icon = icon
        self.copyDirectory = copyDirectory
    }
}

public struct LauncherSyncResult {
    public var applications: [UUID: URL] = [:]
    public var moved: [(from: URL, to: URL)] = []
    public var removed: [URL] = []
    public var rewritten: [URL] = []
    public var notices: [String] = []
}

public struct LauncherStore {
    public let root: URL
    private let system: LauncherSystem
    private let openCommand: URL
    private let fm = FileManager.default
    public init(root: URL, system: LauncherSystem, openCommand: URL = URL(fileURLWithPath: "/usr/bin/open")) {
        self.root = root; self.openCommand = openCommand; self.system = system
    }

    public static func fileName(_ name: String) -> String {
        var clean = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while clean.utf8.count > 180 { clean.removeLast() }
        return (clean.isEmpty ? L("Multi-run 分身", "Multi-run Profile") : clean) + ".app"
    }

    public static func profileID(at app: URL) -> UUID? {
        guard FileSafety.info(app).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              let info = ClientLocator.info(app), let text = info["MRProfileID"] as? String,
              let id = UUID(uuidString: text), info["CFBundleIdentifier"] as? String == "dev.multirun.launcher." + id.uuidString.lowercased(),
              info["MRStamp"] is String else { return nil }
        return id
    }

    public func installed() throws -> [UUID: [URL]] {
        guard try FileSafety.exists(root) else { return [:] }
        try FileSafety.require(root, type: S_IFDIR)
        var result: [UUID: [URL]] = [:]
        for app in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard app.pathExtension.lowercased() == "app", let id = Self.profileID(at: app) else { continue }
            result[id, default: []].append(app)
        }
        return result
    }

    public func script(for definition: LauncherDefinition) -> String {
        let command = SystemCommands.quote(openCommand.path)
        let link = "multirun://open?profile=" + definition.id.uuidString
        var selection = "application=\(SystemCommands.quote(definition.application.path))\n"
        if let directory = definition.copyDirectory {
            selection += "for candidate in \(SystemCommands.quote(directory.path))/*.app; do\n  [ -d \"$candidate\" ] || continue\n  application=$candidate\n  break\ndone\n"
        }
        var parts = [command, "-n", "-a", "\"$application\""]
        for key in definition.environment.keys.sorted() { parts += ["--env", SystemCommands.quote(key + "=" + definition.environment[key]!)] }
        if !definition.arguments.isEmpty { parts += ["--args"] + definition.arguments.map(SystemCommands.quote) }
        let fallback = parts.joined(separator: " ")
        let clean = "unset " + TerminalSession.accountVariables.map(SystemCommands.quote).joined(separator: " ") + "\n"
        return "#!/bin/sh\n" + clean + command + " -g " + SystemCommands.quote(link) + " 2>/dev/null && exit 0\n" + selection + "exec " + fallback + "\n"
    }

    public func sync(_ desired: [LauncherDefinition], preserving: Set<UUID> = []) throws -> LauncherSyncResult {
        var result = LauncherSyncResult()
        var have = try installed()
        let ids = Set(desired.map(\.id)).union(preserving)
        for id in preserving { result.applications[id] = have[id]?.first }
        for (id, apps) in have where !ids.contains(id) {
            for app in apps { try fm.removeItem(at: app); result.removed.append(app) }
            have[id] = nil
        }
        guard !desired.isEmpty else { return result }
        try FileSafety.privateDirectory(root)
        var taken = ClientSpec.officialApplicationNames.union(["multi-run.app"])
        var destinations: [UUID: URL] = [:]
        for definition in desired {
            let custom = definition.launcherName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = custom.flatMap { $0.isEmpty ? nil : $0 } ?? "\(ClientSpec(definition.client).title) \(definition.name)"
            let initial = Self.fileName(base)
            guard !ClientSpec.isOfficialApplicationName(base), !ClientSpec.isOfficialApplicationName(initial) else {
                result.notices.append(L("启动器不能和官方 App 同名：\(base)。请重新命名。", "A launcher can’t have the same name as the official app: \(base). Rename it.")); continue
            }
            var name = initial, number = 2
            var numberedBase = String(initial.dropLast(4))
            while numberedBase.utf8.count > 160 { numberedBase.removeLast() }
            while taken.contains(name.lowercased()) { name = Self.fileName(numberedBase + " \(number)"); number += 1 }
            taken.insert(name.lowercased()); destinations[definition.id] = root.appendingPathComponent(name)
        }
        // 先把要改名的全部挪开，两个账号交换名字也不会互相占位。
        var origins: [UUID: URL] = [:], current: [UUID: URL] = [:]
        for definition in desired {
            guard let target = destinations[definition.id], let apps = have[definition.id] else { continue }
            let app = apps.first(where: { $0 == target }) ?? apps.sorted { $0.path < $1.path }.first!
            for duplicate in apps where duplicate != app { try fm.removeItem(at: duplicate); result.removed.append(duplicate) }
            current[definition.id] = app
            if app != target {
                let aside = root.appendingPathComponent(".move-\(UUID().uuidString).app")
                try fm.moveItem(at: app, to: aside); current[definition.id] = aside; origins[definition.id] = app
            }
        }
        for definition in desired {
            guard let target = destinations[definition.id] else { continue }
            let old = current[definition.id]
            let stamp = try stamp(definition, name: target.lastPathComponent)
            if old == target, ClientLocator.info(target)?["MRStamp"] as? String == stamp {
                result.applications[definition.id] = target; continue
            }
            if try FileSafety.exists(target), old != target {
                result.notices.append(L("启动器名称被其他文件占用：\(target.lastPathComponent)。请换个名称。", "Another file already uses the launcher name \(target.lastPathComponent). Choose another name."))
                if let old, let origin = origins[definition.id], !(try FileSafety.exists(origin)) { try fm.moveItem(at: old, to: origin); result.applications[definition.id] = origin }
                continue
            }
            let temporary = root.appendingPathComponent(".new-\(UUID().uuidString).app")
            var backup: URL? = old != target ? old : nil
            do {
                try build(definition, name: target.deletingPathExtension().lastPathComponent, stamp: stamp, at: temporary)
                if let old {
                    if old == target {
                        let aside = root.appendingPathComponent(".old-\(UUID().uuidString).app")
                        try fm.moveItem(at: old, to: aside); backup = aside
                    } else { backup = old }
                }
                try fm.moveItem(at: temporary, to: target)
                result.applications[definition.id] = target
                if let origin = origins[definition.id] { result.moved.append((origin, target)) }
                if old != nil { result.rewritten.append(target) }
                if let backup {
                    do { try fm.removeItem(at: backup) }
                    catch { result.notices.append(L("新启动器已就位，旧启动器暂时无法清理：\(backup.path)。请稍后重试。", "The new launcher is in place, but the old one couldn’t be removed: \(backup.path). Try again later.")) }
                }
                do { try system.register(target) }
                catch { result.notices.append(error.localizedDescription) }
            } catch {
                try? fm.removeItem(at: temporary)
                if let backup {
                    let back = origins[definition.id] ?? target
                    if !(try FileSafety.exists(back)) { try? fm.moveItem(at: backup, to: back); result.applications[definition.id] = back }
                } else if let old, try FileSafety.exists(old) { result.applications[definition.id] = old }
                result.notices.append(L("无法生成启动器 \(target.lastPathComponent)：\(error.localizedDescription)", "Couldn’t create the launcher \(target.lastPathComponent): \(error.localizedDescription)"))
            }
        }
        return result
    }

    private func stamp(_ definition: LauncherDefinition, name: String) throws -> String {
        let values: [String: Any] = ["format": 1, "name": name, "script": script(for: definition), "icon": definition.icon.base64EncodedString()]
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private func build(_ definition: LauncherDefinition, name: String, stamp: String, at app: URL) throws {
        let contents = app.appendingPathComponent("Contents")
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleName": name, "CFBundleDisplayName": name, "CFBundleIdentifier": "dev.multirun.launcher." + definition.id.uuidString.lowercased(),
                                   "CFBundleExecutable": "launch", "CFBundleIconFile": "icon", "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSUIElement": true,
                                   "MRProfileID": definition.id.uuidString, "MRStamp": stamp]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let executable = contents.appendingPathComponent("MacOS/launch")
        try Data(script(for: definition).utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try definition.icon.write(to: contents.appendingPathComponent("Resources/icon.icns"))
    }
}
