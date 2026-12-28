import AppKit
import Combine
import Carbon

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

private enum LinkDeliveryError: LocalizedError {
    case processChanged, permissionDenied

    var errorDescription: String? {
        switch self {
        case .processChanged:
            return L("Claude 进程已改变，请重新发起登录。", "The Claude process has changed. Start signing in again.")
        case .permissionDenied:
            return L("无法把登录链接交给这个窗口，请在系统设置 → 隐私与安全性 → 自动化中允许 Multi-run 控制 Claude，然后重新登录。",
                     "Couldn’t pass the sign-in link to that window. In System Settings → Privacy & Security → Automation, allow Multi-run to control Claude, then sign in again.")
        }
    }
}

@MainActor
public final class SystemLinkRelaySystem: LinkRelaySystem {
    private let bundleIdentifier: String
    private let identify: (pid_t) -> ProcessIdentity?
    private let permission: (ProcessIdentity, Bool) -> OSStatus
    private let deliver: (URL, ProcessIdentity, NSAppleEventDescriptor.SendOptions) throws -> Void

    public convenience init(claudeBundleIdentifier: String = ClientSpec(.claude).bundleIdentifier) {
        self.init(claudeBundleIdentifier: claudeBundleIdentifier, identify: ProcessInspector.identity,
                  permission: { process, ask in
            let target = NSAppleEventDescriptor(processIdentifier: process.pid)
            return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kInternetEventClass), AEEventID(kAEGetURL), ask)
        }, deliver: { url, process, options in
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                              targetDescriptor: NSAppleEventDescriptor(processIdentifier: process.pid),
                                              returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(NSAppleEventDescriptor(string: url.absoluteString), forKeyword: AEKeyword(keyDirectObject))
            _ = try event.sendEvent(options: options, timeout: 5)
        })
    }

    init(claudeBundleIdentifier: String = ClientSpec(.claude).bundleIdentifier, identify: @escaping (pid_t) -> ProcessIdentity?,
         permission: @escaping (ProcessIdentity, Bool) -> OSStatus, deliver: @escaping (URL, ProcessIdentity, NSAppleEventDescriptor.SendOptions) throws -> Void) {
        bundleIdentifier = claudeBundleIdentifier
        self.identify = identify; self.permission = permission; self.deliver = deliver
    }

    public var handler: ClientApplication? {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://")!),
              let id = ClientLocator.info(url)?["CFBundleIdentifier"] as? String else { return nil }
        return ClientApplication(url: url, bundleIdentifier: id)
    }
    public var applications: [ApplicationProcess] {
        SystemInstanceWorkspace().applications.filter { $0.bundleIdentifier == bundleIdentifier }
    }
    public var frontmost: ProcessIdentity? { SystemInstanceWorkspace().frontmost }
    public func activate(_ process: ProcessIdentity) { SystemInstanceWorkspace().activate(process) }
    public func setHandler(_ application: ClientApplication) async throws {
        try await NSWorkspace.shared.setDefaultApplication(at: application.url, toOpenURLsWithScheme: "claude")
    }
    public func send(_ url: URL, to process: ProcessIdentity) async throws {
        func verify() throws {
            guard process.startedAt != nil, identify(process.pid) == process else {
                throw LinkDeliveryError.processChanged
            }
        }
        try verify()
        let permission = self.permission
        var status = await Task.detached { permission(process, false) }.value
        try Task.checkCancellation()
        try verify()
        if status == errAEEventWouldRequireUserConsent {
            status = await Task.detached { permission(process, true) }.value
            try Task.checkCancellation()
            try verify()
        }
        guard status == noErr else { throw LinkDeliveryError.permissionDenied }
        do { try deliver(url, process, .noReply) }
        catch { throw LinkDeliveryError.permissionDenied }
    }
    public func open(_ url: URL, with application: ClientApplication) async throws {
        do { _ = try await NSWorkspace.shared.open([url], withApplicationAt: application.url, configuration: NSWorkspace.OpenConfiguration()) }
        catch {
            throw MultiRunError(L("官方 Claude 无法接收登录链接，请打开客户端后重新登录。", "The official Claude app couldn’t receive the sign-in link. Open the client and sign in again."))
        }
    }
}

@MainActor
public final class LinkRelay: ObservableObject {
    public var isPaused: Bool = false {
        didSet { if oldValue != isPaused { check() } }
    }
    @Published public private(set) var isSettingHandler: Bool = false
    @Published public private(set) var notice: String?

    private let store: ProfileStore
    private let own: ClientApplication
    private let official: ClientApplication
    private let system: any LinkRelaySystem
    private let options: DevelopmentOptions
    private let now: () -> Date
    private let sleep: (TimeInterval) async -> Void
    private var enabled = true
    private var terminating = false
    private var startupCheck: Task<Void, Never>?
    private var launchCheck: Task<Void, Never>?
    private var changedWhileSetting = false
    private var catalogIssue: String?
    private var settingIssue: String?

