import Foundation
import Darwin

public struct PreparedUpdate: Codable, Equatable, Sendable {
    public let token: UUID
    public let version: String
    public let target: URL
    public let folder: URL
    public var backup: URL { folder.appendingPathComponent("unpacked/MultiRun.app") }
    public var confirmation: URL { folder.appendingPathComponent("confirmed") }
    public var watcher: URL { folder.appendingPathComponent("watcher") }
    public var launching: URL { folder.appendingPathComponent("launching") }
    public var script: URL { folder.appendingPathComponent("restart.sh") }
    public var cancellation: URL { folder.appendingPathComponent("cancelled") }
    public let restart: Bool

    public init(token: UUID, version: String, target: URL, folder: URL, restart: Bool = true) {
        self.token = token; self.version = version; self.target = target; self.folder = folder
        self.restart = restart
    }

    private static func updates(_ support: URL) -> URL { support.appendingPathComponent("Updates") }
    public static func manifest(support: URL) -> URL { updates(support).appendingPathComponent("pending.json") }
    private static func offline(_ support: URL) -> URL { updates(support).appendingPathComponent("offline.json") }
    private static func invalidRecord() -> MultiRunError {
        MultiRunError(L("更新恢复记录不正确，已停止更新。请检查 Updates 目录。", "The update recovery record is invalid, so the update was stopped. Check the Updates folder."))
    }

    func validateLocation(support: URL) throws {
        let root = Self.updates(support)
        let expected = root.appendingPathComponent(token.uuidString)
        guard folder.isFileURL, target.isFileURL, target.pathExtension == "app", UpdateVersion.valid(version),
              folder.standardizedFileURL.path == expected.standardizedFileURL.path,
              FileSafety.realPath(folder) == FileSafety.realPath(root) + "/" + token.uuidString,
              !UpdateConfiguration.contains(target, in: folder), !FileSafety.samePath(target, folder) else { throw Self.invalidRecord() }
        try FileSafety.require(root, type: S_IFDIR)
        if try FileSafety.exists(folder) { try FileSafety.require(folder, type: S_IFDIR) }
    }

    public func save(support: URL) throws {
        try FileSafety.privateDirectory(Self.updates(support))
        try validateLocation(support: support)
        try FileSafety.atomicWrite(JSONEncoder().encode(self), to: Self.manifest(support: support))
    }

    private static func read(_ file: URL, support: URL) throws -> PreparedUpdate? {
        guard try FileSafety.exists(updates(support)) else { return nil }
        try FileSafety.require(updates(support), type: S_IFDIR)
        guard try FileSafety.exists(file) else { return nil }
        try FileSafety.require(file, type: S_IFREG)
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        try value.validateLocation(support: support)
        return value
    }

    public static func load(support: URL) throws -> PreparedUpdate? { try read(manifest(support: support), support: support) }

    static func lock(support: URL) throws -> FileLock {
        try FileSafety.privateDirectory(support)
        return try FileLock(url: support.appendingPathComponent("update.lock"))
    }

