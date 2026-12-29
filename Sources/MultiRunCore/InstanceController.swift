import AppKit
import Combine

public enum InstanceState: String, Codable, Sendable {
    case stopped, starting, running, stopping
}

@MainActor
public final class InstanceController: ObservableObject {
    @Published public internal(set) var profiles: [Profile]
    @Published public internal(set) var groups: [ProfileGroup] = []
    @Published public internal(set) var states: [UUID: InstanceState] = [:]
    @Published public internal(set) var instances: [UUID: [ApplicationProcess]] = [:]
    @Published public internal(set) var frontmostProfileID: UUID?
    @Published public internal(set) var lastClaude: ProcessIdentity?
    @Published public internal(set) var lastLaunched: [UUID: Date] = [:]
    @Published public internal(set) var notice: String?
    @Published public internal(set) var persistentNotices: [String] = []
    @Published public internal(set) var noticeIssues: [String: String] = [:]
    public var onClaudeLaunched: (() -> Void)?
    public var onApplicationsChanged: (() -> Void)?
    public var onProfilesChanged: (() -> Void)?
    public var onProfilesRemoved: (() throws -> Void)?
    public var reopenAfterClientUpdate: Bool = true
    public var automaticActionsEnabled: Bool = true
    public let accounts: AccountOperations

    let store: ProfileStore
    let runtimes: RuntimeStore
    let locator: ClientLocator
    let workspace: any InstanceWorkspace
    let readArguments: (pid_t) -> [String]?
    let now: () -> Date
    let pause: () async -> Void
    let claudeCodeSessions: ClaudeCodeSessions
    var quitRequests: Set<UUID> = []
    private struct QuitConfirmation {
        let targets: Set<ProcessIdentity>
        let sentAt: Date
        var timedOut = false
    }
    private var quitConfirmations: [UUID: QuitConfirmation] = [:]
    var userQuit: Set<UUID> = []
    var recentlyQuit: [UUID: Date] = [:]
    private var launches: [UUID: Task<pid_t, Error>] = [:]
    private var pendingLaunch: LaunchReply?
    private var returnedProcesses: [ProcessIdentity: ApplicationProcess] = [:]
    var ownLaunches: Set<ProcessIdentity> = []
    private var knownProfilePIDs: [pid_t: UUID] = [:]
    private var failedLaunchTimes: [UUID: Date] = [:]
    private var corrections: [UUID: Task<Void, Never>] = [:]
    private var correctedAt: [UUID: Date] = [:]
    // 裸副本正在用默认分身的数据，要尽快退出；实测两个客户端启动 0.3 秒后就能正常退出。
    private static let bareCopyMinimumAge: TimeInterval = 0.5
    private var persistentKeys: Set<String> = []
    private var observation: (() -> Void)?
    private var timer: Timer?
    var isMonitoring: Bool { observation != nil }
    var startupTask: Task<Void, Never>?
    var updateTask: Task<Void, Never>?
    var versions: [ClientKind: String] = [:]
    var officialApps: [ClientKind: ClientApplication] = [:]
    var updateHistory: [ClientKind: ClientUpdateHistory] = [:]
    var updateCandidates: [UUID: UpdateCandidate] = [:]
    var observedProcesses: Set<ProcessIdentity> = []

    public init(store: ProfileStore, runtimes: RuntimeStore? = nil, locator: ClientLocator = ClientLocator(),
                accounts: AccountOperations? = nil, claudeCodeSessions: ClaudeCodeSessions = ClaudeCodeSessions(),
                workspace: (any InstanceWorkspace)? = nil,
                readArguments: @escaping (pid_t) -> [String]? = ProcessInspector.arguments,
                now: @escaping () -> Date = Date.init, pause: (() async -> Void)? = nil) {
        self.store = store; self.runtimes = runtimes ?? RuntimeStore(root: store.paths.runtimes)
        self.locator = locator; self.accounts = accounts ?? AccountOperations(store: store)
        self.claudeCodeSessions = claudeCodeSessions
        self.workspace = workspace ?? SystemInstanceWorkspace()
        self.readArguments = readArguments; self.now = now
        self.pause = pause ?? { try? await Task.sleep(nanoseconds: 100_000_000) }
        profiles = ClientKind.allCases.map(Profile.system)
    }

