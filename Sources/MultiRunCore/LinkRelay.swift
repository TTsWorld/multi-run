// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit
import Combine

@MainActor
public protocol LinkRelaySystem: AnyObject {
    var handler: ClientApplication? { get }
    var applications: [ApplicationProcess] { get }
    var frontmost: ProcessIdentity? { get }
    func setHandler(_ application: ClientApplication) async throws
    func send(_ url: URL, to process: ProcessIdentity) async throws
    func activate(_ process: ProcessIdentity)
    func open(_ url: URL, with application: ClientApplication) async throws
}

@MainActor
public final class SystemLinkRelaySystem: LinkRelaySystem {
    private let claudeBundleIdentifier: String
    private let identify: (pid_t) -> ProcessIdentity?
    private let permission: (ProcessIdentity, Bool) -> OSStatus
    private let deliver: (URL, ProcessIdentity, NSAppleEventDescriptor.SendOptions) throws -> Void
    public convenience init(claudeBundleIdentifier: String = ClientSpec(.claude).bundleIdentifier) {
        self.init(claudeBundleIdentifier: claudeBundleIdentifier, identify: { ProcessInspector.identity(pid: $0) }, permission: { process, ask in
            let target = NSAppleEventDescriptor(processIdentifier: process.pid)
            return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kInternetEventClass), AEEventID(kAEGetURL), ask)
        }, deliver: Self.deliverURL)
    }
    init(claudeBundleIdentifier: String = ClientSpec(.claude).bundleIdentifier, identify: @escaping (pid_t) -> ProcessIdentity?,
         permission: @escaping (ProcessIdentity, Bool) -> OSStatus, deliver: @escaping (URL, ProcessIdentity, NSAppleEventDescriptor.SendOptions) throws -> Void) {
        self.claudeBundleIdentifier = claudeBundleIdentifier; self.identify = identify; self.permission = permission; self.deliver = deliver
    }
    public var handler: ClientApplication? {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://")!),
              let id = ClientLocator.info(url)?["CFBundleIdentifier"] as? String else { return nil }
        return ClientApplication(url: url, bundleIdentifier: id)
    }
    public var applications: [ApplicationProcess] {
        NSWorkspace.shared.runningApplications.map { app in
            var process = SystemInstanceWorkspace.snapshot(app)
            if process.bundleIdentifier == claudeBundleIdentifier { process.arguments = ProcessInspector.arguments(pid: process.identity.pid) }
            return process
        }
    }
    public var frontmost: ProcessIdentity? { NSWorkspace.shared.frontmostApplication.map { SystemInstanceWorkspace.snapshot($0).identity } }
    public func activate(_ process: ProcessIdentity) { SystemInstanceWorkspace().activate(process) }
    public func setHandler(_ application: ClientApplication) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.setDefaultApplication(at: application.url, toOpenURLsWithScheme: "claude") { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    public func send(_ url: URL, to process: ProcessIdentity) async throws {
        guard process.startedAt != nil, identify(process.pid) == process else {
            throw MultiRunError(L("Claude 进程已改变，请重新发起登录。", "The Claude process has changed. Start signing in again."))
        }
        let permission = permission
        let status = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var status = permission(process, false)
                if status == errAEEventWouldRequireUserConsent { status = permission(process, true) }
                continuation.resume(returning: status)
            }
        }
        guard status == noErr else { throw MultiRunError(L("无法把登录链接交给这个窗口，请在系统设置 → 隐私与安全性 → 自动化中允许 Multi-run 控制 Claude，然后重新登录。", "Couldn’t pass the sign-in link to that window. In System Settings → Privacy & Security → Automation, allow Multi-run to control Claude, then sign in again.")) }
        guard identify(process.pid) == process else { throw MultiRunError(L("Claude 进程已改变，请重新发起登录。", "The Claude process has changed. Start signing in again.")) }
        try deliver(url, process, .noReply)
    }
    private static func deliverURL(_ url: URL, to process: ProcessIdentity, options: NSAppleEventDescriptor.SendOptions) throws {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                          targetDescriptor: NSAppleEventDescriptor(processIdentifier: process.pid),
                                          returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: url.absoluteString), forKeyword: keyDirectObject)
        _ = try event.sendEvent(options: options, timeout: 5)
    }
    public func open(_ url: URL, with application: ClientApplication) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open([url], withApplicationAt: application.url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}