    private func matches(_ app: URL) -> Bool { FileSafety.samePath(target, app) }
    private func confirmed() -> Bool { Self.marker(confirmation) == token.uuidString }
    private static func marker(_ url: URL) -> String? {
        guard FileSafety.info(url).map({ $0.st_mode & S_IFMT == S_IFREG && $0.st_size <= 4096 }) == true else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func watcherIsAlive(_ isAlive: (ProcessIdentity) -> Bool) -> Bool {
        guard let value = Self.marker(watcher) else { return false }
        let fields = value.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 2, let pid = Int32(fields[0]), pid > 1,
              let seconds = Int64(fields[1]), seconds > 0 else { return false }
        return isAlive(ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: Double(seconds))))
    }

    static func record(_ process: ProcessIdentity) -> String {
        guard process.pid > 1, let date = process.startedAt,
              let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.down)), seconds > 0 else { return "" }
        return "\(process.pid)|\(seconds)"
    }

    public static func alive(_ process: ProcessIdentity) -> Bool {
        guard process.pid > 1, let actual = ProcessInspector.identity(pid: process.pid),
              !record(process).isEmpty else { return false }
        return record(actual) == record(process)
    }

    private func remove(record: URL) throws {
        // 先解除事务记录，避免已完成的交换被再次恢复。
        try FileManager.default.removeItem(at: record)
        if try FileSafety.exists(folder) { try FileManager.default.removeItem(at: folder) }
    }

    public static func confirmLaunch(support: URL, app: URL, version: String, isAlive: (ProcessIdentity) -> Bool = PreparedUpdate.alive) async throws {
        while true {
            do { try confirmLaunchIfAvailable(support: support, app: app, version: version, isAlive: isAlive); return }
            catch FileLockFailure.busy { try await Task.sleep(nanoseconds: 100_000_000) }
        }
    }

    public static func confirmLaunchIfAvailable(support: URL, app: URL, version: String, isAlive: (ProcessIdentity) -> Bool = PreparedUpdate.alive) throws {
        let held = try lock(support: support)
        defer { withExtendedLifetime(held) {} }
        for file in [manifest(support: support), offline(support)] {
            guard let update = try read(file, support: support), update.matches(app), update.version == version,
                  bundleVersion(app) == version else { continue }
            if update.restart && update.watcherIsAlive(isAlive) {
                try FileSafety.atomicWrite(Data(update.token.uuidString.utf8), to: update.confirmation)
            } else {
                try update.remove(record: file)
            }
        }
    }

    public static func beginLaunch(support: URL, app: URL, version: String, process: ProcessIdentity) throws {
        guard let update = try load(support: support), update.restart, update.matches(app), update.version == version,
              !update.confirmed(), !record(process).isEmpty else { return }
        do { try FileSafety.atomicWrite(Data(record(process).utf8), to: update.launching) }
        catch {
            // 看守可能在读取记录后已经完成清理。
            guard try load(support: support)?.token == update.token else { return }
            throw error
        }
    }

    static func bundleVersion(_ app: URL) -> String? {
        let contents = app.appendingPathComponent("Contents"), info = contents.appendingPathComponent("Info.plist")
        guard FileSafety.info(app).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              FileSafety.info(contents).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              FileSafety.info(info).map({ $0.st_mode & S_IFMT == S_IFREG }) == true,
              let data = try? Data(contentsOf: info),
              let values = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let version = values["CFBundleShortVersionString"] as? String, UpdateVersion.valid(version) else { return nil }
        return version
    }

    private static func recoveryLog(_ message: String, support: URL) {
        Log.write(message)
        Log.write(message, to: support.appendingPathComponent("update-recovery.log"))
    }

    private static func preserveInterrupted(_ pending: URL, support: URL) throws -> String {
        let interrupted = updates(support).appendingPathComponent("interrupted.json")
        if try FileSafety.exists(interrupted) {
            try FileManager.default.moveItem(at: interrupted, to: updates(support).appendingPathComponent("interrupted-\(UUID().uuidString).json"))
        }
        try FileManager.default.moveItem(at: pending, to: interrupted)
        let message = L("更新备份不完整，已解除更新等待，请检查 Updates 目录。", "The update backup is incomplete, so Multi-run stopped waiting for it. Check the Updates folder.")
        recoveryLog(message, support: support)
        return message
    }

    public static func reconcile(support: URL, app: URL, version: String, replace: (URL, URL) throws -> Void,
                                 isAlive: (ProcessIdentity) -> Bool = PreparedUpdate.alive) throws -> String? {
        let held = try lock(support: support)
        defer { withExtendedLifetime(held) {} }
        return try reconcileLocked(support: support, app: app, version: version, replace: replace, isAlive: isAlive)
    }

    static func reconcileLocked(support: URL, app: URL, version: String, replace: (URL, URL) throws -> Void,
                                isAlive: (ProcessIdentity) -> Bool) throws -> String? {
        let pending = manifest(support: support)
        let update: PreparedUpdate
        do {
            guard let found = try load(support: support) else { return nil }
            update = found
        } catch {
            try FileSafety.require(updates(support), type: S_IFDIR)
            let quarantine = updates(support).appendingPathComponent("pending-invalid-\(UUID().uuidString).json")
            try FileManager.default.moveItem(at: pending, to: quarantine)
            let message = L("更新记录无法读取，已保留备份记录，请检查 Updates 目录。", "The update record can’t be read. A backup of the record was kept. Check the Updates folder.")
            recoveryLog(message, support: support)
            return message
        }
        guard update.matches(app), !update.watcherIsAlive(isAlive) else { return nil }
        let installed = bundleVersion(update.target)
        guard installed != nil else { return try preserveInterrupted(pending, support: support) }
        let unpacked = update.backup.deletingLastPathComponent()
        let previous = FileSafety.info(unpacked).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true ? bundleVersion(update.backup) : nil
        if update.confirmed() || installed != update.version || previous == update.version || (update.restart && version == update.version) {
            try update.remove(record: pending)
            recoveryLog(L("已清理中断的更新记录。", "Cleaned up an interrupted update record."), support: support)
            return nil
        }
        guard previous != nil,
              let info = ClientLocator.info(update.backup),
              info["CFBundleIdentifier"] as? String == "dev.multirun.app",
              (try? UpdatePackageInstaller.requireExecutable(in: update.backup.appendingPathComponent("Contents"),
                                                            name: info["CFBundleExecutable"] as? String)) != nil else {
            return try preserveInterrupted(pending, support: support)
        }
        if !update.restart {
            let file = offline(support)
            if let prior = try read(file, support: support) {
                guard prior.matches(app) else { throw invalidRecord() }
                try prior.remove(record: file)
            }
            try FileManager.default.moveItem(at: pending, to: file)
            recoveryLog(L("离线更新已完成，旧版本保留至下次启动确认。", "The offline update is done. The previous version is kept until the next launch confirms it."), support: support)
            return nil
        }
        try replace(update.target, update.backup)
        try update.remove(record: pending)
        recoveryLog(L("更新未确认且恢复进程已结束，已还原旧版本", "Update not confirmed and the recovery process has ended; restored the previous version"), support: support)
        return L("更新没有完成启动确认，已恢复旧版本，请重新打开 Multi-run。", "The update didn’t finish starting, so the previous version was restored. Open Multi-run again.")
    }

    static func removeOffline(support: URL, app: URL) throws {
        let file = offline(support)
        if let update = try read(file, support: support), update.matches(app) { try update.remove(record: file) }
    }
}