    deinit {
        timer?.invalidate()
        observation?()
        startupTask?.cancel()
        updateTask?.cancel()
        corrections.values.forEach { $0.cancel() }
    }

    public func state(for profile: Profile) -> InstanceState { states[profile.id] ?? .stopped }
    public func officialVersion(_ client: ClientKind) -> String { versions[client] ?? "" }
    public func listings() throws -> [ProfileListing] {
        try refresh()
        return profiles.map { profile in
            let directories = store.actualDirectories(for: profile)
            return ProfileListing(profile: profile, state: state(for: profile), pid: instances[profile.id]?.first?.identity.pid,
                                  dataDirectory: directories.data?.path, application: officialApps[profile.client], homeDirectory: directories.home?.path)
        }
    }
    public func dismissNotice() { if notice != nil { notice = nil } }
    public func beginOperation() {
        if let notice, !persistentNotices.contains(notice) { dismissNotice() }
    }

    enum IssuePresentation {
        case current, persistent, persistentAndCurrent
    }

    func setIssue(_ key: String, _ message: String?, presentation: IssuePresentation = .current) {
        let previous = noticeIssues[key]
        if presentation != .current { persistentKeys.insert(key) }
        if message == nil { persistentKeys.remove(key) }
        if previous != message {
            noticeIssues[key] = message
            if let message, presentation != .persistent { notice = message }
            else if notice == previous && previous != nil { notice = nil }
        }
        let messages = Array(Set(persistentKeys.compactMap { noticeIssues[$0] })).sorted()
        if messages != persistentNotices { persistentNotices = messages }
    }

    public var bundleIdentifiers: [ClientKind: String] {
        Dictionary(uniqueKeysWithValues: ClientKind.allCases.map { ($0, locator.find($0)?.bundleIdentifier ?? ClientSpec($0).bundleIdentifier) })
    }

    func currentProfile(_ requested: Profile, in catalog: [Profile]? = nil, missing: String? = nil) throws -> Profile {
        let listed = try catalog ?? store.load()
        guard let current = listed.first(where: {
            $0.id == requested.id && $0.client == requested.client && $0.origin == requested.origin
        }) else {
            throw MultiRunError(missing ?? L("分身已不在列表中，请刷新后重试。", "This profile is no longer in the list. Refresh and try again."))
        }
        return current
    }

    private func liveApplications() -> [ApplicationProcess] {
        var snapshot = workspace.applications.filter { !$0.isTerminated }
        let listedPIDs = Set(snapshot.map { $0.identity.pid })
        let known = instances.values.flatMap { $0 } + Array(returnedProcesses.values)
        for process in known where !listedPIDs.contains(process.identity.pid) && workspace.isAlive(process.identity) {
            if !snapshot.contains(where: { $0.identity == process.identity }) { snapshot.append(process) }
        }
        return snapshot
    }

    func processSnapshot() -> [ApplicationProcess] {
        let identifiers = Set(bundleIdentifiers.values)
        return liveApplications().compactMap { process in
            guard identifiers.contains(process.bundleIdentifier) else { return nil }
            var fresh = process
            fresh.arguments = readArguments(process.identity.pid)
            if process.identity.startedAt != nil && !workspace.isAlive(process.identity) { return nil }
            return fresh
        }
    }

    func match(_ processes: [ApplicationProcess], profiles candidates: [Profile]? = nil, previous: [ProcessIdentity: UUID] = [:]) -> InstanceMatcher.Result {
        InstanceMatcher.match(processes: processes, profiles: candidates ?? profiles, store: store, bundleIdentifiers: bundleIdentifiers, previous: previous)
    }