    public init(store: ProfileStore, own: ClientApplication, official: ClientApplication,
                system: (any LinkRelaySystem)? = nil, options: DevelopmentOptions = DevelopmentOptions(),
                now: @escaping () -> Date = Date.init, sleep: ((TimeInterval) async -> Void)? = nil) {
        self.store = store; self.own = own; self.official = official; self.options = options
        self.now = now
        self.sleep = sleep ?? { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        if let system { self.system = system }
        else if options.isIsolated || store.paths.isIsolated {
            self.system = RecordingLinkRelaySystem(handler: official, recorder: SystemCallRecorder(file: store.paths.systemCalls))
        } else { self.system = SystemLinkRelaySystem(claudeBundleIdentifier: official.bundleIdentifier) }
    }

    deinit { startupCheck?.cancel(); launchCheck?.cancel() }

    public func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        check()
    }
    public func applicationDidStart() {
        startupCheck?.cancel()
        startupCheck = delayedCheck(after: 2)
    }
    public func claudeDidLaunch() {
        launchCheck?.cancel()
        launchCheck = delayedCheck(after: 6)
    }
    public func profilesDidChange() { check() }

    private func delayedCheck(after seconds: TimeInterval) -> Task<Void, Never>? {
        guard !terminating, !options.disablesLinkRelay else { return nil }
        let sleep = self.sleep
        return Task { [weak self] in
            await sleep(seconds)
            guard !Task.isCancelled else { return }
            self?.check()
        }
    }

    private func publishIssue() {
        let issue = catalogIssue ?? settingIssue
        if notice != issue { notice = issue }
    }

    private func eligibleForRelay() -> Bool {
        var eligible = false
        if enabled && !isPaused && !terminating {
            do {
                eligible = try store.load().contains { $0.client == .claude && $0.origin != .system }
                catalogIssue = nil
            } catch { catalogIssue = error.localizedDescription }
        } else { catalogIssue = nil }
        publishIssue()
        return eligible
    }

    private func desiredHandler() -> ClientApplication? {
        let eligible = eligibleForRelay()
        let current = system.handler
        if eligible, isHandler(current, application: official) { return own }
        if !eligible, isHandler(current, application: own) { return official }
        return nil
    }

    // 只比 bundle id：分身的 App 副本和官方的相同，启动时会把自己登记成处理程序。
    private func isHandler(_ handler: ClientApplication?, application: ClientApplication) -> Bool {
        handler?.bundleIdentifier == application.bundleIdentifier
    }

    public func check() {
        guard !options.disablesLinkRelay else { return }
        if isSettingHandler {
            _ = eligibleForRelay()
            changedWhileSetting = true
            return
        }
        guard desiredHandler() != nil else {
            settingIssue = nil
            publishIssue()
            return
        }
        isSettingHandler = true
        let system = self.system
        Task { [weak self] in
            var attempted: ClientApplication?
            while let target = self?.nextHandler(after: attempted) {
                let failed: Bool
                do { try await system.setHandler(target); failed = false }
                catch { failed = true }
                self?.settingIssue = failed
                    ? L("无法设置 Claude 登录链接处理程序，请检查系统权限后重试。", "Couldn’t set the handler for Claude sign-in links. Check your system permissions and try again.")
                    : nil
                self?.publishIssue()
                attempted = target
            }
            self?.isSettingHandler = false
        }
    }

    private func nextHandler(after attempted: ClientApplication?) -> ClientApplication? {
        // 系统没有改变处理程序时，不反复尝试同一请求。
        guard attempted == nil || changedWhileSetting else { return nil }
        changedWhileSetting = false
        let next = desiredHandler()
        if next == nil {
            settingIssue = nil
            publishIssue()
        }
        return next == attempted ? nil : next
    }

    public func prepareForTermination() async {
        terminating = true
        startupCheck?.cancel(); launchCheck?.cancel()
        check()
        let deadline = now().addingTimeInterval(3)
        while isSettingHandler && !Task.isCancelled && now() < deadline { await sleep(0.05) }
    }

    private var claudeProcesses: [ApplicationProcess] {
        system.applications.filter { !$0.isTerminated && $0.bundleIdentifier == official.bundleIdentifier }
    }
    public func handle(_ url: URL, lastUsed: ProcessIdentity? = nil) async throws {
        guard url.scheme?.lowercased() == "claude" else { return }
        let processes = claudeProcesses
        if processes.isEmpty {
            do { try await system.open(url, with: official) }
            catch { throw MultiRunError(L("官方 Claude 无法接收登录链接，请打开客户端后重新登录。", "The official Claude app couldn’t receive the sign-in link. Open the client and sign in again.")) }
            return
        }
        guard !isPaused else {
            throw MultiRunError(L("设置无法读取，登录链接辅助已暂停。请修复设置后重新发起登录。", "Sign-in link handling is paused because settings can’t be read. Fix the settings file and start signing in again."))
        }
        let identities = processes.map(\.identity)
        let candidates = [system.frontmost, lastUsed, identities.count == 1 ? identities.first : nil].compactMap { $0 }
        guard let target = candidates.first(where: { $0.startedAt != nil && identities.contains($0) }) else {
            throw MultiRunError(L("无法确定要登录的 Claude 窗口。请先点一下目标窗口，再重新发起登录。", "Can’t tell which Claude window to sign in to. Click that window, then start signing in again."))
        }
        guard claudeProcesses.contains(where: { $0.identity == target }) else {
            throw MultiRunError(L("Claude 进程已经改变，请重新发起登录。", "The Claude process has changed. Start signing in again."))
        }
        do { try await system.send(url, to: target) }
        catch let error as LinkDeliveryError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch {
            throw MultiRunError(L("无法转交登录链接，请在系统设置的“隐私与安全性 → 自动化”中允许 Multi-run 控制 Claude 后重试。",
                                  "Couldn’t pass on the sign-in link. In System Settings → Privacy & Security → Automation, allow Multi-run to control Claude, then try again."))
        }
        system.activate(target)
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
