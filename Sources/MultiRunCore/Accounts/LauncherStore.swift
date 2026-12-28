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
        guard LSRegisterURL(application as CFURL, true) == noErr else { throw CocoaError(.fileWriteUnknown) }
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
        self.application = application; self.arguments = arguments; self.environment = environment
        self.icon = icon; self.copyDirectory = copyDirectory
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
        self.root = root; self.system = system; self.openCommand = openCommand
    }

    private static func bounded(_ name: String, bytes: Int) -> String {
        var result = ""
        for character in name {
            guard result.utf8.count + String(character).utf8.count <= bytes else { break }
            result.append(character)
        }
        return result
    }

    public static func fileName(_ name: String) -> String {
        let cleaned = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let trimmed = String(String.UnicodeScalarView(cleaned)).replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = bounded(trimmed, bytes: 180).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return (base.isEmpty ? L("Multi-run 分身", "Multi-run Profile") : base) + ".app"
    }

    static func isReservedName(_ name: String) -> Bool {
        ClientSpec.isOfficialApplicationName(name) || ClientSpec.isOfficialApplicationName(fileName(name))
            || ["multi-run.app", "multi-run.app.app"].contains(fileName(name).lowercased())
    }

    private static func bundleIdentifier(_ id: UUID) -> String { "dev.multirun.launcher." + id.uuidString.lowercased() }

    public static func profileID(at app: URL) -> UUID? {
        guard app.pathExtension.lowercased() == "app",
              FileSafety.info(app).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              FileSafety.info(app.appendingPathComponent("Contents")).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              FileSafety.info(app.appendingPathComponent("Contents/Info.plist")).map({ $0.st_mode & S_IFMT == S_IFREG }) == true,
              let info = ClientLocator.info(app),
              let raw = info["MRProfileID"] as? String, let id = UUID(uuidString: raw),
              info["CFBundleIdentifier"] as? String == bundleIdentifier(id),
              info["CFBundleExecutable"] as? String == "launch",
              info["CFBundlePackageType"] as? String == "APPL",
              info["CFBundleVersion"] as? String == "1",
              info["LSUIElement"] as? Bool == true,
              info["CFBundleIconFile"] as? String == "icon",
              info["MRStamp"] is String else { return nil }
        return id
    }

    public func installed() throws -> [UUID: [URL]] {
        guard try FileSafety.exists(root) else { return [:] }
        try FileSafety.require(root, type: S_IFDIR)
        var result: [UUID: [URL]] = [:]
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).sorted(by: { $0.path < $1.path }) {
            if let id = Self.profileID(at: url) { result[id, default: []].append(url) }
        }
        return result
    }

    public func script(for definition: LauncherDefinition) -> String {
        let quote = SystemCommands.quote
        let open = quote(openCommand.path)
        let link = quote("multirun://open?profile=" + definition.id.uuidString)
        var lines = ["#!/bin/sh", "unset " + TerminalSession.accountVariables.joined(separator: " "),
                     "if \(open) -g \(link); then exit 0; fi", "application=\(quote(definition.application.path))"]
        if let directory = definition.copyDirectory {
            let copies = quote(directory.path)
            lines += ["if [ -d \(copies) ] && [ ! -L \(copies) ]; then",
                      "  for candidate in \(copies)/*.[aA][pP][pP]; do",
                      "    if [ -d \"$candidate\" ] && [ ! -L \"$candidate\" ]; then application=$candidate; break; fi",
                      "  done", "fi"]
        }
        var command = "exec \(open) -n -a \"$application\""
        for key in definition.environment.keys.sorted() { command += " --env " + quote(key + "=" + definition.environment[key]!) }
        if !definition.arguments.isEmpty { command += " --args " + definition.arguments.map(quote).joined(separator: " ") }
        return (lines + [command]).joined(separator: "\n") + "\n"
    }

    private struct Plan {
        let definition: LauncherDefinition
        let target: URL
        let previous: URL?
        let script: String
        let stamp: String
    }

    private struct Staged {
        let plan: Plan
        let package: URL
    }

    private func nameKey(_ url: URL) -> String {
        url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
    }

    private func notice(_ file: URL, _ error: Error) -> String {
        L("无法生成启动器 \(file.lastPathComponent)：\(error.localizedDescription)", "Couldn’t create the launcher \(file.lastPathComponent): \(error.localizedDescription)")
    }

    private func occupied(_ file: URL) -> String {
        L("启动器名称被其他文件占用：\(file.lastPathComponent)。请换个名称。", "Another file already uses the launcher name \(file.lastPathComponent). Choose another name.")
    }

    public func sync(_ desired: [LauncherDefinition], preserving: Set<UUID> = []) throws -> LauncherSyncResult {
        if !(try FileSafety.exists(root)) && desired.isEmpty { return LauncherSyncResult() }
        if try FileSafety.exists(root) { try FileSafety.require(root, type: S_IFDIR) }
        else { try FileSafety.privateDirectory(root) }
        return try AccountsPartialDirectory.withRootLock(root) { try synchronize(desired, preserving: preserving) }
    }

    private func synchronize(_ desired: [LauncherDefinition], preserving: Set<UUID>) throws -> LauncherSyncResult {
        var result = LauncherSyncResult()
        let installed = try installed()
        let wanted = Set(desired.map(\.id)).union(preserving)
        for (id, urls) in installed where !wanted.contains(id) {
            for url in urls { removeOwned(url, id: id, result: &result) }
        }
        let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var existingByName: [String: URL] = [:]
        for child in children { existingByName[nameKey(child)] = child }
        var assigned: Set<String> = []
        var plans: [Plan] = []
        for definition in desired where !preserving.contains(definition.id) {
            let id = definition.id
            let custom = definition.launcherName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = custom.isEmpty ? ClientSpec(definition.client).title + " " + definition.name : custom
            let filename = Self.fileName(name)
            let target = root.appendingPathComponent(filename, isDirectory: true)
            guard !Self.isReservedName(name) else {
                result.notices.append(L("启动器不能和官方 App 同名：\(name)。请重新命名。", "A launcher can’t have the same name as the official app: \(name). Rename it."))
                continue
            }
            var chosen = target
            var number = 2
            let base = Self.bounded(target.deletingPathExtension().lastPathComponent, bytes: 160)
            while assigned.contains(nameKey(chosen)) {
                chosen = root.appendingPathComponent("\(base) \(number).app", isDirectory: true); number += 1
            }
            if let file = existingByName[nameKey(chosen)],
               Self.profileID(at: file).map({ wanted.contains($0) && !preserving.contains($0) }) != true {
                result.notices.append(occupied(chosen)); continue
            }
            assigned.insert(nameKey(chosen))
            let urls = installed[id] ?? []
            let previous = urls.first { $0.path == chosen.path } ?? urls.first
            let script = script(for: definition)
            // 每段独立散列，避免边界歧义。
            let parts = [Data(chosen.lastPathComponent.utf8), Data(script.utf8), definition.icon]
            let stamp = SHA256.hash(data: Data(parts.flatMap { SHA256.hash(data: $0) })).map { String(format: "%02x", $0) }.joined()
            plans.append(Plan(definition: definition, target: chosen, previous: previous, script: script, stamp: stamp))
        }

        // 先处理多余的自有包，使它们的名称可以交给其他配置。
        for plan in plans {
            for duplicate in installed[plan.definition.id] ?? [] where duplicate.path != plan.previous?.path {
                removeOwned(duplicate, id: plan.definition.id, result: &result)
            }
        }
        var staged: [Staged] = []
        for plan in plans {
            if let previous = plan.previous, previous.path == plan.target.path, matches(plan, at: previous) {
                result.applications[plan.definition.id] = previous
                continue
            }
            let package = root.appendingPathComponent(".new-\(UUID().uuidString).app")
            do {
                try build(plan, at: package)
                staged.append(Staged(plan: plan, package: package))
            } catch {
                try? fm.removeItem(at: package)
                result.notices.append(notice(plan.target, error))
            }
        }
        defer { for item in staged { try? fm.removeItem(at: item.package) } }
        // 名称交换属于同一次发布；无关联的启动器可独立完成。
        var remaining = staged
        while let first = remaining.first {
            var group = [first]
            remaining.removeFirst()
            var index = 0
            while index < group.count {
                let item = group[index]
                let coupled = remaining.filter { other in
                    item.plan.previous.map { nameKey($0) == nameKey(other.plan.target) } == true ||
                    other.plan.previous.map { nameKey($0) == nameKey(item.plan.target) } == true
                }
                group += coupled
                let ids = Set(coupled.map { $0.plan.definition.id })
                remaining.removeAll { ids.contains($0.plan.definition.id) }
                index += 1
            }
            publish(group, result: &result)
        }

        for (id, urls) in installed where wanted.contains(id) {
            let candidates = urls.filter { Self.profileID(at: $0) == id }
            if result.applications[id] == nil { result.applications[id] = candidates.first }
            if let keep = result.applications[id] {
                for duplicate in candidates where duplicate.path != keep.path {
                    removeOwned(duplicate, id: id, result: &result)
                }
            }
        }
        return result
    }

    private func matches(_ plan: Plan, at app: URL) -> Bool {
        let executable = app.appendingPathComponent("Contents/MacOS/launch")
        let icon = app.appendingPathComponent("Contents/Resources/icon.icns")
        for file in [executable, icon] {
            guard FileSafety.info(file.deletingLastPathComponent()).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
                  FileSafety.info(file).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else { return false }
        }
        return ClientLocator.info(app)?["MRStamp"] as? String == plan.stamp
            && (try? Data(contentsOf: executable)) == Data(plan.script.utf8)
            && (try? Data(contentsOf: icon)) == plan.definition.icon
            && fm.isExecutableFile(atPath: executable.path)
    }

    private func build(_ plan: Plan, at app: URL) throws {
        let contents = app.appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("MacOS/launch")
        let icon = contents.appendingPathComponent("Resources/icon.icns")
        try FileSafety.privateDirectory(app)
        try FileSafety.privateDirectory(contents)
        try FileSafety.privateDirectory(executable.deletingLastPathComponent())
        try FileSafety.privateDirectory(icon.deletingLastPathComponent())
        let id = plan.definition.id
        let name = plan.target.deletingPathExtension().lastPathComponent
        let info: [String: Any] = ["CFBundleName": name, "CFBundleDisplayName": name, "CFBundleIdentifier": Self.bundleIdentifier(id),
                                  "CFBundleExecutable": "launch", "CFBundleIconFile": "icon", "CFBundlePackageType": "APPL",
                                  "CFBundleVersion": "1", "LSUIElement": true, "MRProfileID": id.uuidString, "MRStamp": plan.stamp]
        try FileSafety.atomicWrite(PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0), to: contents.appendingPathComponent("Info.plist"))
        try FileSafety.atomicWrite(Data(plan.script.utf8), to: executable)
        guard chmod(executable.path, 0o755) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try FileSafety.atomicWrite(plan.definition.icon, to: icon)
    }

    private func publish(_ group: [Staged], result: inout LauncherSyncResult) {
        var backups: [(original: URL, backup: URL)] = []
        var published: [Staged] = []
        do {
            for item in group {
                guard let old = item.plan.previous else { continue }
                guard Self.profileID(at: old) == item.plan.definition.id else { throw CocoaError(.fileWriteUnknown) }
                let backup = root.appendingPathComponent(".old-\(UUID().uuidString).app")
                try fm.moveItem(at: old, to: backup)
                backups.append((old, backup))
            }
            for item in group {
                let target = item.plan.target
                guard !(try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)).contains(where: { nameKey($0) == nameKey(target) }) else {
                    throw MultiRunError(occupied(target))
                }
                guard Self.profileID(at: item.package) == item.plan.definition.id else { throw CocoaError(.fileWriteUnknown) }
                try fm.moveItem(at: item.package, to: target)
                published.append(item)
            }
        } catch {
            for item in published.reversed() where Self.profileID(at: item.plan.target) == item.plan.definition.id {
                try? fm.moveItem(at: item.plan.target, to: item.package)
            }
            for backup in backups.reversed() { try? fm.moveItem(at: backup.backup, to: backup.original) }
            for item in group { result.notices.append(notice(item.plan.target, error)) }
            return
        }
        for item in group {
            let plan = item.plan
            result.applications[plan.definition.id] = plan.target
            if let old = plan.previous {
                if old.path != plan.target.path { result.moved.append((old, plan.target)) }
                result.rewritten.append(plan.target)
            }
            do { try system.register(plan.target) }
            catch {
                result.notices.append(L("启动器已生成，但系统登记失败，请稍后重试。", "The launcher was created, but macOS couldn’t register it. Try again in a moment."))
            }
        }
        for backup in backups {
            do { try fm.removeItem(at: backup.backup) }
            catch { result.notices.append(L("新启动器已就位，旧启动器暂时无法清理：\(backup.backup.path)。请稍后重试。", "The new launcher is in place, but the old one couldn’t be removed: \(backup.backup.path). Try again later.")) }
        }
    }

    private func removeOwned(_ url: URL, id: UUID, result: inout LauncherSyncResult) {
        guard Self.profileID(at: url) == id else { return }
        do { try fm.removeItem(at: url); result.removed.append(url) }
        catch { result.notices.append(notice(url, error)) }
    }
}