    public func refresh() throws {
        let catalog: ProfileStore.Catalog
        do { catalog = try store.withLoadedCatalog { $0 } }
        catch {
            if lastClaude != nil { lastClaude = nil }
            setIssue("catalog", error.localizedDescription, presentation: .persistentAndCurrent)
            throw error
        }
        setIssue("catalog", nil)
        let ordered = Profile.panelOrder(catalog.profiles, groups: catalog.groups)
        let profilesChanged = profiles != ordered || groups != catalog.groups
        if profiles != ordered { profiles = ordered }
        if groups != catalog.groups { groups = catalog.groups }
        locator.refresh()
        let previousApps = officialApps, previousVersions = versions

        let processes = processSnapshot()
        returnedProcesses = returnedProcesses.filter { workspace.isAlive($0.key) }
        let previous = Dictionary(uniqueKeysWithValues: instances.flatMap { id, processes in processes.map { ($0.identity, id) } })
        let matched = match(processes, previous: previous)
        var observed: [UUID: [ApplicationProcess]] = [:]
        for process in processes {
            if let id = matched.assignments[process.identity] {
                observed[id, default: []].append(process)
                if isMonitoring { knownProfilePIDs[process.identity.pid] = id }
            }
        }
        for id in observed.keys { observed[id]?.sort { $0.identity.pid < $1.identity.pid } }
        let found = observed.filter { launches[$0.key] == nil }
        trackClientUpdates(processes: processes, found: found)
        let ids = Set(profiles.map(\.id))
        for id in ids {
            if found[id] != nil {
                if recentlyQuit.removeValue(forKey: id) != nil { userQuit.remove(id) }
                setIssue("launch-\(id)", nil)
                setIssue("correction-\(id)", nil)
            } else if instances[id] != nil && userQuit.contains(id) {
                recentlyQuit[id] = now()
            }
            updateQuitConfirmation(id, processes: found[id] ?? [])
        }
        for id in Set(quitConfirmations.keys).subtracting(ids) {
            quitConfirmations[id] = nil
            quitRequests.remove(id)
        }
        for id in Set(corrections.keys).subtracting(ids) { cancelCorrection(id) }
        userQuit.formIntersection(ids)
        recentlyQuit = recentlyQuit.filter { ids.contains($0.key) }
        correctedAt = correctedAt.filter { ids.contains($0.key) }
        failedLaunchTimes = failedLaunchTimes.filter { ids.contains($0.key) }
        for key in Array(noticeIssues.keys) {
            if let id = UUID(uuidString: String(key.suffix(36))), !ids.contains(id) { setIssue(key, nil) }
        }
        if instances != found { instances = found }
        publishStates()
        let front = workspace.frontmost
        let frontID = front.flatMap { $0.startedAt == nil ? nil : matched.assignments[$0] }
        if frontmostProfileID != frontID { frontmostProfileID = frontID }
        if let front, front.startedAt != nil, workspace.isAlive(front), processes.contains(where: {
            $0.identity == front && $0.bundleIdentifier == bundleIdentifiers[.claude]
        }), lastClaude != front { lastClaude = front }
        recordLaunchTimes(observed)

        if profilesChanged { onProfilesChanged?() }
        if previousApps != officialApps || previousVersions != versions { onApplicationsChanged?() }
        if isMonitoring {
            if automaticActionsEnabled {
                correctBareCopies(matched.bareCopies)
                reopenUpdatedProfiles()
            }
            checkClaudeCode()
        }
    }

    private func updateQuitConfirmation(_ id: UUID, processes: [ApplicationProcess]) {
        guard var confirmation = quitConfirmations[id] else { return }
        if !processes.contains(where: { confirmation.targets.contains($0.identity) }) {
            quitConfirmations[id] = nil
            quitRequests.remove(id)
            setIssue("quit-\(id)", nil)
            if !processes.isEmpty { userQuit.remove(id) }
        } else if !confirmation.timedOut && now().timeIntervalSince(confirmation.sentAt) >= 15 {
            confirmation.timedOut = true
            quitConfirmations[id] = confirmation
            quitRequests.remove(id)
            setIssue("quit-\(id)", Self.confirmationMessage, presentation: .persistentAndCurrent)
        }
    }

