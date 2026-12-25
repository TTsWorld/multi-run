// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import Combine

public struct UpdatePackageInstaller: Sendable {
    public let configuration: UpdateConfiguration
    public let loader: any UpdateLoading
    public let installer: any UpdateInstalling
    public let team: String?
    public let systemVersion: String
    public init(configuration: UpdateConfiguration, loader: any UpdateLoading, installer: any UpdateInstalling, team: String? = nil,
                systemVersion: String = UpdatePackageInstaller.currentSystemVersion) {
        self.configuration = configuration; self.loader = loader; self.installer = installer; self.team = team; self.systemVersion = systemVersion
    }
    public static var currentSystemVersion: String {
        let value = ProcessInfo.processInfo.operatingSystemVersion
        return "\(value.majorVersion).\(value.minorVersion).\(value.patchVersion)"
    }
    public func latest() async throws -> UpdateRelease? {
        guard configuration.hasKey else { throw MultiRunError(L("此构建没有有效的内置更新公钥，不能检查或安装更新。请打开下载页。", "This build has no valid update public key, so it can’t check for or install updates. Open the download page.")) }
        let data = try await loader.load(configuration.feed, maximumBytes: 2 << 20)
        guard data.count <= 2 << 20 else { throw MultiRunError(L("更新信息过大，已停止检查。", "The update information is too large, so the check was stopped.")) }
        return try UpdateRelease.parse(data, configuration: configuration)
    }
    public func prepare(_ release: UpdateRelease, at target: URL, support: URL, restart: Bool = true) async throws -> PreparedUpdate {
        let name = "MultiRun-\(release.version).zip"
        if let root = configuration.developmentRoot, !FileSafety.realPath(target).hasPrefix(FileSafety.realPath(root) + "/") {
            throw MultiRunError(L("测试更新只能替换 MULTIRUN_HOME 目录内的应用。", "Test updates can only replace an app inside MULTIRUN_HOME."))
        }
        guard configuration.hasKey, UpdateVersion.valid(release.version),
              configuration.trustsAsset(release.archive, name: name, version: release.version),
              configuration.trustsAsset(release.signature, name: name + ".sig", version: release.version) else {
            throw MultiRunError(L("更新来源或公钥无效，已停止安装。", "The update source or public key isn’t valid, so nothing was installed."))
        }
        guard (0...Updater.maxArchiveSize).contains(release.declaredSize) else { throw MultiRunError(L("更新压缩包超过 128 MB，已停止下载。", "The update archive is over 128 MB, so the download was stopped.")) }
        let data = try await loader.load(release.archive, maximumBytes: Updater.maxArchiveSize)
        guard !data.isEmpty, data.count <= Updater.maxArchiveSize else { throw MultiRunError(L("更新压缩包超过 128 MB 或为空，已停止安装。", "The update archive is empty or over 128 MB, so it wasn’t installed.")) }
        let signature = try await loader.load(release.signature, maximumBytes: 4096)
        guard signature.count <= 4096, UpdateSignature.verify(data, signature: signature, publicKey: configuration.publicKey!) else {
            throw MultiRunError(L("更新包签名不正确，已保留原来的 App。请稍后重试或打开下载页。", "The update package’s signature is wrong. The original app was kept. Try again later or open the download page."))
        }
        let fm = FileManager.default
        try FileSafety.require(target, type: S_IFDIR)
        let updates = support.appendingPathComponent("Updates")
        try FileSafety.privateDirectory(support); try FileSafety.privateDirectory(updates)
        guard FileSafety.info(updates)?.st_dev == FileSafety.info(target)?.st_dev else { throw MultiRunError(L("Updates 与应用不在同一磁盘卷，请从下载页手动更新。", "The Updates folder and the app are on different volumes. Update manually from the download page.")) }
        let token = UUID(), work = updates.appendingPathComponent(token.uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var prepared = false
        defer { if !prepared { try? fm.removeItem(at: work) } }
        let update = PreparedUpdate(token: token, version: release.version, target: target, folder: work, restart: restart)
        let archive = work.appendingPathComponent("verified.zip"), unpacked = work.appendingPathComponent("unpacked")
        try FileSafety.atomicWrite(data, to: archive)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // 解压只接收刚验证过的内存数据写成的文件。
        try await installer.extract(archive, to: unpacked)
        try Self.validate(update.backup, version: release.version, systemVersion: systemVersion)
        try await installer.verifyCode(at: update.backup, team: team)
        prepared = true; return update
    }
    public static func validate(_ app: URL, version: String, systemVersion: String) throws {
        try FileSafety.require(app, type: S_IFDIR)
        let contents = app.appendingPathComponent("Contents"), file = contents.appendingPathComponent("Info.plist")
        try FileSafety.require(contents, type: S_IFDIR); try FileSafety.require(file, type: S_IFREG)
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == "dev.multirun.app" else { throw MultiRunError(L("更新包的应用标识不正确，已停止安装。", "The update package has the wrong app identifier, so it wasn’t installed.")) }
        guard info?["CFBundleShortVersionString"] as? String == version else { throw MultiRunError(L("更新包的版本与发布版本不符，已停止安装。", "The update package’s version doesn’t match the release, so it wasn’t installed.")) }
        guard let minimum = info?["LSMinimumSystemVersion"] as? String, UpdateVersion.valid(minimum), !minimum.contains("-"),
              !UpdateVersion.isNewer(minimum, than: systemVersion) else { throw MultiRunError(L("新版本需要更高版本的 macOS，已停止安装。", "The new version needs a later version of macOS, so it wasn’t installed.")) }
        guard let executable = info?["CFBundleExecutable"] as? String, !executable.isEmpty, !executable.contains("/"), executable != ".", executable != ".." else {
            throw MultiRunError(L("更新包缺少有效的程序文件，已停止安装。", "The update package is missing a valid executable, so it wasn’t installed."))
        }
        let binary = contents.appendingPathComponent("MacOS").appendingPathComponent(executable)
        try FileSafety.require(contents.appendingPathComponent("MacOS"), type: S_IFDIR); try FileSafety.require(binary, type: S_IFREG)
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw MultiRunError(L("更新包的程序文件不可执行，已停止安装。", "The update package’s executable can’t be run, so it wasn’t installed.")) }
    }
    public func commit(_ update: PreparedUpdate, support: URL) throws {
        try PreparedUpdate.removeOffline(support: support, app: update.target)
        try update.save(support: support)
        do { try installer.replace(update.target, with: update.backup) }
        catch { try? FileManager.default.removeItem(at: PreparedUpdate.manifest(support: support)); throw error }
    }
    public func rollback(_ update: PreparedUpdate, support: URL) throws {
        try installer.replace(update.target, with: update.backup)
        try FileManager.default.removeItem(at: PreparedUpdate.manifest(support: support))
        try FileManager.default.removeItem(at: update.folder)
    }
}
public enum UpdateOutcome: Equatable, Sendable {
    case upToDate(String), available(UpdateRelease), ready(String), installed(String), downloadPage(String), failed(String), busy
    public var message: String {
        switch self {
        case .upToDate(let version): return L("Multi-run \(version) 已是最新版本。", "Multi-run \(version) is up to date.")
        case .available(let release): return L("Multi-run \(release.version) 可以更新。", "Multi-run \(release.version) is available.")
        case .ready(let version): return L("Multi-run \(version) 已下载并通过验证，条件允许时会替换并重新启动。", "Multi-run \(version) has been downloaded and verified. It will be installed and reopened when the time is right.")
        case .installed(let version): return L("Multi-run \(version) 已安装，下次打开时生效。", "Multi-run \(version) is installed and takes effect the next time you open it.")
        case .downloadPage(let reason), .failed(let reason): return reason
        case .busy: return L("另一项更新正在进行，请稍候。", "Another update is in progress. Please wait.")
        }
    }
}
public struct UpdateRelaunchContext: Sendable {
    public var interfaceInUse: Bool, signingIn: Bool, accountOperation: Bool, presentingDialog: Bool
    // 不挡住重启，只决定新版本启动后要不要把桌面窗口放回来。
    public var windowOpen: Bool
    public init(interfaceInUse: Bool, signingIn: Bool, accountOperation: Bool = false, presentingDialog: Bool = false, windowOpen: Bool = false) {
        self.interfaceInUse = interfaceInUse; self.signingIn = signingIn
        self.accountOperation = accountOperation; self.presentingDialog = presentingDialog; self.windowOpen = windowOpen
    }
    public var ready: Bool { !interfaceInUse && !signingIn && !accountOperation && !presentingDialog }
}
@MainActor public final class Updater: ObservableObject {
    public nonisolated static let maxArchiveSize = 128 << 20
    public let version: String, target: URL, support: URL
    @Published public private(set) var preferences: UpdatePreferences
    @Published public private(set) var outcome: UpdateOutcome?
    @Published public private(set) var busy = false
    @Published public private(set) var pendingVersion: String?
    public var onPreferencesChange: ((UpdatePreferences) -> Void)?
    public var terminateForRelaunch: (() -> Void)?
    public var relaunchContext: (() -> UpdateRelaunchContext)?
    private let packages: UpdatePackageInstaller
    private let relauncher: any UpdateRelaunching
    private let now: () -> Date
    private let writable: (URL) -> Bool
    private let startupCheck: Date
    private var startupChecked = false
    private var monitoring = false
    private var timer: Timer?, lock: FileLock?, pending: PreparedUpdate?
    private var relaunchScheduled = false, committed = false
    public init(version: String, target: URL, support: URL, preferences: UpdatePreferences = UpdatePreferences(), packages: UpdatePackageInstaller,
                relauncher: any UpdateRelaunching, now: @escaping () -> Date = Date.init,
                writable: @escaping (URL) -> Bool = Updater.replaceable, restorePendingUpdate: Bool = true) {
        self.version = version; self.target = target; self.support = support; self.preferences = preferences; self.packages = packages; self.relauncher = relauncher
        self.now = now; self.writable = writable; startupCheck = now().addingTimeInterval(10)
        // 命令行只做查询时，不能清理或回滚更新事务。
        if restorePendingUpdate {
            do { if let message = try PreparedUpdate.reconcile(support: support, app: target, version: version, replace: packages.installer.replace) { Log.write(message) } }
            catch FileLockFailure.busy {} catch { outcome = .failed(L("无法恢复中断的更新，请检查 Updates 目录。", "Couldn’t recover an interrupted update. Check the Updates folder.")) }
        }
    }
    public nonisolated static func replaceable(_ app: URL) -> Bool {
        let fm = FileManager.default
        return app.pathExtension == "app" && fm.isWritableFile(atPath: app.path) && fm.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && (FileSafety.info(app)?.st_flags ?? 0) & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0
    }
    public var hasKey: Bool { packages.configuration.hasKey }
    public var canInstall: Bool { writable(target) }
    public func setMode(_ mode: UpdateMode) { preferences.mode = mode; onPreferencesChange?(preferences); scheduleCheck() }
    public func updatePreferences(_ value: UpdatePreferences) {
        guard preferences != value else { return }
        preferences = value; scheduleCheck()
    }
    public func queryLatest() async -> UpdateOutcome {
        guard hasKey else { return .downloadPage(L("此构建没有有效的内置更新公钥，不能检查更新。请打开下载页。", "This build has no valid update public key, so it can’t check for updates. Open the download page.")) }
        do {
            guard let release = try await packages.latest(), UpdateVersion.isNewer(release.version, than: version) else { return .upToDate(version) }
            return .available(release)
        } catch { return .failed(error.localizedDescription) }
    }
    public func finishForTermination() throws {
        stopMonitoring()
        guard let pending else { return }
        if committed { try cancelRelaunch(); return }
        let offline = PreparedUpdate(token: pending.token, version: pending.version, target: pending.target, folder: pending.folder, restart: false)
        try packages.commit(offline, support: support)
        committed = true; self.pending = nil; pendingVersion = nil; lock = nil
    }
    public func skip(_ release: UpdateRelease) { preferences.skippedVersion = release.version; onPreferencesChange?(preferences); outcome = nil }
    public func later() { outcome = nil }
    public func startMonitoring() { monitoring = true; scheduleCheck() }
    public func stopMonitoring() { monitoring = false; timer?.invalidate(); timer = nil }
    private func scheduleCheck() {
        guard monitoring else { return }
        timer?.invalidate(); timer = nil
        guard hasKey, pendingVersion != nil || preferences.mode != .off else { return }
        let delay = pendingVersion != nil ? 30 : max(0.1, (startupChecked ? preferences.nextCheck ?? now().addingTimeInterval(86400) : startupCheck).timeIntervalSince(now()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in Task { @MainActor in await self?.tick() } }
        RunLoop.main.add(timer, forMode: .common); self.timer = timer
    }
    public func tick() async {
        defer { scheduleCheck() }
        refreshCancelledRelaunch()
        if pendingVersion != nil {
            relaunchConditionsChanged()
            return
        }
        guard !busy, preferences.mode != .off, hasKey, now() >= startupCheck else { return }
        if startupChecked && now() < (preferences.nextCheck ?? .distantPast) { return }
        startupChecked = true
        _ = await check()
    }
    private func acquireLock() throws {
        try FileSafety.privateDirectory(support)
        lock = try FileLock(url: support.appendingPathComponent("update.lock"))
        _ = try PreparedUpdate.reconcileLocked(support: support, app: target, version: version, replace: packages.installer.replace, isAlive: PreparedUpdate.alive)
        if try PreparedUpdate.load(support: support) != nil { lock = nil; throw MultiRunError(L("上一次更新仍在等待确认或恢复，请稍候。", "The last update is still waiting to be confirmed or recovered. Please wait.")) }
    }
    private func retryBusyLock() {
        startupChecked = true; preferences.nextCheck = now().addingTimeInterval(60)
        onPreferencesChange?(preferences)
    }
    private func refreshCancelledRelaunch() {
        guard committed, let pending, (try? PreparedUpdate.load(support: support))?.token != pending.token else { return }
        if FileManager.default.fileExists(atPath: pending.folder.path) { try? FileSafety.atomicWrite(Data(), to: pending.cancellation) }
        self.pending = nil; pendingVersion = nil; committed = false; relaunchScheduled = false
        startupChecked = true; preferences.nextCheck = now().addingTimeInterval(10800); onPreferencesChange?(preferences)
        outcome = .failed(L("上一次重启没有完成，已还原旧版本，可以重新检查或安装更新。", "The last restart didn’t finish, so the previous version was restored. You can check for or install updates again."))
    }
    public func relaunchConditionsChanged() {
        refreshCancelledRelaunch()
        guard let context = relaunchContext?() else { return }
        do { _ = try relaunchIfReady(context) } catch { outcome = .failed(error.localizedDescription) }
    }
    public func cancelRelaunch() throws {
        guard committed, let pending else { return }
        if FileManager.default.fileExists(atPath: pending.folder.path) { try FileSafety.atomicWrite(Data(), to: pending.cancellation) }
        refreshCancelledRelaunch()
    }
    @discardableResult public func check(manual: Bool = false, install: Bool = false, restart: Bool = true) async -> UpdateOutcome {
        refreshCancelledRelaunch()
        if let pendingVersion { return .ready(pendingVersion) }
        guard !busy else { return .busy }
        if !manual && preferences.mode == .off { return .downloadPage(L("自动检查更新已关闭。", "Automatic update checks are off.")) }
        guard hasKey else {
            let result = UpdateOutcome.downloadPage(L("此构建没有有效的内置更新公钥，不能检查更新。请打开下载页。", "This build has no valid update public key, so it can’t check for updates. Open the download page.")); outcome = result; return result
        }
        busy = true
        defer { busy = false; if pending == nil { lock = nil }; scheduleCheck() }
        let result: UpdateOutcome
        do {
            try acquireLock()
            let release = try await packages.latest()
            preferences.nextCheck = now().addingTimeInterval(86_400)
            if let release, UpdateVersion.isNewer(release.version, than: version) {
                if !manual && preferences.skippedVersion == release.version { result = .upToDate(version) }
                else if install || (!manual && preferences.mode == .automatic && !version.contains("-")) {
                    result = try await stage(release, restart: restart)
                } else { result = .available(release) }
            } else { result = .upToDate(version) }
        } catch FileLockFailure.busy { retryBusyLock(); result = .busy }
        catch {
            preferences.nextCheck = now().addingTimeInterval(3 * 3600)
            result = .failed(L("无法更新 Multi-run：\(error.localizedDescription)", "Couldn’t update Multi-run: \(error.localizedDescription)")); Log.write(L("检查或安装更新失败", "Checking for or installing the update failed"))
        }
        onPreferencesChange?(preferences)
        if manual || preferences.mode == .automatic || { if case .available = result { return true }; return false }() { outcome = result }
        if pending != nil { relaunchConditionsChanged(); if case .failed = outcome { return outcome! } }
        return result
    }
    private func stage(_ release: UpdateRelease, restart: Bool) async throws -> UpdateOutcome {
        guard canInstall else { return .downloadPage(L("应用所在目录不可写，请打开下载页，下载后手动替换 Multi-run。", "The folder containing the app isn’t writable. Open the download page, download the new version, and replace Multi-run manually.")) }
        let update = try await packages.prepare(release, at: target, support: support, restart: restart)
        if restart { pending = update; pendingVersion = release.version; return .ready(release.version) }
        do {
            let manager: FileLock
            do { manager = try FileLock(url: support.appendingPathComponent("manager.lock")) }
            catch FileLockFailure.busy { throw MultiRunError(L("Multi-run 已经打开，本次没有替换应用。请到应用里更新。", "Multi-run is already open, so the app wasn’t replaced. Update it from within the app.")) }
            defer { withExtendedLifetime(manager) {} }
            try packages.commit(update, support: support)
        }
        catch { try? FileManager.default.removeItem(at: update.folder); throw error }
        return .installed(release.version)
    }
    @discardableResult public func install(_ release: UpdateRelease) async -> UpdateOutcome {
        refreshCancelledRelaunch()
        guard !busy, pendingVersion == nil else { return .busy }
        busy = true; defer { busy = false; if pending == nil { lock = nil }; scheduleCheck() }
        let result: UpdateOutcome
        do { try acquireLock(); result = try await stage(release, restart: true); preferences.skippedVersion = nil; onPreferencesChange?(preferences) }
        catch FileLockFailure.busy { retryBusyLock(); result = .busy }
        catch { result = .failed(L("无法安装更新：\(error.localizedDescription)", "Couldn’t install the update: \(error.localizedDescription)")) }
        outcome = result
        if pending != nil { relaunchConditionsChanged(); if case .failed = outcome { return outcome! } }
        return result
    }
    @discardableResult public func relaunchIfReady(_ context: UpdateRelaunchContext, parentPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws -> Bool {
        refreshCancelledRelaunch()
        guard let pending, context.ready, !relaunchScheduled, !committed else { return false }
        do {
            guard canInstall else { throw MultiRunError(L("应用包或所在目录不能替换，请打开下载页手动更新。", "The app or its folder can’t be replaced. Open the download page and update manually.")) }
            try packages.commit(pending, support: support); committed = true
            try relauncher.schedule(pending, support: support, parentPID: parentPID, showWindow: context.windowOpen)
        } catch {
            var failure = error
            if committed {
                do { try packages.rollback(pending, support: support); committed = false }
                catch { failure = MultiRunError(L("无法回滚更新，旧版本仍保留在 Updates 中，请手动恢复。", "Couldn’t roll back the update. The previous version is still in Updates; restore it manually.")) }
            } else { try? FileManager.default.removeItem(at: pending.folder) }
            self.pending = nil; pendingVersion = nil; lock = nil
            startupChecked = true; preferences.nextCheck = now().addingTimeInterval(10800); onPreferencesChange?(preferences)
            outcome = .failed(failure.localizedDescription)
            throw failure
        }
        relaunchScheduled = true; lock = nil; terminateForRelaunch?(); return true
    }

    deinit {
        timer?.invalidate()
        if !committed, let pending { try? FileManager.default.removeItem(at: pending.folder) }
    }
}
@MainActor public func runUpdateCommand(_ arguments: [String], updater: Updater) async throws -> String {
    guard arguments.isEmpty || arguments == ["--check"] else { throw MultiRunError(L("用法：multirun update [--check]", "Usage: multirun update [--check]")) }
    let result = arguments == ["--check"] ? await updater.queryLatest() : await updater.check(manual: true, install: true, restart: false)
    if case .failed(let message) = result { throw MultiRunError(message) }
    if case .busy = result { throw MultiRunError(result.message) }
    if case .downloadPage(let message) = result { throw MultiRunError(message) }
    return result.message
}
