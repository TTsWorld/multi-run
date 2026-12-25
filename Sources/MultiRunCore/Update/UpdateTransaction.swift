// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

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
        self.token = token; self.version = version; self.target = target; self.folder = folder; self.restart = restart
    }
    public static func manifest(support: URL) -> URL { support.appendingPathComponent("Updates/pending.json") }
    public func save(support: URL) throws { try FileSafety.atomicWrite(try JSONEncoder().encode(self), to: Self.manifest(support: support)) }
    public static func load(support: URL) throws -> PreparedUpdate? {
        let file = manifest(support: support)
        guard try FileSafety.exists(file) else { return nil }
        try FileSafety.require(file, type: S_IFREG)
        let update = try JSONDecoder().decode(PreparedUpdate.self, from: Data(contentsOf: file))
        let expected = support.appendingPathComponent("Updates").appendingPathComponent(update.token.uuidString)
        guard FileSafety.samePath(update.folder, expected), update.folder.standardizedFileURL.path == expected.standardizedFileURL.path else {
            throw MultiRunError(L("更新恢复记录不正确，已停止更新。请检查 Updates 目录。", "The update recovery record is invalid, so the update was stopped. Check the Updates folder."))
        }
        return update
    }
    public static func confirmLaunch(support: URL, app: URL, version: String, isAlive: (ProcessIdentity) -> Bool = PreparedUpdate.alive) async throws {
        while true {
            do { try confirmLaunchIfAvailable(support: support, app: app, version: version, isAlive: isAlive); return }
            catch FileLockFailure.busy { try await Task.sleep(nanoseconds: 100_000_000) }
        }
    }
    public static func confirmLaunchIfAvailable(support: URL, app: URL, version: String, isAlive: (ProcessIdentity) -> Bool = PreparedUpdate.alive) throws {
        let lock = try FileLock(url: support.appendingPathComponent("update.lock"))
        defer { withExtendedLifetime(lock) {} }
        guard let update = try load(support: support) ?? offlineUpdate(support: support, app: app, version: version), FileSafety.samePath(update.target, app), update.version == version else { return }
        if update.restart { try markConfirmed(update, support: support) }
        if !update.restart || !workerAlive(update, isAlive: isAlive) { try clear(update, support: support) }
    }
    public static func reconcile(support: URL, app: URL, version: String, replace: (URL, URL) throws -> Void,
                                 isAlive: (ProcessIdentity) -> Bool = PreparedUpdate.alive) throws -> String? {
        try FileSafety.privateDirectory(support)
        let lock = try FileLock(url: support.appendingPathComponent("update.lock")); defer { withExtendedLifetime(lock) {} }
        return try reconcileLocked(support: support, app: app, version: version, replace: replace, isAlive: isAlive)
    }
    static func reconcileLocked(support: URL, app: URL, version: String, replace: (URL, URL) throws -> Void, isAlive: (ProcessIdentity) -> Bool) throws -> String? {
        let update: PreparedUpdate
        do { guard let loaded = try load(support: support) else { return nil }; update = loaded }
        catch {
            let file = manifest(support: support)
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("pending-invalid-" + UUID().uuidString + ".json"))
            }
            return L("更新记录无法读取，已保留备份记录，请检查 Updates 目录。", "The update record can’t be read. A backup of the record was kept. Check the Updates folder.")
        }
        let alive = workerAlive(update, isAlive: isAlive)
        // 看守还在时，由启动确认任务在就绪或正常退出时确认，核对记录本身不算确认。
        guard !alive else { return nil }
        if FileSafety.samePath(app, update.target), version == update.version {
            try clear(update, support: support)
            return nil
        }
        if !update.restart {
            try FileManager.default.moveItem(at: manifest(support: support), to: update.folder.appendingPathComponent("offline.json"))
            return L("离线更新已完成，旧版本保留至下次启动确认。", "The offline update is done. The previous version is kept until the next launch confirms it.")
        }
        let targetVersion = bundleVersion(update.target), backupVersion = bundleVersion(update.backup)
        let confirmed = (try? String(contentsOf: update.confirmation, encoding: .utf8)) == update.token.uuidString
        if confirmed || !FileSafety.samePath(app, update.target) || targetVersion != update.version || backupVersion == update.version {
            try clear(update, support: support); return L("已清理中断的更新记录。", "Cleaned up an interrupted update record.")
        }
        if backupVersion != nil {
            try replace(update.target, update.backup)
            try clear(update, support: support)
            Log.write(L("更新未确认且恢复进程已结束，已还原旧版本", "Update not confirmed and the recovery process has ended; restored the previous version"))
            return L("更新没有完成启动确认，已恢复旧版本，请重新打开 Multi-run。", "The update didn’t finish starting, so the previous version was restored. Open Multi-run again.")
        }
        try FileManager.default.moveItem(at: manifest(support: support), to: update.folder.appendingPathComponent("interrupted.json"))
        return L("更新备份不完整，已解除更新等待，请检查 Updates 目录。", "The update backup is incomplete, so Multi-run stopped waiting for it. Check the Updates folder.")
    }
    // 看守脚本用 ps 只能读到整秒，记录和核对都按整秒。
    static func record(_ process: ProcessIdentity) -> String {
        "\(process.pid)|\(process.startedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "")"
    }
    public static func alive(_ process: ProcessIdentity) -> Bool { ProcessInspector.identity(pid: process.pid).map { record($0) == record(process) } == true }
    private static func workerAlive(_ update: PreparedUpdate, isAlive: (ProcessIdentity) -> Bool) -> Bool {
        guard let text = try? String(contentsOf: update.watcher, encoding: .utf8) else { return false }
        let parts = text.split(separator: "|")
        guard parts.count == 2, let pid = Int32(parts[0]), let second = Int(parts[1]) else { return false }
        return isAlive(ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: Double(second))))
    }
    static func bundleVersion(_ app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
    private static func clear(_ update: PreparedUpdate, support: URL) throws {
        if FileManager.default.fileExists(atPath: update.folder.path) { try FileManager.default.removeItem(at: update.folder) }
        if (try? load(support: support))?.token == update.token { try FileManager.default.removeItem(at: manifest(support: support)) }
    }
    private static func markConfirmed(_ update: PreparedUpdate, support: URL) throws {
        if (try? String(contentsOf: update.confirmation, encoding: .utf8)) == update.token.uuidString { return }
        do { try FileSafety.atomicWrite(Data(update.token.uuidString.utf8), to: update.confirmation) }
        catch {
            // 看守可能刚清理已确认的事务，不能让重复确认阻断启动。
            if (try? load(support: support))?.token == update.token { throw error }
        }
    }
    static func removeOffline(support: URL, app: URL) throws {
        let root = support.appendingPathComponent("Updates")
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where UUID(uuidString: folder.lastPathComponent) != nil {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("offline.json")),
                  let update = try? JSONDecoder().decode(PreparedUpdate.self, from: data), update.token.uuidString == folder.lastPathComponent,
                  FileSafety.samePath(update.folder, folder), FileSafety.samePath(update.target, app) else { continue }
            try FileManager.default.removeItem(at: folder)
        }
    }
    private static func offlineUpdate(support: URL, app: URL, version: String) throws -> PreparedUpdate? {
        let root = support.appendingPathComponent("Updates")
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where UUID(uuidString: folder.lastPathComponent) != nil {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("offline.json")),
                  let update = try? JSONDecoder().decode(PreparedUpdate.self, from: data),
                  update.token.uuidString == folder.lastPathComponent, FileSafety.samePath(update.folder, folder), update.folder.standardizedFileURL.path == folder.standardizedFileURL.path,
                  FileSafety.samePath(update.target, app), update.version == version else { continue }
            return update
        }
        return nil
    }
    public static func beginLaunch(support: URL, app: URL, version: String, process: ProcessIdentity) throws {
        guard let update = try load(support: support), update.restart, FileSafety.samePath(update.target, app), update.version == version else { return }
        if (try? String(contentsOf: update.confirmation, encoding: .utf8)) == update.token.uuidString { return }
        do { try FileSafety.atomicWrite(Data(record(process).utf8), to: update.launching) }
        catch { if (try? load(support: support))?.token == update.token { throw error } }
    }
}