    private func recordLaunchTimes(_ found: [UUID: [ApplicationProcess]]) {
        let ids = Set(profiles.map(\.id))
        var records = store.lastLaunched().filter { ids.contains($0.key) }
        var new: [UUID: Date] = [:]
        for (id, processes) in found {
            guard let time = processes.compactMap({ $0.identity.startedAt }).max(),
                  time > max(records[id] ?? .distantPast, failedLaunchTimes[id] ?? .distantPast) else { continue }
            new[id] = time
        }
        if !new.isEmpty {
            do {
                records = try store.recordLaunches(new).filter { ids.contains($0.key) }
                for id in new.keys { failedLaunchTimes[id] = nil }
            } catch {
                failedLaunchTimes.merge(new) { max($0, $1) }
                Log.write(L("无法记录上次启动时间：", "Couldn’t record the last launch time: ") + error.localizedDescription)
            }
        }
        if lastLaunched != records { lastLaunched = records }
    }

    func publishStates() {
        let updated = Dictionary(uniqueKeysWithValues: profiles.map { profile -> (UUID, InstanceState) in
            let id = profile.id
            if quitRequests.contains(id) || corrections[id] != nil { return (id, .stopping) }
            if launches[id] != nil { return (id, .starting) }
            return (id, instances[id]?.isEmpty == false ? .running : .stopped)
        })
        if states != updated { states = updated }
    }

    @discardableResult
    public func open(_ requested: Profile) async throws -> pid_t {
        if let task = launches[requested.id] {
            _ = try currentProfile(requested)
            return try await task.value
        }
        beginOperation()
        let id = requested.id
        try Task.checkCancellation()
        setIssue("launch-\(id)", nil)
        do {
            try refresh()
            let profile = try currentProfile(requested)
            userQuit.remove(id); recentlyQuit[id] = nil; updateCandidates[id] = nil
            if let process = instances[id]?.first {
                workspace.activate(process.identity)
                return process.identity.pid
            }
            let lock = try store.acquireProfileLock(id)
            try refresh()
            let latest = try currentProfile(profile)
            if let process = instances[id]?.first {
                workspace.activate(process.identity)
                return withExtendedLifetime(lock) { process.identity.pid }
            }
            let task = Task { @MainActor in
                defer { withExtendedLifetime(lock) {} }
                return try await self.launch(latest)
            }
            launches[id] = task
            publishStates()
            return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        } catch {
            try? refresh()
            publishStates()
            if launches[id] == nil && noticeIssues["catalog"] != error.localizedDescription {
                setIssue("launch-\(id)", error.localizedDescription)
            }
            throw error
        }
    }

    private final class LaunchReply {
        var startedAt: Date?
        var result: Result<ApplicationProcess, Error>?
    }