@MainActor public protocol UpdateRelaunching: AnyObject {
    func schedule(_ update: PreparedUpdate, support: URL, parentPID: Int32, showWindow: Bool) throws
}

@MainActor public final class RecordingUpdateRelauncher: UpdateRelaunching {
    public var failure: String?
    private let recorder: SystemCallRecorder
    public init(recorder: SystemCallRecorder) { self.recorder = recorder }
    public func schedule(_ update: PreparedUpdate, support: URL, parentPID: Int32, showWindow: Bool) throws {
        recorder.record("update.relaunch", [update.target.path, update.backup.path, update.confirmation.path, String(parentPID)] + (showWindow ? ["--show-window"] : []))
        if let failure { throw MultiRunError(failure) }
    }
}

@MainActor public final class SystemUpdateRelauncher: UpdateRelaunching {
    let relaunchEnvironment: [String: String]
    public init(relaunchEnvironment: [String: String] = [:]) { self.relaunchEnvironment = relaunchEnvironment }

    public func schedule(_ update: PreparedUpdate, support: URL, parentPID: Int32, showWindow: Bool) throws {
        try FileSafety.atomicWrite(Data(Self.script(update, support: support, parentPID: parentPID, relaunchEnvironment: relaunchEnvironment, showWindow: showWindow).utf8), to: update.script)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [update.script.path]
        task.standardInput = FileHandle.nullDevice; task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
        try task.run()
        do {
            guard let identity = ProcessInspector.identity(pid: task.processIdentifier), !PreparedUpdate.record(identity).isEmpty else {
                throw MultiRunError(L("无法恢复中断的更新，请检查 Updates 目录。", "Couldn’t recover an interrupted update. Check the Updates folder."))
            }
            try FileSafety.atomicWrite(Data(PreparedUpdate.record(identity).utf8), to: update.watcher)
        } catch {
            if task.isRunning { task.terminate(); task.waitUntilExit() }
            throw error
        }
    }