@MainActor
public final class LinkRelay: ObservableObject {
    public enum MultiClaudeAction: Equatable, Sendable { case none, check, terminated }

    nonisolated public static func multiClaudeAction(wasRunning: Bool, isRunning: Bool) -> MultiClaudeAction {
        if !wasRunning && isRunning { return .check }
        if wasRunning && !isRunning { return .terminated }
        return .none
    }

    public var preferredTarget: ProcessIdentity?
    public var isPaused = false
    public var multiClaudeIsRunning: Bool { system.applications.contains { !$0.isTerminated && $0.bundleIdentifier == "me.somalabs.multiclaude" } }
    @Published public private(set) var isSettingHandler = false
    @Published public private(set) var notice: String?
    private let system: any LinkRelaySystem
    private let store: ProfileStore
    private let own: ClientApplication
    private let official: ClientApplication
    private let disabled: Bool
    private let sleep: (TimeInterval) async -> Void
    private let now: () -> Date
    private var enabled = true
    private var wantsTakeover = false
    private var exiting = false
    private var worker: Task<Void, Never>?
    private var scheduled: [UUID: Task<Void, Never>] = [:]
    private var catalogFailure: String?
    private var settingFailure: String?
    private func report(_ message: String) { if notice != message { notice = message } }
    private func clearNotice(matching message: String?) {
        if let message, notice == message { notice = nil }
    }

    public init(store: ProfileStore, own: ClientApplication, official: ClientApplication,
                system: (any LinkRelaySystem)? = nil, options: DevelopmentOptions = DevelopmentOptions(),
                now: @escaping () -> Date = Date.init, sleep: ((TimeInterval) async -> Void)? = nil) {
        self.store = store
        self.own = own
        self.official = official
        self.system = system ?? (store.paths.isIsolated
            ? RecordingLinkRelaySystem(handler: official, recorder: SystemCallRecorder(file: store.paths.systemCalls))
            : SystemLinkRelaySystem(claudeBundleIdentifier: official.bundleIdentifier))
        self.disabled = options.disablesLinkRelay
        self.now = now
        self.sleep = sleep ?? { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    }

    public func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        check()
    }

    public func applicationDidStart() { schedule(after: 2) }
    public func claudeDidLaunch() { schedule(after: 6) }
    public func multiClaudeDidTerminate() { schedule(after: 2) }
    public func profilesDidChange() { check() }

    private func schedule(after seconds: TimeInterval) {
        guard !exiting, !disabled, !isPaused else { return }
        let id = UUID()
        let sleep = sleep
        scheduled[id] = Task { [weak self] in
            await sleep(seconds)
            guard let self, !Task.isCancelled else { return }
            self.scheduled[id] = nil
            self.check()
        }
    }

    deinit {
        worker?.cancel()
        for task in scheduled.values { task.cancel() }
    }

    public func check() {
        guard !disabled else { return }
        guard !isPaused, enabled else { request(takeover: false); return }
        let hasProfile: Bool
        do {
            hasProfile = try store.load().contains { $0.client == .claude && $0.origin != .system }
            clearNotice(matching: catalogFailure)
            catalogFailure = nil
        } catch {
            let message = error.localizedDescription
            if catalogFailure != message { report(message) }
            catalogFailure = message
            request(takeover: false)
            return
        }
        let multiClaude = system.applications.contains { !$0.isTerminated && $0.bundleIdentifier == "me.somalabs.multiclaude" }
        let handlerID = system.handler?.bundleIdentifier
        request(takeover: !exiting && !disabled && !multiClaude && hasProfile
                && (handlerID == official.bundleIdentifier || handlerID == own.bundleIdentifier))
    }