    private func launch(_ profile: Profile) async throws -> pid_t {
        let id = profile.id
        defer { launches[id] = nil; try? refresh(); publishStates() }
        try Task.checkCancellation()
        try store.validateForLaunch(profile)
        let warnings = try accounts.reconcile(profile)
        if !warnings.isEmpty { notice = warnings.joined(separator: "\n") }
        guard let official = locator.find(profile.client) else {
            let name = ClientSpec(profile.client).applicationName
            throw MultiRunError(L("没有找到 \(name)，请先安装客户端后重试。", "\(name) wasn’t found. Install the client and try again."))
        }
        let app = runtimes.application(for: profile, official: official.url, profileIsRunning: false, isRunning: isApplicationRunning)
        let plan = try LaunchPlan(profile: profile, applicationURL: app, directories: store.directories(for: profile))
        while let pending = pendingLaunch {
            try Task.checkCancellation()
            if let startedAt = pending.startedAt, now().timeIntervalSince(startedAt) >= 10 { break }
            if let result = pending.result {
                guard let process = try? result.get(), !process.isTerminated,
                      process.identity.startedAt == nil || workspace.isAlive(process.identity),
                      !workspace.hasVisibleWindow(pid: process.identity.pid) else { break }
            }
            await pause()
        }
        try Task.checkCancellation()
        let reply = LaunchReply()
        // 先占住启动位置，避免其他任务抢在系统启动请求发出之前放行。
        pendingLaunch = reply
        var confirmed = false
        let workspace = self.workspace
        let request = Task { @MainActor in
            do {
                try Task.checkCancellation()
                reply.startedAt = now()
                if profile.client == .claude { pendingLaunch = nil }
                reply.result = .success(try await workspace.launch(plan))
            }
            catch { reply.result = .failure(error) }
        }
        defer {
            request.cancel()
            if !confirmed && pendingLaunch === reply { pendingLaunch = nil }
        }
        while reply.startedAt.map({ now().timeIntervalSince($0) < 20 }) ?? true {
            try Task.checkCancellation()
            if let result = reply.result {
                var process: ApplicationProcess
                do { process = try result.get() }
                catch {
                    let reason = error.localizedDescription
                    throw MultiRunError(L("客户端启动失败：\(reason) 请根据上述原因检查客户端安装和权限后重试。", "The client couldn’t open: \(reason) Check the client’s installation and permissions, then try again."))
                }
                // 一启动就崩溃时，退出通知可能在启动失败之后才到，不能当成别人启动的副本。
                if isMonitoring && knownProfilePIDs[process.identity.pid] == nil { knownProfilePIDs[process.identity.pid] = id }
                if process.isTerminated || (process.identity.startedAt != nil && !workspace.isAlive(process.identity)) {
                    throw MultiRunError(L("客户端在启动后立即退出，请查看客户端提示后重试。", "The client quit right after opening. Check any message it showed, then try again."))
                }
                // 不能仅凭 PID 把未知启动时间的回调归给后来登记的进程。
                process.arguments = process.identity.startedAt.map { _ in readArguments(process.identity.pid) } ?? nil
                if process.identity.startedAt != nil && workspace.isAlive(process.identity), process.arguments != nil {
                    let catalog = try store.load()
                    _ = try currentProfile(profile, in: catalog)
                    guard match([process], profiles: catalog).assignments[process.identity] == id else {
                        throw MultiRunError(L("系统返回了其他分身的实例，本次启动未成功；请检查客户端后重试。", "macOS returned another profile’s instance, so this one didn’t open. Check the client and try again."))
                    }
                    ownLaunches.insert(process.identity)
                    returnedProcesses[process.identity] = process
                    if isMonitoring { knownProfilePIDs[process.identity.pid] = id }
                    if profile.client == .claude { onClaudeLaunched?() }
                    confirmed = true
                    return process.identity.pid
                }
            }
            await pause()
        }
        throw MultiRunError(L("20 秒内未能确认客户端归属，请稍后重试。", "Couldn’t identify the client within 20 seconds. Try again in a moment."))
    }

    func isApplicationRunning(_ url: URL) -> Bool {
        liveApplications().contains { $0.bundleURL.map { FileSafety.samePath($0, url) } ?? false }
    }

    static var confirmationMessage: String {
        L("客户端仍在运行，可能在等你确认。请检查客户端窗口。", "The client is still running and may be waiting for you to confirm something. Check its window.")
    }
    static var uncertainQuit: MultiRunError {
        MultiRunError(L("暂时无法确认进程归属，已拒绝退出，请稍后重试。", "Can’t confirm which profile this process belongs to, so it wasn’t quit. Try again in a moment."))
    }

