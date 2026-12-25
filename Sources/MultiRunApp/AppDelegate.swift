// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit
import Combine
import MultiRunCore

@MainActor
protocol RunningApplicationsSource: AnyObject {
    var runningApplications: [NSRunningApplication] { get }
    func observeApplications(_ changed: @escaping () -> Void) -> NSKeyValueObservation
}

@MainActor
final class SystemRunningApplications: RunningApplicationsSource {
    private let workspace = NSWorkspace.shared
    var runningApplications: [NSRunningApplication] { workspace.runningApplications }
    func observeApplications(_ changed: @escaping () -> Void) -> NSKeyValueObservation {
        workspace.observe(\.runningApplications, options: [.initial]) { _, _ in changed() }
    }
}

// 应用对主窗口的全部要求。
@MainActor
protocol MainWindow: AnyObject {
    var window: NSWindow { get }
    var isOpen: Bool { get }
    var isOnScreen: Bool { get }
    func show()
    func showBehind()
    func present(_ presentation: NoticePresentation)
    func hide()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store: ProfileStore
    private let options: DevelopmentOptions
    private let managerLock: FileLock
    private var model: AppModel?
    private var panel: PanelController?
    private var window: (any MainWindow)?
    private var menu: MainMenu?
    private var item: NSStatusItem?
    private var observation: AnyCancellable?
    private var runningApplicationsObservation: NSKeyValueObservation?
    private var multiClaudeRunning = false
    private var pendingLinks: [URL] = []
    private var terminating = false
    private let notifications: any ManagerNotificationSystem
    private let applications: any RunningApplicationsSource
    private var stopNotifications: (() -> Void)?
    private let updates: UpdateServices?
    private let startupNotice: String?
    private let launch: LaunchArguments
    var isRestartingForUpdate = false