    public nonisolated static func script(_ update: PreparedUpdate, support: URL, parentPID: Int32, commands: URL? = nil, confirmationSeconds: Int = 30,
                                          relaunchEnvironment: [String: String] = [:], showWindow: Bool = false) -> String {
        let q = SystemCommands.quote
        func command(_ path: String) -> String { q(commands?.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent).path ?? path) }
        let open = command("/usr/bin/open"), kill = command("/bin/kill"), sleep = command("/bin/sleep")
        let environment = relaunchEnvironment.keys.sorted().map { "--env " + q($0 + "=" + relaunchEnvironment[$0]!) }.joined(separator: " ")
        let launch = "\(open) -g -n \"$target\" \(environment) --args --update-restart" + (showWindow ? " --show-window" : "")
        let confirmationAttempts = min(max(0, confirmationSeconds), Int.max / 10) * 10
        return """
        #!/bin/sh
        umask 077
        target=\(q(update.target.path))
        backup=\(q(update.backup.path))
        folder=\(q(update.folder.path))
        pending=\(q(PreparedUpdate.manifest(support: support).path))
        confirmed=\(q(update.confirmation.path))
        launching=\(q(update.launching.path))
        cancelled=\(q(update.cancellation.path))
        failed=\(q(update.folder.appendingPathComponent("failed.app").path))
        log=\(q(support.appendingPathComponent("update-recovery.log").path))
        token=\(q(update.token.uuidString))
        parent=\(parentPID)
        owns_record() {
          [ "$(/usr/bin/plutil -extract token raw -o - "$pending" 2>/dev/null)" = "$token" ]
        }
        parent_alive() {
          [ "$parent" -gt 1 ] && \(kill) -0 "$parent" 2>/dev/null
        }
        same_process() {
          [ "$pid" -gt 1 ] 2>/dev/null && [ "$pid" != "$parent" ] || return 1
          started=$(TZ=UTC0 LC_ALL=C /bin/ps -p "$pid" -o lstart= 2>/dev/null) || return 1
          actual=$(TZ=UTC0 LC_ALL=C /bin/date -j -f '%a %b %e %T %Y' "$started" +%s 2>/dev/null) || return 1
          [ "$actual" = "$seconds" ]
        }
        stop_new() {
          [ -f "$launching" ] && [ ! -L "$launching" ] || return 0
          identity=$(/bin/cat "$launching")
          pid=${identity%%|*}
          seconds=${identity#*|}
          case "$pid" in ''|*[!0-9]*) return 0;; esac
          case "$seconds" in ''|*[!0-9]*) return 0;; esac
          same_process || return 0
          \(kill) -TERM "$pid" 2>/dev/null
          n=0
          while [ "$n" -lt 50 ] && same_process; do
            \(sleep) 0.1
            n=$((n+1))
          done
          if same_process; then
            \(kill) -KILL "$pid" 2>/dev/null
            n=0
            while [ "$n" -lt 10 ] && same_process; do
              \(sleep) 0.1
              n=$((n+1))
            done
          fi
        }
        write_log() {
          [ ! -L "$log" ] && { [ ! -e "$log" ] || [ -f "$log" ]; } || return
          printf '%s\n' "$1" >> "$log"
        }
        clean() {
          owns_record && /bin/rm -f "$pending"
          /bin/rm -rf "$folder"
        }
        confirmed_launch() {
          [ -f "$confirmed" ] && [ ! -L "$confirmed" ] && [ "$(/bin/cat "$confirmed")" = "$token" ]
        }
        owns_record || exit 0
        n=0
        while [ ! -e "$cancelled" ] && [ "$n" -lt 300 ] && parent_alive; do
          \(sleep) 0.1
          n=$((n+1))
        done
        reason=\(q(L("新版本未在 30 秒内确认启动", "The new version didn’t confirm it started within 30 seconds")))
        if [ -e "$cancelled" ]; then
          reason=\(q(L("退出已取消", "Quitting was canceled")))
        elif [ "$n" -ge 300 ] && parent_alive; then
          reason=\(q(L("旧进程在 30 秒内没有退出", "The old process didn’t quit within 30 seconds")))
        else
          \(launch)
          n=0
          while ! confirmed_launch && [ ! -e "$cancelled" ] && [ "$n" -lt \(confirmationAttempts) ]; do
            \(sleep) 0.1
            n=$((n+1))
          done
          if confirmed_launch; then clean; exit 0; fi
          if [ -e "$cancelled" ]; then reason=\(q(L("退出已取消", "Quitting was canceled"))); fi
        fi
        owns_record || exit 0
        stop_new
        if ! /bin/mv "$target" "$failed"; then
          write_log \(q(L("无法移开新版本，旧版本仍保留在 Updates 中，请手动恢复。", "Couldn’t move the new version aside. The previous version is still in Updates; restore it manually.")))
          exit 1
        fi
        if ! /bin/mv "$backup" "$target"; then
          /bin/mv "$failed" "$target"
          write_log \(q(L("更新回滚失败，旧版本仍保留在 Updates 中，请手动恢复。", "Couldn’t roll back the update. The previous version is still in Updates; restore it manually.")))
          exit 1
        fi
        write_log "$reason"\(q(L("，已恢复上一个版本。", ". Restored the previous version.")))
        owns_record && /bin/rm -f "$pending"
        n=0
        while [ ! -e "$cancelled" ] && parent_alive && [ "$n" -lt 300 ]; do
          \(sleep) 1
          n=$((n+1))
        done
        if [ -e "$cancelled" ]; then
          /bin/rm -rf "$folder"
          exit 0
        fi
        /bin/rm -rf "$folder"
        if [ "$n" -ge 300 ] && parent_alive; then
          write_log \(q(L("旧进程在额外 5 分钟内仍未退出，已停止看守，不会再打开应用。", "The old process still hadn’t quit after 5 more minutes. Stopped watching; the app won’t be reopened.")))
          exit 0
        fi
        [ ! -e "$pending" ] && \(launch)
        exit 0
        """
    }
}