    private func request(takeover: Bool) {
        guard !disabled else { return }
        guard !takeover || !isPaused else { return }
        wantsTakeover = takeover
        guard worker == nil else { return }
        let current = system.handler?.bundleIdentifier
        guard (takeover && current == official.bundleIdentifier) || (!takeover && current == own.bundleIdentifier) else {
            clearNotice(matching: settingFailure)
            settingFailure = nil
            return
        }
        isSettingHandler = true
        worker = Task { [weak self] in
            guard let self else { return }
            defer { self.worker = nil; self.isSettingHandler = false }
            while true {
                let current = self.system.handler?.bundleIdentifier
                let target: ClientApplication
                if self.wantsTakeover && !self.isPaused && !self.exiting && current == self.official.bundleIdentifier { target = self.own }
                else if !self.wantsTakeover && current == self.own.bundleIdentifier { target = self.official }
                else { return }
                do { try await self.system.setHandler(target) }
                catch {
                    let message = L("无法设置 Claude 登录链接处理程序，请检查系统权限后重试。", "Couldn’t set the handler for Claude sign-in links. Check your system permissions and try again.")
                    if self.settingFailure != message { self.report(message) }
                    self.settingFailure = message
                    return
                }
                self.clearNotice(matching: self.settingFailure)
                self.settingFailure = nil
                // 成功回调却未改变处理程序时停止，避免不断发起设置。
                if self.system.handler?.bundleIdentifier != target.bundleIdentifier { return }
            }
        }
    }

    // 应用在 terminateLater 期间等待此方法，返回后调用 reply(toApplicationShouldTerminate:)。
    public func prepareForTermination() async {
        exiting = true
        for task in scheduled.values { task.cancel() }
        scheduled.removeAll()
        request(takeover: false)
        let deadline = now().addingTimeInterval(3)
        while isSettingHandler && now() < deadline { await sleep(0.05) }
    }

    public func handle(_ url: URL, lastUsed: ProcessIdentity? = nil) async throws {
        guard url.scheme?.lowercased() == "claude" else { return }
        let applications = system.applications.filter { !$0.isTerminated && $0.bundleIdentifier == official.bundleIdentifier }
        if applications.isEmpty {
            do { try await system.open(url, with: official) }
            catch { throw MultiRunError(L("官方 Claude 无法接收登录链接，请打开客户端后重新登录。", "The official Claude app couldn’t receive the sign-in link. Open the client and sign in again.")) }
            return
        }
        guard !isPaused else { throw MultiRunError(L("设置无法读取，登录链接辅助已暂停。请修复设置后重新发起登录。", "Sign-in link handling is paused because settings can’t be read. Fix the settings file and start signing in again.")) }
        func valid(_ identity: ProcessIdentity?) -> ProcessIdentity? {
            guard let identity, identity.startedAt != nil, applications.contains(where: { $0.identity == identity }) else { return nil }
            return identity
        }
        let only = applications.count == 1 ? applications.first?.identity : nil
        if let target = valid(preferredTarget) ?? valid(system.frontmost) ?? valid(lastUsed) ?? valid(only) {
            // 发送前再次核对，不能把凭证发给复用了相同 pid 的新进程。
            guard let current = system.applications.first(where: { $0.identity == target && !$0.isTerminated }),
                  current.bundleIdentifier == official.bundleIdentifier else {
                throw MultiRunError(L("Claude 进程已经改变，请重新发起登录。", "The Claude process has changed. Start signing in again."))
            }
            do { try await system.send(url, to: target) }
            catch { throw MultiRunError(L("无法转交登录链接，请在系统设置的“隐私与安全性 → 自动化”中允许 Multi-run 控制 Claude 后重试。", "Couldn’t pass on the sign-in link. In System Settings → Privacy & Security → Automation, allow Multi-run to control Claude, then try again.")) }
            // 打开链接时系统先激活了本应用，切回要登录的窗口。
            system.activate(target)
        } else { throw MultiRunError(L("无法确定要登录的 Claude 窗口。请先点一下目标窗口，再重新发起登录。", "Can’t tell which Claude window to sign in to. Click that window, then start signing in again.")) }
    }
}

@MainActor
public final class RecordingLinkRelaySystem: LinkRelaySystem {
    public var handler: ClientApplication?
    public var applications: [ApplicationProcess] = []
    public var frontmost: ProcessIdentity?
    private let recorder: SystemCallRecorder
    public init(handler: ClientApplication?, recorder: SystemCallRecorder) { self.handler = handler; self.recorder = recorder }
    public func setHandler(_ application: ClientApplication) async throws {
        recorder.record("link.setHandler", ["claude", application.url.path])
        handler = application
    }
    public func send(_ url: URL, to process: ProcessIdentity) throws {
        recorder.record("link.send", [Log.redact(url), String(process.pid)])
    }
    public func activate(_ process: ProcessIdentity) { recorder.record("link.activate", [String(process.pid)]) }
    public func open(_ url: URL, with application: ClientApplication) async throws {
        recorder.record("link.open", [Log.redact(url), application.url.path])
    }
}
