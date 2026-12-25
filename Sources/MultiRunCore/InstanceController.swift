// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit
import Combine

public enum InstanceState: String, Codable, Sendable { case stopped, starting, running, stopping }

@MainActor
public final class InstanceController: ObservableObject {
    @Published public internal(set) var profiles: [Profile] = ClientKind.allCases.map(Profile.system)
    @Published public internal(set) var groups: [ProfileGroup] = []
    @Published public internal(set) var states: [UUID: InstanceState] = [:]
    @Published public internal(set) var instances: [UUID: [ApplicationProcess]] = [:]
    @Published public internal(set) var frontmostProfileID: UUID?
    @Published public internal(set) var lastClaude: ProcessIdentity?
    @Published public internal(set) var notice: String?
    @Published public internal(set) var persistentNotices: [String] = []
    @Published public internal(set) var noticeIssues: [String: String] = [:]
    public var onClaudeLaunched: (() -> Void)?
    public var onApplicationsChanged: (() -> Void)?
    public var onProfilesChanged: (() -> Void)?
    public var onProfilesRemoved: (() throws -> Void)?
    public var reopenAfterClientUpdate = true
    public var automaticActionsEnabled = true
    private var issues: [String: String] = [:]
    private var failedCorrections: Set<UUID> = []
    private var correctionIdentities: [UUID: ProcessIdentity] = [:]
    var userQuit: Set<UUID> = []
    var officialVersions: [ClientKind: String] = [:]
    var versionChanges: [ClientKind: Date] = [:]
    var restarts: [ClientKind: Date] = [:]
    var ownLaunches: Set<ProcessIdentity> = []
    var recentQuits: [UUID: Date?] = [:]
    var knownProcesses: Set<ProcessIdentity> = []
    var stoppedForUpdate: [UUID: (at: Date, fromOfficial: Bool)] = [:]
    var updateTask: Task<Void, Never>?
    var launchTask: Task<Void, Never>?

    public let accounts: AccountOperations
    let claudeCodeSessions: ClaudeCodeSessions
    var claudeCodeIssueIDs: Set<String> = []
    let store: ProfileStore
    let runtimes: RuntimeStore
    let locator: ClientLocator
    let workspace: any InstanceWorkspace
    let readArguments: (pid_t) -> [String]?
    let now: () -> Date
    let pause: () async -> Void
    var previous: [ProcessIdentity: UUID] = [:]
    var pending: [UUID: Pending] = [:]
    private var failures: [UUID: String] = [:]
    var quitRequests: Set<UUID> = []
    private var stopping: [UUID: Date] = [:]
    private var corrected: [UUID: Date] = [:]
    private var correctionTasks: [UUID: Task<Void, Never>] = [:]
    private var timer: Timer?
    private var stopObservingWorkspace: (() -> Void)?
    var isMonitoring = false
    private var catalogFailure: String?
    private var confirmation: (identities: [ProcessIdentity], message: String)?

    final class Pending {
        let token = UUID()
        let deadline: Date
        var lock: FileLock?
        var returned: ApplicationProcess?
        var task: Task<Void, Never>?
        init(deadline: Date, lock: FileLock) { self.deadline = deadline; self.lock = lock }
    }