    public func quit(_ requested: Profile) async throws {
        beginOperation()
        try refresh()
        let profile = try currentProfile(requested), id = profile.id
        guard launches[id] == nil else {
            throw MultiRunError(L("分身正在启动，请稍后再退出。", "The profile is still opening. Quit it in a moment."))
        }
        guard !quitRequests.contains(id) else { return }
        let targets = instances[id] ?? []
        let fresh = processSnapshot()
        let matched = match(fresh)
        if targets.isEmpty && fresh.contains(where: { $0.bundleIdentifier == bundleIdentifiers[profile.client] && $0.arguments == nil }) {
            throw Self.uncertainQuit
        }
        for target in targets {
            let identity = target.identity
            guard identity.startedAt != nil else { throw Self.uncertainQuit }
            if workspace.isAlive(identity) {
                guard matched.assignments[identity] == id else { throw Self.uncertainQuit }
            } else if fresh.contains(where: { $0.identity.pid == identity.pid }) {
                throw Self.uncertainQuit
            }
        }
        guard !targets.isEmpty else {
            userQuit.insert(id)
            updateCandidates[id] = nil
            return
        }
        userQuit.insert(id)
        updateCandidates[id] = nil
        setIssue("quit-\(id)", nil)
        quitConfirmations[id] = nil
        quitRequests.insert(id)
        publishStates()
        defer {
            if quitConfirmations[id] == nil { quitRequests.remove(id) }
            try? refresh()
            publishStates()
        }
        do {
            for target in targets {
                let identity = target.identity
                try await waitUntilMature(identity)
                let catalog = try store.load()
                _ = try currentProfile(profile, in: catalog)
                let latest = processSnapshot()
                if !workspace.isAlive(identity) {
                    if latest.contains(where: { $0.identity.pid == identity.pid }) { throw Self.uncertainQuit }
                    continue
                }
                guard match(latest, profiles: catalog).assignments[identity] == id else { throw Self.uncertainQuit }
                guard workspace.terminate(identity) else {
                    throw MultiRunError(L("客户端拒绝退出，请检查它的窗口后重试。", "The client refused to quit. Check its window and try again."))
                }
            }
            quitConfirmations[id] = QuitConfirmation(targets: Set(targets.map(\.identity)), sentAt: now())
        } catch {
            quitConfirmations[id] = nil
            throw error
        }
    }

    func waitUntilMature(_ identity: ProcessIdentity, minimumAge: TimeInterval = 5) async throws {
        guard let started = identity.startedAt else { throw Self.uncertainQuit }
        while now().timeIntervalSince(started) < minimumAge {
            try Task.checkCancellation()
            await pause()
        }
        try Task.checkCancellation()
    }