@MainActor public protocol UpdateRelaunching: AnyObject {
    func schedule(_ update: PreparedUpdate, support: URL, parentPID: Int32, showWindow: Bool) throws
}
@MainActor public final class RecordingUpdateRelauncher: UpdateRelaunching {
    private let recorder: SystemCallRecorder
    public var failure: String?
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
        let body = Self.script(update, support: support, parentPID: parentPID, relaunchEnvironment: relaunchEnvironment, showWindow: showWindow)
        try FileSafety.atomicWrite(Data(body.utf8), to: update.script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [update.script.path]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        if let child = ProcessInspector.identity(pid: process.processIdentifier) {
            try FileSafety.atomicWrite(Data(PreparedUpdate.record(child).utf8), to: update.watcher)
        }
    }
    public nonisolated static func script(_ update: PreparedUpdate, support: URL, parentPID: Int32, commands: URL? = nil, confirmationSeconds: Int = 30,
                                         relaunchEnvironment: [String: String] = [:], showWindow: Bool = false) -> String {
        func command(_ path: String) -> String { SystemCommands.quote(commands?.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent).path ?? path) }
        let environment = relaunchEnvironment.keys.sorted().map { " --env " + SystemCommands.quote($0 + "=" + relaunchEnvironment[$0]!) }.joined()
        // -g：重启不能抢走用户正在用的应用的焦点。
        let launch = command("/usr/bin/open") + " -g -n \"$app\"" + environment + " --args --update-restart" + (showWindow ? " --show-window" : "")
        // 脚本里的几处考虑：
        // 只结束这个新版本自己登记、且启动时间完全相同的进程；进程不在或读不出时间时 started 输出为空。
        // 两次移动中第二次失败时，先把新版本放回，避免留下没有 App 的路径。
        // 旧进程可能取消退出后重新更新（manifest 又出现），那时由新的看守打开新版本。
        return """
        #!/bin/sh
        set -eu
        app=\(SystemCommands.quote(update.target.path))
        backup=\(SystemCommands.quote(update.backup.path))
        folder=\(SystemCommands.quote(update.folder.path))
        confirmed=\(SystemCommands.quote(update.confirmation.path))
        launching=\(SystemCommands.quote(update.launching.path))
        cancelled=\(SystemCommands.quote(update.cancellation.path))
        manifest=\(SystemCommands.quote(PreparedUpdate.manifest(support: support).path))
        token=\(SystemCommands.quote(update.token.uuidString))
        logfile=\(SystemCommands.quote(support.appendingPathComponent("update-recovery.log").path))
        parentAlive=0
        reason='\(L("新版本未在 30 秒内确认启动", "The new version didn’t confirm it started within 30 seconds"))'
        i=0
        while [ \(parentPID) -gt 1 ] && \(command("/bin/kill")) -0 \(parentPID) 2>/dev/null; do
          if [ -f "$cancelled" ]; then parentAlive=1; reason='\(L("退出已取消", "Quitting was canceled"))'; break; fi
          if [ "$i" -ge 300 ]; then parentAlive=1; reason='\(L("旧进程在 30 秒内没有退出", "The old process didn’t quit within 30 seconds"))'; break; fi
          \(command("/bin/sleep")) 0.1
          i=$((i+1))
        done
        if [ -f "$cancelled" ]; then parentAlive=1; reason='\(L("退出已取消", "Quitting was canceled"))'; fi
        if [ "$parentAlive" = 0 ]; then \(launch) || :; fi
        i=0
        while [ "$parentAlive" = 0 ] && [ "$i" -lt \(max(0, confirmationSeconds) * 10) ]; do
          if [ -f "$confirmed" ] && [ "$(/bin/cat "$confirmed")" = "$token" ]; then
            /bin/rm -rf "$folder"
            /bin/rm -f "$manifest"
            exit 0
          fi
          \(command("/bin/sleep")) 0.1
          i=$((i+1))
        done
        if [ -f "$confirmed" ] && [ "$(/bin/cat "$confirmed")" = "$token" ]; then
          /bin/rm -rf "$folder"
          /bin/rm -f "$manifest"
          exit 0
        fi
        if [ -f "$launching" ]; then
          process=$(/bin/cat "$launching")
          pid=${process%%|*}; expected=${process#*|}
          case "$pid" in ''|*[!0-9]*) exit 1 ;; esac
          started() {
            value=$(TZ=UTC0 LC_ALL=C /bin/ps -o lstart= -p "$pid") || return 0
            TZ=UTC0 LC_ALL=C /bin/date -j -f '%a %b %e %T %Y' "$value" +%s 2>/dev/null || :
          }
          if [ -n "$expected" ] && [ "$(started)" = "$expected" ]; then
            \(command("/bin/kill")) -TERM "$pid" 2>/dev/null || :
            i=0
            while [ "$i" -lt 50 ]; do
              [ "$(started)" = "$expected" ] || break
              \(command("/bin/sleep")) 0.1
              i=$((i+1))
            done
            if [ "$(started)" = "$expected" ]; then \(command("/bin/kill")) -KILL "$pid" 2>/dev/null || :; fi
          fi
        fi
        if /bin/mv "$app" "$folder/failed.app"; then
          if /bin/mv "$backup" "$app"; then
            echo "${reason}\(L("，已恢复上一个版本。", ". Restored the previous version."))" >> "$logfile"
            /bin/rm -f "$manifest"
            i=0
            while [ "$parentAlive" = 1 ] && \(command("/bin/kill")) -0 \(parentPID) 2>/dev/null; do
              if [ -f "$cancelled" ]; then /bin/rm -rf "$folder"; exit 0; fi
              if [ "$i" -ge 300 ]; then
                echo '\(L("旧进程在额外 5 分钟内仍未退出，已停止看守，不会再打开应用。", "The old process still hadn’t quit after 5 more minutes. Stopped watching; the app won’t be reopened."))' >> "$logfile"
                /bin/rm -rf "$folder"; exit 0
              fi
              \(command("/bin/sleep")) 1; i=$((i+1))
            done
            if [ -f "$cancelled" ]; then /bin/rm -rf "$folder"; exit 0; fi
            if [ -f "$manifest" ]; then /bin/rm -rf "$folder"; exit 0; fi
            /bin/rm -rf "$folder"
            \(launch) || :
          else
            /bin/mv "$folder/failed.app" "$app"
            echo '\(L("更新回滚失败，旧版本仍保留在 Updates 中，请手动恢复。", "Couldn’t roll back the update. The previous version is still in Updates; restore it manually."))' >> "$logfile"
            exit 1
          fi
        else
          echo '\(L("无法移开新版本，旧版本仍保留在 Updates 中，请手动恢复。", "Couldn’t move the new version aside. The previous version is still in Updates; restore it manually."))' >> "$logfile"
          exit 1
        fi
        """
    }
}