    init(store: ProfileStore, options: DevelopmentOptions, managerLock: FileLock,
         notifications: (any ManagerNotificationSystem)? = nil, applications: (any RunningApplicationsSource)? = nil,
         launch: LaunchArguments = LaunchArguments(), updates: UpdateServices? = nil, startupNotice: String? = nil) {
        self.store = store; self.options = options; self.managerLock = managerLock
        self.notifications = notifications ?? DistributedManagerNotifications()
        self.applications = applications ?? SystemRunningApplications()
        self.updates = updates
        self.launch = launch; self.startupNotice = startupNotice
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        // 只有一个主窗口，不要系统往"显示"和"窗口"菜单里加标签页项目。
        NSWindow.allowsAutomaticWindowTabbing = false
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleLink(_:reply:)),
                                                    forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    @objc private func handleLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: text), ["claude", "multirun"].contains(url.scheme?.lowercased() ?? "") else { return }
        if let model { model.handle(url) } else { pendingLinks.append(url) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let loginItem = LaunchWindow.isLoginItem(NSAppleEventManager.shared().currentAppleEvent)
        let model = AppModel(store: store, options: options, updates: updates)
        self.model = model
        let panel = PanelController(model: model)
        self.panel = panel
        let window = WindowController(model: model, remembersFrame: !store.paths.isIsolated)
        self.window = window
        let menu = MainMenu(model: model)
        menu.install(in: NSApp)
        self.menu = menu
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            button.target = self; button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        }
        observation = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.refreshIcon() }
        }
        model.onClosePanel = { [weak panel] in panel?.close() }
        connect(model, window: window) { NSApp.isActive }
        stopNotifications = notifications.observeRequests(root: store.paths.support) { [weak model] request in
            guard let model else { return ManagerControlReply(request: request, error: L("Multi-run 正在退出，请稍后重试。", "Multi-run is quitting. Try again in a moment.")) }
            return await model.handleControl(request)
        }
        runningApplicationsObservation = Self.observeMultiClaude(in: applications) { [weak self] running in self?.multiClaudeChanged(isRunning: running) }
        model.onQuitApplication = { [weak self] in
            NSApp.terminate(nil)
            return self?.terminating == true
        }
        model.onTerminateForUpdate = { [weak self, weak model] in
            guard let self, let model else { return }
            model.requestUpdateTermination { [weak self] in
                guard let self else { return false }
                self.isRestartingForUpdate = true
                let accepted = model.onQuitApplication?() ?? false
                if !accepted { self.isRestartingForUpdate = false }
                return accepted
            }
        }
        if let startupNotice { model.report(startupNotice, userInitiated: false) }
        let initial = LaunchWindow.initial(arguments: launch, quiet: options.quiet, loginItem: loginItem, openedByLink: !pendingLinks.isEmpty)
        Task { self.startModel(showing: initial) }
        refreshIcon()
        for url in pendingLinks { model.handle(url) }
        pendingLinks.removeAll()
    }
    func connect(_ model: AppModel, window: any MainWindow, isActive: @escaping () -> Bool) {
        self.model = model
        self.window = window
        model.onShowWindow = { [weak self] in
            guard self?.terminating == false else { return }
            self?.window?.show()
        }
        // 提示常在账号操作中途发出，打开窗口会刷新状态，等这次调用返回再做。
        model.onNotice = { [weak self, weak model] in
            Task { @MainActor in
                guard let self, !self.terminating, let window = self.window, let model else { return }
                window.present(NoticePresentation.required(panelOpen: model.panelOpen, windowOnScreen: window.isOnScreen, appActive: isActive()))
            }
        }
        // 在后台的窗口上点右键不会激活应用，所以看它在不在屏幕上，不看是不是主窗口。
        model.visibleWindow = { [weak window] in window?.isOnScreen == true ? window?.window : nil }
        model.windowStatus = { [weak window] in (window?.isOpen ?? false, isActive()) }
    }
    func startModel(showing initial: LaunchWindow) {
        if launch.languageRestart { model?.page = .settings }
        model?.start(isRestart: launch.updateRestart || launch.languageRestart)
        showInitialWindow(initial)
    }
    func showInitialWindow(_ initial: LaunchWindow) {
        switch initial {
        case .front: model?.showWindow()
        case .behind: window?.showBehind()
        case .hidden: break
        }
    }
    static func observeMultiClaude(in source: any RunningApplicationsSource, onChange: @escaping (Bool) -> Void) -> NSKeyValueObservation {
        source.observeApplications { [weak source] in
            Task { @MainActor in
                guard let source else { return }
                let running = source.runningApplications.contains { !$0.isTerminated && $0.bundleIdentifier == "me.somalabs.multiclaude" }
                onChange(running)
            }
        }
    }
    @objc private func clicked() {
        guard let button = item?.button else { return }
        panel?.toggle(below: button)
    }
    private func multiClaudeChanged(isRunning: Bool) {
        guard !terminating else { return }
        let action = LinkRelay.multiClaudeAction(wasRunning: multiClaudeRunning, isRunning: isRunning)
        multiClaudeRunning = isRunning
        switch action {
        case .none: break
        case .check: model?.relay?.check()
        case .terminated: model?.relay?.multiClaudeDidTerminate()
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model?.showWindow()
        return false
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        model?.activationEnded()
    }
    func applicationDidResignActive(_ notification: Notification) {
        model?.recheckRelaunch()
    }
    private func refreshIcon() {
        guard let model, let button = item?.button else { return }
        let front = model.profiles.first { $0.id == model.frontmost }
        let display = MenuBarIcon.display(settings: model.settings, frontmost: front, running: model.runningCount)
        button.image = MenuBarIcon.image(tint: display.iconColor.map { ProfileIcon.colors[$0] })
        button.attributedTitle = NSAttributedString(string: display.text, attributes: [
            .foregroundColor: display.color.map { ProfileIcon.colors[$0] } ?? .labelColor,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        ])
        button.setAccessibilityLabel("Multi-run" + display.text)
        button.toolTip = "Multi-run"
    }
    // 退出时界面立即收起，清理在后面慢慢做。
    func dismissInterface() {
        terminating = true
        model?.beginTermination()
        runningApplicationsObservation?.invalidate()
        runningApplicationsObservation = nil
        panel?.close()
        window?.hide()
        stopNotifications?(); stopNotifications = nil
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        dismissInterface()
        Task { @MainActor in
            await model?.prepareForTermination(isUpdateRestart: isRestartingForUpdate)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        runningApplicationsObservation?.invalidate()
    }
}