    public func startMonitoring() {
        guard !isMonitoring else { return }
        observation = workspace.observeChanges { [weak self] change in
            guard let self else { return }
            if case .launched(let process) = change, process.bundleIdentifier == self.bundleIdentifiers[.claude] {
                self.onClaudeLaunched?()
            }
            if case .terminated(let process) = change { self.correctTerminatedCopy(process) }
            try? self.refresh()
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { try? self?.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        do {
            try refresh()
            if automaticActionsEnabled {
                try accounts.cleanupPartials()
                let warnings = try runtimes.cleanup(using: store, isRunning: isApplicationRunning)
                if !warnings.isEmpty { notice = warnings.joined(separator: "\n") }
            }
        } catch { if notice == nil { notice = error.localizedDescription } }
    }

    public func stopMonitoring() {
        observation?(); observation = nil
        timer?.invalidate(); timer = nil
        startupTask?.cancel()
        updateTask?.cancel()
        for task in corrections.values { task.cancel() }
        corrections.removeAll()
        knownProfilePIDs.removeAll()
        for key in Array(noticeIssues.keys) where key.hasPrefix("claude-code-") { setIssue(key, nil) }
        publishStates()
    }

    private func correctBareCopies(_ candidates: [ProcessIdentity: UUID]) {
        for (identity, id) in candidates.sorted(by: { $0.key.pid < $1.key.pid }) {
            guard identity.startedAt != nil else { continue }
            scheduleCorrection(id, identity: identity)
        }
    }

    private func correctTerminatedCopy(_ process: ApplicationProcess) {
        let pid = process.identity.pid
        // 刷新可能先于退出通知，已确认归属的 PID 要保留到收到通知。
        let knownProfile = knownProfilePIDs.removeValue(forKey: pid)
        guard let url = process.bundleURL, let id = RuntimeStore.owner(of: url, root: store.paths.runtimes),
              let profile = profiles.first(where: { $0.id == id && $0.origin != .system }),
              process.bundleIdentifier == bundleIdentifiers[profile.client],
              knownProfile != id,
              instances[id]?.contains(where: { $0.identity.pid == pid }) != true,
              !returnedProcesses.keys.contains(where: { $0.pid == pid }),
              !ownLaunches.contains(where: { $0.pid == pid }),
              instances[id]?.contains(where: { workspace.isAlive($0.identity) }) != true else { return }
        scheduleCorrection(id, identity: ProcessIdentity(pid: pid, startedAt: nil))
    }

    private func scheduleCorrection(_ id: UUID, identity: ProcessIdentity) {
        guard isMonitoring, automaticActionsEnabled, corrections[id] == nil, launches[id] == nil, !quitRequests.contains(id),
              now().timeIntervalSince(correctedAt[id] ?? .distantPast) >= 20,
              let profile = profiles.first(where: { $0.id == id }), profile.origin != .system else { return }
        do {
            // 正在修改分身时不安排新的纠正，等待持锁操作完成。
            let lock = try store.acquireProfileLock(id)
            defer { withExtendedLifetime(lock) {} }
            try store.validateForLaunch(profile)
        } catch FileLockFailure.busy { return }
        catch {
            setIssue("correction-\(id)", error.localizedDescription, presentation: .persistent)
            return
        }
        let scheduledAt = now()
        correctedAt[id] = scheduledAt
        corrections[id] = Task { await self.correctBareCopy(profile, identity: identity, scheduledAt: scheduledAt) }
        publishStates()
    }

    func cancelCorrection(_ id: UUID) {
        corrections.removeValue(forKey: id)?.cancel()
        publishStates()
    }

    private func correctBareCopy(_ profile: Profile, identity: ProcessIdentity, scheduledAt: Date) async {
        let id = profile.id
        defer {
            if correctedAt[id] == scheduledAt { corrections[id] = nil; publishStates() }
        }
        do {
            if identity.startedAt != nil {
                try await waitUntilMature(identity, minimumAge: Self.bareCopyMinimumAge)
            }
            try Task.checkCancellation()
            guard isMonitoring, automaticActionsEnabled, launches[id] == nil, !quitRequests.contains(id) else { return }
            var lock: FileLock? = try store.acquireProfileLock(id)
            defer { withExtendedLifetime(lock) {} }
            let current = try currentProfile(profile)
            try store.validateForLaunch(current)
            if identity.startedAt != nil, workspace.isAlive(identity) {
                let stillBare = match(processSnapshot()).bareCopies[identity] == id
                if workspace.isAlive(identity) {
                    guard stillBare else { return }
                    guard workspace.terminate(identity) || !workspace.isAlive(identity) else { throw Self.uncertainQuit }
                }
                let deadline = now().addingTimeInterval(15)
                while workspace.isAlive(identity) && now() < deadline {
                    try Task.checkCancellation()
                    await pause()
                }
                try Task.checkCancellation()
                guard !workspace.isAlive(identity) else {
                    throw MultiRunError(L("副本仍在运行，可能在等你确认；请退出它后重新打开分身。", "A copy is still running and may be waiting for you to confirm something. Quit it, then open the profile again."))
                }
            }
            let latest = processSnapshot()
            guard !latest.contains(where: { $0.identity.pid == identity.pid }),
                  !match(latest).bareCopies.values.contains(id) else { return }
            lock = nil
            try refresh()
            guard isMonitoring, automaticActionsEnabled, launches[id] == nil, !quitRequests.contains(id),
                  instances[id]?.isEmpty != false else { return }
            updateCandidates[id] = nil
            corrections[id] = nil
            _ = try await open(current)
        } catch is CancellationError {
        } catch FileLockFailure.busy {
        } catch {
            if isMonitoring && !Task.isCancelled && (try? currentProfile(profile)) != nil {
                setIssue("correction-\(id)", error.localizedDescription, presentation: .persistent)
            }
        }
    }
}