    public init(store: ProfileStore, runtimes: RuntimeStore? = nil, locator: ClientLocator = ClientLocator(),
                accounts: AccountOperations? = nil, claudeCodeSessions: ClaudeCodeSessions = ClaudeCodeSessions(),
                workspace: (any InstanceWorkspace)? = nil,
                readArguments: @escaping (pid_t) -> [String]? = ProcessInspector.arguments,
                now: @escaping () -> Date = Date.init, pause: (() async -> Void)? = nil) {
        self.store = store
        self.accounts = accounts ?? AccountOperations(store: store)
        self.claudeCodeSessions = claudeCodeSessions
        self.runtimes = runtimes ?? RuntimeStore(root: store.paths.runtimes)
        self.locator = locator
        self.workspace = workspace ?? SystemInstanceWorkspace()
        self.readArguments = readArguments
        self.now = now
        self.pause = pause ?? { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    deinit {
        timer?.invalidate()
        stopObservingWorkspace?()
        for launch in pending.values { launch.task?.cancel() }
        for task in correctionTasks.values { task.cancel() }
    }

    public func state(for profile: Profile) -> InstanceState { states[profile.id] ?? .stopped }
    public func officialVersion(_ client: ClientKind) -> String { officialVersions[client] ?? "" }
    public func listings() throws -> [ProfileListing] {
        try refresh()
        return profiles.map {
            ProfileListing(profile: $0, state: state(for: $0), pid: instances[$0.id]?.first?.identity.pid,
                           dataDirectory: store.actualDirectories(for: $0).data?.path, application: locator.find($0.client),
                           homeDirectory: store.actualDirectories(for: $0).home?.path)
        }
    }
    public func dismissNotice() { if notice != nil { notice = nil } }
    func report(_ message: String) { if notice != message { notice = message } }
    public func beginOperation() {
        if notice != catalogFailure && !issues.values.contains(notice ?? "") { dismissNotice() }
    }
    private func reportConfirmation(_ identities: [ProcessIdentity], _ message: String) {
        confirmation = (identities, message)
        setIssue("confirmation", message)
        report(message)
    }

    func setIssue(_ key: String, _ message: String?) {
        let old = issues[key]
        issues[key] = message
        if message == nil, notice == old, old != nil { notice = nil }
        if noticeIssues != issues { noticeIssues = issues }
        let active = Array(Set(issues.values)).sorted()
        if persistentNotices != active { persistentNotices = active }
    }

    public var bundleIdentifiers: [ClientKind: String] {
        Dictionary(uniqueKeysWithValues: ClientKind.allCases.map { ($0, locator.find($0)?.bundleIdentifier ?? ClientSpec($0).bundleIdentifier) })
    }

    func processes() -> [ApplicationProcess] {
        let identifiers = Set(bundleIdentifiers.values)
        var current = workspace.applications.filter { !$0.isTerminated && identifiers.contains($0.bundleIdentifier) }
        // LaunchServices 尚未登记时，内核已确认的返回进程仍然有效。
        let known = instances.values.flatMap { $0 } + pending.values.compactMap(\.returned)
        for process in known where !current.contains(where: { $0.identity == process.identity }) && workspace.isAlive(process.identity) {
            current.append(process)
        }
        return current.map {
            var process = $0
            process.arguments = readArguments(process.identity.pid)
            return process
        }
    }

    public func refresh() throws {
        do {
            let catalog = try store.withLoadedCatalog { $0 }
            let loaded = Profile.panelOrder(catalog.profiles, groups: catalog.groups)
            let changed = profiles != loaded || groups != catalog.groups || catalogFailure != nil
            if groups != catalog.groups { groups = catalog.groups }
            if let catalogFailure, notice == catalogFailure { notice = nil }
            catalogFailure = nil
            if profiles != loaded { profiles = loaded }
            if changed { locator.refresh(); onProfilesChanged?() }
            let ids = Set(loaded.map(\.id))
            for id in failedCorrections.subtracting(ids) {
                failedCorrections.remove(id); correctionIdentities[id] = nil
                setIssue("correction-\(id)", nil)
            }
            for id in correctionTasks.keys where !ids.contains(id) {
                correctionTasks[id]?.cancel()
                correctionTasks[id] = nil
                correctionIdentities[id] = nil
                setIssue("correction-\(id)", nil)
                setIssue("ownership-\(id)", nil)
            }
        } catch {
            if lastClaude != nil { lastClaude = nil }
            let message = error.localizedDescription
            if catalogFailure != message { report(message) }
            catalogFailure = message
            throw error
        }
        let processes = processes()
        if let confirmation, !confirmation.identities.contains(where: workspace.isAlive) {
            if notice == confirmation.message { notice = nil }
            self.confirmation = nil
            setIssue("confirmation", nil)
        }
        let result = InstanceMatcher.match(processes: processes, profiles: profiles, store: store,
                                           bundleIdentifiers: bundleIdentifiers, previous: previous)
        previous = result.assignments
        for (id, identity) in correctionIdentities where result.bareCopies[identity] != id && !failedCorrections.contains(id) {
            correctionIdentities[id] = nil
            setIssue("correction-\(id)", nil)
            setIssue("ownership-\(id)", nil)
        }
        var found: [UUID: [ApplicationProcess]] = [:]
        for process in processes {
            guard let id = result.assignments[process.identity] else { continue }
            if let launch = pending[id], launch.returned == nil { continue }
            found[id, default: []].append(process)
        }
        for (id, launch) in Array(pending) {
            if let returned = launch.returned, found[id]?.contains(where: { $0.identity == returned.identity }) == true {
                launch.lock = nil
                pending[id] = nil
            } else if let returned = launch.returned, !workspace.isAlive(returned.identity) {
                fail(id, L("客户端在启动后立即退出，请查看客户端提示后重试。", "The client quit right after opening. Check any message it showed, then try again."))
            } else if now() >= launch.deadline {
                fail(id, L("20 秒内未能确认客户端归属，请稍后重试。", "Couldn’t identify the client within 20 seconds. Try again in a moment."))
            }
        }
        for id in found.keys {
            if failedCorrections.remove(id) != nil {
                correctionIdentities[id] = nil
                setIssue("correction-\(id)", nil)
            }
            found[id]?.sort { $0.identity.pid < $1.identity.pid }
            if let failure = failures.removeValue(forKey: id), notice == failure { notice = nil }
            stoppedForUpdate[id] = nil
            if instances[id] == nil && !quitRequests.contains(id) { userQuit.remove(id) }
        }
        trackClientUpdates(processes: processes, found: found)
        for (id, deadline) in recentQuits where deadline == nil && found[id] == nil { recentQuits[id] = now().addingTimeInterval(10) }
        recentQuits = recentQuits.filter { $0.value.map { $0 > now() } ?? true }
        if instances != found { instances = found }
        var nextStates: [UUID: InstanceState] = [:]
        for profile in profiles {
            let id = profile.id
            if quitRequests.contains(id) || (correctionTasks[id] != nil && found[id] == nil && pending[id] == nil) { nextStates[id] = .stopping }
            else if let requested = stopping[id], found[id] != nil {
                if now().timeIntervalSince(requested) >= 15 {
                    stopping[id] = nil
                    reportConfirmation(found[id]?.map(\.identity) ?? [], L("客户端仍在运行，可能在等你确认。请检查客户端窗口。", "The client is still running and may be waiting for you to confirm something. Check its window."))
                    nextStates[id] = .running
                } else { nextStates[id] = .stopping }
            } else if found[id] != nil { nextStates[id] = .running }
            else if pending[id] != nil { nextStates[id] = .starting }
            else { nextStates[id] = .stopped; stopping[id] = nil }
        }
        if states != nextStates { states = nextStates }
        let front = workspace.frontmost
        let frontID = front.flatMap { result.assignments[$0] }
        if frontmostProfileID != frontID { frontmostProfileID = frontID }
        if let front, front.startedAt != nil, front != lastClaude,
           processes.contains(where: { $0.identity == front && $0.bundleIdentifier == bundleIdentifiers[.claude] }) { lastClaude = front }
        guard isMonitoring else { return }
        checkClaudeCodeDirectories()
        guard automaticActionsEnabled else { return }
        reopenUpdatedProfiles()
        for (identity, id) in result.bareCopies {
            guard identity.startedAt != nil, pending[id] == nil, correctionTasks[id] == nil,
                  now().timeIntervalSince(corrected[id] ?? .distantPast) >= 20,
                  let profile = profiles.first(where: { $0.id == id }) else { continue }
            do { try store.validateForLaunch(profile); setIssue("ownership-\(id)", nil) }
            catch {
                correctionIdentities[id] = identity
                setIssue("ownership-\(id)", error.localizedDescription)
                if notice != error.localizedDescription { report(error.localizedDescription) }
                continue
            }
            corrected[id] = now()
            if found[id] == nil, states[id] != .stopping { states[id] = .stopping }
            correctionTasks[id] = Task { [weak self] in
                guard let self else { return }
                defer { self.correctionTasks[id] = nil; try? self.refresh() }
                do {
                    guard let target = self.processes().first(where: { $0.identity == identity }),
                          try await self.terminate([target], profile: profile, bareCopy: true) else { return }
                    let deadline = self.now().addingTimeInterval(15)
                    while self.workspace.isAlive(identity) {
                        try Task.checkCancellation()
                        guard self.now() < deadline else {
                            self.reportConfirmation([identity], L("副本仍在运行，可能在等你确认；请退出它后重新打开分身。", "A copy is still running and may be waiting for you to confirm something. Quit it, then open the profile again."))
                            return
                        }
                        await self.pause()
                    }
                    guard self.isMonitoring, !Task.isCancelled, self.profiles.contains(where: { $0.id == id }) else { return }
                    _ = try await self.open(profile)
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, self.profiles.contains(where: { $0.id == id }) else { return }
                    if !self.workspace.isAlive(identity) { self.failedCorrections.insert(id) }
                    self.correctionIdentities[id] = identity
                    self.setIssue("correction-\(id)", error.localizedDescription)
                    self.report(error.localizedDescription)
                }
            }
        }
    }

    private func fail(_ id: UUID, _ message: String) {
        pending[id]?.task?.cancel()
        pending[id]?.lock = nil
        pending[id] = nil
        failures[id] = message
        if states[id] != .stopped { states[id] = .stopped }
        report(message)
    }

    @discardableResult
    public func open(_ requested: Profile) async throws -> pid_t {
        beginOperation()
        try refresh()
        let id = requested.id
        recentQuits[id] = nil
        userQuit.remove(id)
        stoppedForUpdate[id] = nil
        guard let profile = profiles.first(where: { $0.id == id && $0.client == requested.client && $0.origin == requested.origin }) else {
            throw MultiRunError(L("分身已不在列表中，请刷新后重试。", "This profile is no longer in the list. Refresh and try again."))
        }
        if pending[id] != nil { return try await waitForLaunch(id) }
        if let running = instances[id]?.first { workspace.activate(running.identity); return running.identity.pid }
        let lock = try store.acquireProfileLock(id)
        try refresh()
        if let running = instances[id]?.first {
            workspace.activate(running.identity)
            return withExtendedLifetime(lock) { running.identity.pid }
        }
        try store.validateForLaunch(profile)
        let linkNotices = try accounts.reconcile(profile)
        if !linkNotices.isEmpty { report(linkNotices.joined(separator: "\n")) }
        guard let official = locator.find(profile.client) else {
            throw MultiRunError(L("没有找到 \(ClientSpec(profile.client).applicationName)，请先安装客户端后重试。", "\(ClientSpec(profile.client).applicationName) wasn’t found. Install the client and try again."))
        }
        let launch = Pending(deadline: now().addingTimeInterval(20), lock: lock)
        pending[id] = launch
        failures[id] = nil
        states[id] = .starting
        launch.task = Task { [weak self, weak launch] in
            guard let self, let launch else { return }
            await Task.yield()
            guard self.pending[id]?.token == launch.token else { return }
            do {
                let application = self.runtimes.application(for: profile, official: official.url, isRunning: self.isRuntimeRunning)
                let plan = try LaunchPlan(profile: profile, applicationURL: application, directories: self.store.directories(for: profile))
                let app = try await self.workspace.launch(plan)
                self.ownLaunches.insert(app.identity)
                guard self.pending[id]?.token == launch.token else { return }
                guard self.workspace.isAlive(app.identity) else { self.fail(id, L("客户端在启动后立即退出，请查看客户端提示后重试。", "The client quit right after opening. Check any message it showed, then try again.")); return }
                var checked = app
                checked.arguments = self.readArguments(app.identity.pid)
                if checked.arguments != nil {
                    let result = InstanceMatcher.match(processes: [checked], profiles: self.profiles, store: self.store,
                                                       bundleIdentifiers: self.bundleIdentifiers)
                    guard result.assignments[app.identity] == id else {
                        self.fail(id, L("系统返回了其他分身的实例，本次启动未成功；请检查客户端后重试。", "macOS returned another profile’s instance, so this one didn’t open. Check the client and try again."))
                        return
                    }
                }
                launch.returned = app
                try self.refresh()
                if profile.client == .claude { self.onClaudeLaunched?() }
            } catch {
                guard self.pending[id]?.token == launch.token else { return }
                self.fail(id, L("客户端启动失败：\(error.localizedDescription) 请根据上述原因检查客户端安装和权限后重试。", "The client couldn’t open: \(error.localizedDescription) Check the client’s installation and permissions, then try again."))
            }
        }
        return try await waitForLaunch(id)
    }

    private func waitForLaunch(_ id: UUID) async throws -> pid_t {
        while pending[id] != nil {
            if Task.isCancelled { throw CancellationError() }
            await pause()
            try refresh()
        }
        if let message = failures[id] { throw MultiRunError(message) }
        guard let process = instances[id]?.first else { throw MultiRunError(L("客户端已经退出，请重新打开分身。", "The client has already quit. Open the profile again.")) }
        return process.identity.pid
    }

    public func quit(_ requested: Profile) async throws {
        beginOperation()
        try refresh()
        guard profiles.contains(where: { $0.id == requested.id && $0.client == requested.client && $0.origin == requested.origin }) else {
            throw MultiRunError(L("分身已不在列表中，请刷新后重试。", "This profile is no longer in the list. Refresh and try again."))
        }
        guard !quitRequests.contains(requested.id), stopping[requested.id] == nil else { return }
        guard pending[requested.id] == nil else { throw MultiRunError(L("分身正在启动，请稍后再退出。", "The profile is still opening. Quit it in a moment.")) }
        let targets = instances[requested.id] ?? []
        _ = try confirmedQuitTargets(targets, profile: requested)
        // 没有历史匹配的不可读进程也不能当成已退出。
        if targets.isEmpty, processes().contains(where: { $0.bundleIdentifier == bundleIdentifiers[requested.client] && $0.arguments == nil }) {
            throw MultiRunError(L("暂时无法确认进程归属，已拒绝退出，请稍后重试。", "Can’t confirm which profile this process belongs to, so it wasn’t quit. Try again in a moment."))
        }
        guard !targets.isEmpty else { return }
        quitRequests.insert(requested.id)
        if states[requested.id] != .stopping { states[requested.id] = .stopping }
        defer {
            quitRequests.remove(requested.id)
            try? refresh()
        }
        do {
            userQuit.insert(requested.id)
            if try await terminate(targets, profile: requested) {
                stopping[requested.id] = now()
                recentQuits.updateValue(nil, forKey: requested.id)
            }
        } catch {
            userQuit.remove(requested.id)
            report(error.localizedDescription)
            throw error
        }
    }

    private func terminate(_ targets: [ApplicationProcess], profile: Profile, bareCopy: Bool = false) async throws -> Bool {
        let ready = targets.compactMap(\.identity.startedAt).map { $0.addingTimeInterval(5) }.max() ?? now()
        while now() < ready {
            try Task.checkCancellation()
            await pause()
        }
        try Task.checkCancellation()
        try refresh()
        if bareCopy {
            guard isMonitoring, pending[profile.id] == nil, profiles.contains(where: { $0.id == profile.id }) else { throw CancellationError() }
            try store.validateForLaunch(profile)
        }
        let identities = try confirmedQuitTargets(targets, profile: profile, bareCopy: bareCopy)
        for identity in identities {
            guard workspace.terminate(identity) else { throw MultiRunError(L("客户端拒绝退出，请检查它的窗口后重试。", "The client refused to quit. Check its window and try again.")) }
        }
        return !identities.isEmpty
    }

    private func confirmedQuitTargets(_ targets: [ApplicationProcess], profile: Profile, bareCopy: Bool = false) throws -> [ProcessIdentity] {
        let current = processes()
        var confirmed: [ProcessIdentity] = []
        for target in targets {
            guard target.identity.startedAt != nil,
                  !current.contains(where: { $0.identity.pid == target.identity.pid && $0.identity != target.identity }) else {
                throw MultiRunError(L("暂时无法确认进程归属，已拒绝退出，请稍后重试。", "Can’t confirm which profile this process belongs to, so it wasn’t quit. Try again in a moment."))
            }
            if !workspace.isAlive(target.identity) { continue }
            guard let process = current.first(where: { $0.identity == target.identity }), process.arguments != nil else {
                throw MultiRunError(L("暂时无法确认进程归属，已拒绝退出，请稍后重试。", "Can’t confirm which profile this process belongs to, so it wasn’t quit. Try again in a moment."))
            }
            let match = InstanceMatcher.match(processes: [process], profiles: profiles, store: store, bundleIdentifiers: bundleIdentifiers)
            guard (bareCopy ? match.bareCopies[process.identity] : match.assignments[process.identity]) == profile.id else {
                throw MultiRunError(L("暂时无法确认进程归属，已拒绝退出，请稍后重试。", "Can’t confirm which profile this process belongs to, so it wasn’t quit. Try again in a moment."))
            }
            confirmed.append(process.identity)
        }
        return confirmed
    }

    public func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        stopObservingWorkspace = workspace.observeChanges { [weak self] app in
            guard let self else { return }
            self.locator.refresh(); self.onApplicationsChanged?()
            if app?.bundleIdentifier == self.bundleIdentifiers[.claude] { self.onClaudeLaunched?() }
            try? self.refresh()
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in try? self?.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        do {
            try refresh()
            guard automaticActionsEnabled else { return }
            try accounts.cleanupPartials()
            let warnings = try runtimes.cleanup(using: store, isRunning: isRuntimeRunning)
            if !warnings.isEmpty { report(warnings.joined(separator: "\n")) }
        } catch { report(error.localizedDescription) }
    }

    public func stopMonitoring() {
        isMonitoring = false
        for id in claudeCodeIssueIDs { setIssue("claude-code-" + id, nil) }
        claudeCodeIssueIDs = []
        launchTask?.cancel(); launchTask = nil
        updateTask?.cancel(); updateTask = nil
        for task in correctionTasks.values { task.cancel() }
        correctionTasks.removeAll()
        timer?.invalidate(); timer = nil
        stopObservingWorkspace?()
        stopObservingWorkspace = nil
    }
}
