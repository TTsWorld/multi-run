import Foundation
import Combine
import Darwin

public struct UpdatePackageInstaller: Sendable {
    public let configuration: UpdateConfiguration
    public let loader: any UpdateLoading
    public let installer: any UpdateInstalling
    public let team: String?
    public let systemVersion: String
    public init(configuration: UpdateConfiguration, loader: any UpdateLoading, installer: any UpdateInstalling, team: String? = nil,
                systemVersion: String = UpdatePackageInstaller.currentSystemVersion) {
        self.configuration = configuration; self.loader = loader; self.installer = installer
        self.team = team; self.systemVersion = systemVersion
    }

    public static var currentSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    public func latest() async throws -> UpdateRelease? {
        guard configuration.hasKey else {
            throw MultiRunError(L("此构建没有有效的内置更新公钥，不能检查或安装更新。请打开下载页。", "This build has no valid update public key, so it can’t check for or install updates. Open the download page."))
        }
        let limit = 2 << 20
        let data = try await loader.load(configuration.feed, maximumBytes: limit)
        guard data.count <= limit else {
            throw MultiRunError(L("更新信息过大，已停止检查。", "The update information is too large, so the check was stopped."))
        }
        return try UpdateRelease.parse(data, configuration: configuration)
    }

    public func prepare(_ release: UpdateRelease, at target: URL, support: URL, restart: Bool = true) async throws -> PreparedUpdate {
        try checkDevelopmentTarget(target)
        let name = "MultiRun-\(release.version).zip"
        guard configuration.hasKey, let key = configuration.publicKey, UpdateVersion.valid(release.version),
              configuration.trustsAsset(release.archive, name: name, version: release.version),
              configuration.trustsAsset(release.signature, name: name + ".sig", version: release.version) else {
            throw MultiRunError(L("更新来源或公钥无效，已停止安装。", "The update source or public key isn’t valid, so nothing was installed."))
        }
        guard (0...Updater.maxArchiveSize).contains(release.declaredSize) else {
            throw MultiRunError(L("更新压缩包超过 128 MB，已停止下载。", "The update archive is over 128 MB, so the download was stopped."))
        }
        let archive = try await loader.load(release.archive, maximumBytes: Updater.maxArchiveSize)
        guard !archive.isEmpty, archive.count <= Updater.maxArchiveSize else {
            throw MultiRunError(L("更新压缩包超过 128 MB 或为空，已停止安装。", "The update archive is empty or over 128 MB, so it wasn’t installed."))
        }
        let signature = try await loader.load(release.signature, maximumBytes: 4096)
        guard signature.count <= 4096, UpdateSignature.verify(archive, signature: signature, publicKey: key) else {
            throw MultiRunError(L("更新包签名不正确，已保留原来的 App。请稍后重试或打开下载页。", "The update package’s signature is wrong. The original app was kept. Try again later or open the download page."))
        }
        try Task.checkCancellation()
        try checkDevelopmentTarget(target)
        try FileSafety.require(target, type: S_IFDIR)
        let root = support.appendingPathComponent("Updates")
        try FileSafety.privateDirectory(root)
        guard FileSafety.info(target)?.st_dev == FileSafety.info(root)?.st_dev else {
            throw MultiRunError(L("Updates 与应用不在同一磁盘卷，请从下载页手动更新。", "The Updates folder and the app are on different volumes. Update manually from the download page."))
        }
        let token = UUID(), folder = root.appendingPathComponent(token.uuidString)
        let update = PreparedUpdate(token: token, version: release.version, target: target, folder: folder, restart: restart)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let verified = folder.appendingPathComponent("verified.zip"), unpacked = update.backup.deletingLastPathComponent()
            try FileSafety.atomicWrite(archive, to: verified)
            try FileSafety.privateDirectory(unpacked)
            try await installer.extract(verified, to: unpacked)
            try FileSafety.require(unpacked, type: S_IFDIR)
            try Self.validate(update.backup, version: release.version, systemVersion: systemVersion)
            try await installer.verifyCode(at: update.backup, team: team)
            try Task.checkCancellation()
            return update
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func checkDevelopmentTarget(_ target: URL) throws {
        if let root = configuration.developmentRoot, !UpdateConfiguration.contains(target, in: root) {
            throw MultiRunError(L("测试更新只能替换 MULTIRUN_HOME 目录内的应用。", "Test updates can only replace an app inside MULTIRUN_HOME."))
        }
    }

    public static func validate(_ app: URL, version: String, systemVersion: String) throws {
        let contents = app.appendingPathComponent("Contents"), plist = contents.appendingPathComponent("Info.plist")
        try FileSafety.require(app, type: S_IFDIR)
        try FileSafety.require(contents, type: S_IFDIR)
        try FileSafety.require(plist, type: S_IFREG)
        let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        guard values?["CFBundleIdentifier"] as? String == "dev.multirun.app" else {
            throw MultiRunError(L("更新包的应用标识不正确，已停止安装。", "The update package has the wrong app identifier, so it wasn’t installed."))
        }
        guard values?["CFBundleShortVersionString"] as? String == version else {
            throw MultiRunError(L("更新包的版本与发布版本不符，已停止安装。", "The update package’s version doesn’t match the release, so it wasn’t installed."))
        }
        guard let minimum = values?["LSMinimumSystemVersion"] as? String, UpdateVersion.valid(minimum), !minimum.contains("-"),
              UpdateVersion.valid(systemVersion), !UpdateVersion.isNewer(minimum, than: systemVersion) else {
            throw MultiRunError(L("新版本需要更高版本的 macOS，已停止安装。", "The new version needs a later version of macOS, so it wasn’t installed."))
        }
        try requireExecutable(in: contents, name: values?["CFBundleExecutable"] as? String)
    }

    static func requireExecutable(in contents: URL, name: String?) throws {
        let binaries = contents.appendingPathComponent("MacOS")
        guard let name, !name.isEmpty, !name.contains("/"), name != ".", name != "..",
              FileSafety.info(binaries).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
              FileSafety.info(binaries.appendingPathComponent(name)).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else {
            throw MultiRunError(L("更新包缺少有效的程序文件，已停止安装。", "The update package is missing a valid executable, so it wasn’t installed."))
        }
        guard FileManager.default.isExecutableFile(atPath: binaries.appendingPathComponent(name).path) else {
            throw MultiRunError(L("更新包的程序文件不可执行，已停止安装。", "The update package’s executable can’t be run, so it wasn’t installed."))
        }
    }

    public func commit(_ update: PreparedUpdate, support: URL) throws {
        let held = try PreparedUpdate.lock(support: support)
        defer { withExtendedLifetime(held) {} }
        if let prior = try PreparedUpdate.load(support: support), !prior.restart, FileSafety.samePath(prior.target, update.target) {
            _ = try PreparedUpdate.reconcileLocked(support: support, app: update.target, version: "", replace: installer.replace, isAlive: PreparedUpdate.alive)
        }
        try commitLocked(update, support: support)
    }

    fileprivate func commitLocked(_ update: PreparedUpdate, support: URL, managerExiting: Bool = false) throws {
        try checkDevelopmentTarget(update.target)
        try update.validateLocation(support: support)
        try FileSafety.require(update.folder, type: S_IFDIR)
        try FileSafety.require(update.backup.deletingLastPathComponent(), type: S_IFDIR)
        try FileSafety.require(update.backup, type: S_IFDIR)
        guard Updater.replaceable(update.target) else {
            throw MultiRunError(L("应用包或所在目录不能替换，请打开下载页手动更新。", "The app or its folder can’t be replaced. Open the download page and update manually."))
        }
        var manager: FileLock?
        if !update.restart && !managerExiting {
            do { manager = try FileLock(url: support.appendingPathComponent("manager.lock")) }
            catch FileLockFailure.busy {
                throw MultiRunError(L("Multi-run 已经打开，本次没有替换应用。请到应用里更新。", "Multi-run is already open, so the app wasn’t replaced. Update it from within the app."))
            }
        }
        defer { withExtendedLifetime(manager) {} }
        guard try PreparedUpdate.load(support: support) == nil else {
            throw MultiRunError(L("上一次更新仍在等待确认或恢复，请稍候。", "The last update is still waiting to be confirmed or recovered. Please wait."))
        }
        if !update.restart { try PreparedUpdate.removeOffline(support: support, app: update.target) }
        try update.save(support: support)
        do { try installer.replace(update.target, with: update.backup) }
        catch {
            try? FileManager.default.removeItem(at: PreparedUpdate.manifest(support: support))
            throw error
        }
    }

    public func rollback(_ update: PreparedUpdate, support: URL) throws {
        let held = try PreparedUpdate.lock(support: support)
        defer { withExtendedLifetime(held) {} }
        try rollbackLocked(update, support: support)
    }

    fileprivate func rollbackLocked(_ update: PreparedUpdate, support: URL) throws {
        guard try PreparedUpdate.load(support: support) == update else { return }
        try checkDevelopmentTarget(update.target)
        try FileSafety.require(update.backup.deletingLastPathComponent(), type: S_IFDIR)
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
    public var interfaceInUse: Bool, accountOperation: Bool, presentingDialog: Bool
    public var windowOpen: Bool
    public init(interfaceInUse: Bool, accountOperation: Bool = false, presentingDialog: Bool = false, windowOpen: Bool = false) {
        self.interfaceInUse = interfaceInUse; self.accountOperation = accountOperation
        self.presentingDialog = presentingDialog; self.windowOpen = windowOpen
    }
    public var ready: Bool { !interfaceInUse && !accountOperation && !presentingDialog }
}

@MainActor public final class Updater: ObservableObject {
    public nonisolated static let maxArchiveSize = 128 << 20
    public let version: String, target: URL, support: URL
    @Published public private(set) var preferences: UpdatePreferences
    @Published public private(set) var outcome: UpdateOutcome?
    @Published public private(set) var busy: Bool = false
    @Published public private(set) var pendingVersion: String?
    public var onPreferencesChange: ((UpdatePreferences) -> Void)?
    public var terminateForRelaunch: (() -> Void)?
    public var relaunchContext: (() -> UpdateRelaunchContext)?

    private enum Pending {
        case prepared(PreparedUpdate, FileLock)
        case scheduled(PreparedUpdate)
    }
    private var pending: Pending?
    private let packages: UpdatePackageInstaller
    private let relauncher: any UpdateRelaunching
    private let now: () -> Date
    private let writable: (URL) -> Bool
    private var initialCheck: Date?
    private var timer: Timer?
    private var monitoring = false

    public init(version: String, target: URL, support: URL, preferences: UpdatePreferences = UpdatePreferences(), packages: UpdatePackageInstaller,
                relauncher: any UpdateRelaunching, now: @escaping () -> Date = Date.init,
                writable: @escaping (URL) -> Bool = Updater.replaceable, restorePendingUpdate: Bool = true) {
        self.version = version; self.target = target; self.support = support; self.preferences = preferences
        self.packages = packages; self.relauncher = relauncher; self.now = now; self.writable = writable
        initialCheck = now().addingTimeInterval(10)
        if restorePendingUpdate {
            do {
                if let reason = try PreparedUpdate.reconcile(support: support, app: target, version: version, replace: packages.installer.replace) {
                    outcome = .failed(reason)
                }
            } catch FileLockFailure.busy {} catch {
                outcome = .failed(L("无法恢复中断的更新，请检查 Updates 目录。", "Couldn’t recover an interrupted update. Check the Updates folder."))
            }
        }
    }

    deinit {
        timer?.invalidate()
        if case .prepared(let update, _) = pending { try? FileManager.default.removeItem(at: update.folder) }
    }

    public nonisolated static func replaceable(_ app: URL) -> Bool {
        guard app.pathExtension == "app" else { return false }
        for folder in [app, app.deletingLastPathComponent()] {
            guard let info = FileSafety.info(folder), info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o222 != 0,
                  info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) == 0,
                  FileManager.default.isWritableFile(atPath: folder.path) else { return false }
        }
        return true
    }
    public var hasKey: Bool { packages.configuration.hasKey }
    public var canInstall: Bool { hasKey && writable(target) }

    public func setMode(_ mode: UpdateMode) {
        var value = preferences
        value.mode = mode
        setPreferences(value)
    }
    public func updatePreferences(_ value: UpdatePreferences) {
        guard value != preferences else { return }
        preferences = value
        scheduleTimer()
    }
    private func setPreferences(_ value: UpdatePreferences) {
        guard value != preferences else { return }
        preferences = value
        onPreferencesChange?(value)
        scheduleTimer()
    }

    private func nextCheck(after seconds: TimeInterval) {
        initialCheck = nil
        var value = preferences
        value.nextCheck = now().addingTimeInterval(seconds)
        setPreferences(value)
    }
    private var missingKey: UpdateOutcome {
        .downloadPage(L("此构建没有有效的内置更新公钥，不能检查更新。请打开下载页。", "This build has no valid update public key, so it can’t check for updates. Open the download page."))
    }
    private var unwritable: UpdateOutcome {
        .downloadPage(L("应用所在目录不可写，请打开下载页，下载后手动替换 Multi-run。", "The folder containing the app isn’t writable. Open the download page, download the new version, and replace Multi-run manually."))
    }

    public func queryLatest() async -> UpdateOutcome {
        guard hasKey else { return missingKey }
        do {
            guard let release = try await packages.latest(), UpdateVersion.isNewer(release.version, than: version) else { return .upToDate(version) }
            return .available(release)
        } catch {
            return .failed(L("无法更新 Multi-run：\(error.localizedDescription)", "Couldn’t update Multi-run: \(error.localizedDescription)"))
        }
    }

    public func skip(_ release: UpdateRelease) {
        var value = preferences
        value.skippedVersion = release.version
        setPreferences(value)
        later()
    }
    public func later() { outcome = nil }
    public func startMonitoring() {
        guard !monitoring else { return }
        monitoring = true
        scheduleTimer()
    }
    public func stopMonitoring() {
        monitoring = false
        timer?.invalidate(); timer = nil
    }
    private func scheduleTimer() {
        timer?.invalidate(); timer = nil
        guard monitoring, !busy else { return }
        let delay: TimeInterval
        if pending != nil { delay = 30 }
        else {
            guard hasKey, preferences.mode != .off else { return }
            delay = max(0.1, (initialCheck ?? preferences.nextCheck ?? now()).timeIntervalSince(now()))
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.tick(); self?.scheduleTimer() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public func tick() async {
        refreshScheduled()
        if pending != nil { relaunchConditionsChanged(); return }
        guard !busy, hasKey, preferences.mode != .off,
              now() >= initialCheck ?? preferences.nextCheck ?? now() else { return }
        _ = await check()
    }

    private func refreshScheduled() {
        guard case .scheduled(let update) = pending else { return }
        do {
            if try PreparedUpdate.load(support: support)?.token == update.token { return }
            pending = nil; pendingVersion = nil
            outcome = .failed(L("上一次重启没有完成，已还原旧版本，可以重新检查或安装更新。", "The last restart didn’t finish, so the previous version was restored. You can check for or install updates again."))
            nextCheck(after: 10800)
        } catch { Log.write(error.localizedDescription) }
    }

    private func publish(_ result: UpdateOutcome, manual: Bool) -> UpdateOutcome {
        let delay: TimeInterval
        switch result {
        case .busy: delay = 60
        case .failed: delay = 10800
        default: delay = 86400
        }
        nextCheck(after: delay)
        if manual || preferences.mode == .automatic { outcome = result }
        else if case .available = result { outcome = result }
        else { outcome = nil }
        if case .failed(let reason) = result { Log.write(L("检查或安装更新失败", "Checking for or installing the update failed") + ": " + reason) }
        return result
    }

    private func acquire() throws -> FileLock {
        let lock = try PreparedUpdate.lock(support: support)
        if let reason = try PreparedUpdate.reconcileLocked(support: support, app: target, version: version, replace: packages.installer.replace, isAlive: PreparedUpdate.alive) {
            Log.write(reason)
        }
        guard try PreparedUpdate.load(support: support) == nil else {
            throw MultiRunError(L("上一次更新仍在等待确认或恢复，请稍候。", "The last update is still waiting to be confirmed or recovered. Please wait."))
        }
        return lock
    }

    @discardableResult public func check(manual: Bool = false, install: Bool = false, restart: Bool = true) async -> UpdateOutcome {
        refreshScheduled()
        if let pendingVersion { return .ready(pendingVersion) }
        guard !busy else { return .busy }
        if !manual && preferences.mode == .off { return .downloadPage(L("自动检查更新已关闭。", "Automatic update checks are off.")) }
        guard hasKey else { if manual { outcome = missingKey }; return missingKey }
        busy = true
        defer { busy = false; relaunchConditionsChanged(); scheduleTimer() }
        do {
            let lock = try acquire()
            defer { withExtendedLifetime(lock) {} }
            guard let release = try await packages.latest(), UpdateVersion.isNewer(release.version, than: version),
                  manual || release.version != preferences.skippedVersion else { return publish(.upToDate(version), manual: manual) }
            if install || (!manual && preferences.mode == .automatic && !version.contains("-") && !release.version.contains("-")) {
                let result = try await stage(release, restart: restart, lock: lock)
                return publish(result, manual: manual)
            }
            return publish(.available(release), manual: manual)
        } catch FileLockFailure.busy { return publish(.busy, manual: manual) }
        catch { return publish(.failed(L("无法更新 Multi-run：\(error.localizedDescription)", "Couldn’t update Multi-run: \(error.localizedDescription)")), manual: manual) }
    }

    @discardableResult public func install(_ release: UpdateRelease) async -> UpdateOutcome {
        refreshScheduled()
        if let pendingVersion { return .ready(pendingVersion) }
        guard !busy else { return .busy }
        guard hasKey else { outcome = missingKey; return missingKey }
        guard writable(target) else { outcome = unwritable; return unwritable }
        busy = true
        defer { busy = false; relaunchConditionsChanged(); scheduleTimer() }
        do {
            let lock = try acquire()
            let result = try await stage(release, restart: true, lock: lock)
            if case .ready = result {
                // 准备完成还没有安装或检查新版本，保留此前的检查时间。
                outcome = result
                return result
            }
            return publish(result, manual: true)
        } catch FileLockFailure.busy { return publish(.busy, manual: true) }
        catch { return publish(.failed(L("无法安装更新：\(error.localizedDescription)", "Couldn’t install the update: \(error.localizedDescription)")), manual: true) }
    }

    private func stage(_ release: UpdateRelease, restart: Bool, lock: FileLock) async throws -> UpdateOutcome {
        guard writable(target) else { return unwritable }
        let update = try await packages.prepare(release, at: target, support: support, restart: restart)
        if restart {
            pending = .prepared(update, lock)
            pendingVersion = update.version
        } else {
            do {
                guard writable(target) else { throw MultiRunError(unwritable.message) }
                try packages.commitLocked(update, support: support)
            } catch {
                try? FileManager.default.removeItem(at: update.folder)
                throw error
            }
        }
        var value = preferences
        value.skippedVersion = nil
        setPreferences(value)
        return restart ? .ready(update.version) : .installed(update.version)
    }

    public func relaunchConditionsChanged() {
        refreshScheduled()
        if let context = relaunchContext?() { _ = try? relaunchIfReady(context) }
    }

    @discardableResult public func relaunchIfReady(_ context: UpdateRelaunchContext, parentPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws -> Bool {
        guard !busy, context.ready, try exchangeForRelaunch(context, parentPID: parentPID) else { return false }
        terminateForRelaunch?()
        return true
    }

    private func exchangeForRelaunch(_ context: UpdateRelaunchContext, parentPID: Int32) throws -> Bool {
        guard case .prepared(let update, let lock) = pending else { return false }
        defer { withExtendedLifetime(lock) {} }
        var exchanged = false
        do {
            guard writable(target) else {
                throw MultiRunError(L("应用包或所在目录不能替换，请打开下载页手动更新。", "The app or its folder can’t be replaced. Open the download page and update manually."))
            }
            try packages.commitLocked(update, support: support)
            exchanged = true
            try relauncher.schedule(update, support: support, parentPID: parentPID, showWindow: context.windowOpen)
            pending = .scheduled(update)
        } catch {
            var failure = error
            if exchanged {
                do { try packages.rollbackLocked(update, support: support) }
                catch { failure = MultiRunError(L("无法回滚更新，旧版本仍保留在 Updates 中，请手动恢复。", "Couldn’t roll back the update. The previous version is still in Updates; restore it manually.")) }
            } else { try? FileManager.default.removeItem(at: update.folder) }
            pending = nil; pendingVersion = nil
            _ = publish(.failed(failure.localizedDescription), manual: true)
            throw failure
        }
        return true
    }

    public func cancelRelaunch() throws {
        guard case .scheduled(let update) = pending else { return }
        guard try PreparedUpdate.load(support: support)?.token == update.token else { refreshScheduled(); return }
        try FileSafety.atomicWrite(Data(), to: update.cancellation)
        nextCheck(after: 10800)
        scheduleTimer()
    }

    public func finishForTermination() throws {
        switch pending {
        case .prepared(let update, let lock):
            let offline = PreparedUpdate(token: update.token, version: update.version, target: update.target, folder: update.folder, restart: false)
            defer { pending = nil; pendingVersion = nil; withExtendedLifetime(lock) {} }
            do {
                guard writable(target) else { throw MultiRunError(unwritable.message) }
                try packages.commitLocked(offline, support: support, managerExiting: true)
            } catch {
                try? FileManager.default.removeItem(at: update.folder)
                throw error
            }
        case .scheduled: try cancelRelaunch()
        case nil: break
        }
    }
}

@MainActor public func runUpdateCommand(_ arguments: [String], updater: Updater) async throws -> String {
    let result: UpdateOutcome
    switch arguments {
    case ["--check"]: result = await updater.queryLatest()
    case []: result = await updater.check(manual: true, install: true, restart: false)
    default: throw MultiRunError(L("用法：multirun update [--check]", "Usage: multirun update [--check]"))
    }
    switch result {
    case .failed, .busy, .downloadPage: throw MultiRunError(result.message)
    default: return result.message
    }
}
