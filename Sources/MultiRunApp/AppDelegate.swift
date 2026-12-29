import AppKit
import Combine
import MultiRunCore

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
    private let notifications: any ManagerNotificationSystem
    private let launch: LaunchArguments
    private let updates: UpdateServices?
    private let startupNotice: String?
    private var model: AppModel?
    private var mainWindow: (any MainWindow)?
    private var panel: PanelController?
    private var mainMenu: MainMenu?
    private var statusItem: NSStatusItem?
    private var statusDisplay: MenuBarIcon.Display?
    private var observation: AnyCancellable?
    private var stopRequests: (() -> Void)?
    private var pendingLinks: [URL] = []
    private var loginLaunch = false
    private enum Lifecycle { case waiting, running, quitting }
    private var lifecycle = Lifecycle.waiting
    private var quitting: Bool { lifecycle == .quitting }
    private var isActive: () -> Bool = { false }
    var isRestartingForUpdate: Bool = false

    init(store: ProfileStore, options: DevelopmentOptions, managerLock: FileLock,
         notifications: (any ManagerNotificationSystem)? = nil,
         launch: LaunchArguments = LaunchArguments(), updates: UpdateServices? = nil, startupNotice: String? = nil) {
        self.store = store
        self.options = options
        self.managerLock = managerLock
        self.notifications = notifications ?? DistributedManagerNotifications()
        self.launch = launch
        self.updates = updates
        self.startupNotice = startupNotice
    }

    deinit { stopRequests?() }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        let events = NSAppleEventManager.shared()
        loginLaunch = LaunchWindow.isLoginItem(events.currentAppleEvent)
        events.setEventHandler(self, andSelector: #selector(receiveLink(_:reply:)),
                               forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func receiveLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard !quitting, let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "claude" || scheme == "multirun" else { return }
        if lifecycle == .running { model?.handle(url) }
        else { pendingLinks.append(url) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        loginLaunch = loginLaunch || LaunchWindow.isLoginItem(NSAppleEventManager.shared().currentAppleEvent)
        let model = AppModel(store: store, options: options, updates: updates)
        let window = WindowController(model: model, remembersFrame: !store.paths.isIsolated)
        panel = PanelController(model: model)
        connect(model, window: window, isActive: { NSApp.isActive })
        let menu = MainMenu(model: model)
        menu.install(in: NSApp)
        mainMenu = menu
        installStatusItem()
        let initial = LaunchWindow.initial(arguments: launch, quiet: options.quiet, loginItem: loginLaunch, openedByLink: !pendingLinks.isEmpty)
        startModel(showing: initial)
        #if MULTIRUN_PROBE
        if let root = store.paths.isolatedRoot, let panel, let statusItem,
           FileManager.default.fileExists(atPath: root.appendingPathComponent("probe").path) {
            Probe(folder: root, model: model, window: window, panel: panel, item: statusItem).start()
        }
        #endif
    }

    func connect(_ model: AppModel, window: any MainWindow, isActive: @escaping () -> Bool) {
        self.model = model
        self.mainWindow = window
        self.isActive = isActive
        model.onShowWindow = { [weak self] in
            guard let self, !self.quitting, self.model?.terminating != true else { return }
            self.mainWindow?.show()
        }
        model.onClosePanel = { [weak self] in self?.closePanel() }
        model.visibleWindow = { [weak self] in
            guard let window = self?.mainWindow, window.isOnScreen else { return nil }
            return window.window
        }
        model.windowStatus = { [weak self] in (self?.mainWindow?.isOpen ?? false, self?.isActive() ?? false) }
        model.onNotice = { [weak self] in
            Task { @MainActor [weak self] in self?.presentNotice() }
        }
        model.onQuitApplication = { [weak self] in self?.requestQuit() ?? false }
        model.onTerminateForUpdate = { [weak self, weak model] in
            model?.requestUpdateTermination { [weak self] in self?.requestQuit(forUpdate: true) ?? false }
        }
        stopRequests?()
        stopRequests = notifications.observeRequests(root: store.paths.support) { [weak self] request in
            guard let self, let model = self.model, !self.quitting, !model.terminating else {
                return ManagerControlReply(request: request, error: L("MultiRun 正在退出，请稍后重试。", "MultiRun is quitting. Try again in a moment."))
            }
            return await model.handleControl(request)
        }
    }

    private func presentNotice() {
        guard let model, !quitting, !model.terminating, let window = mainWindow else { return }
        window.present(NoticePresentation.required(panelOpen: model.panelOpen, windowOnScreen: window.isOnScreen, appActive: isActive()))
    }

    func startModel(showing initial: LaunchWindow) {
        guard let model, !quitting, !model.terminating else { return }
        if launch.languageRestart { model.page = .settings }
        showInitialWindow(initial)
        model.start(isRestart: launch.updateRestart || launch.languageRestart)
        if let startupNotice { model.report(startupNotice, userInitiated: false) }
        while !pendingLinks.isEmpty && !quitting { model.handle(pendingLinks.removeFirst()) }
        guard !quitting else { return }
        lifecycle = .running
        updateStatusItem()
    }

    func showInitialWindow(_ initial: LaunchWindow) {
        guard !quitting, model?.terminating != true else { return }
        switch initial {
        case .hidden: break
        case .front: model?.showWindow()
        case .behind: mainWindow?.showBehind()
        }
    }

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.toolTip = "MultiRun"
        }
        observation = model?.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatusItem() }
        }
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button, let model else { return }
        let profile = model.profiles.first { $0.id == model.frontmost }
        let display = MenuBarIcon.display(settings: model.settings, frontmost: profile, running: model.runningCount)
        guard display != statusDisplay else { return }
        statusDisplay = display
        func color(_ index: Int?) -> NSColor? {
            guard let index, ProfileIcon.colors.indices.contains(index) else { return nil }
            return ProfileIcon.colors[index]
        }
        button.image = MenuBarIcon.image(tint: color(display.iconColor))
        button.attributedTitle = NSAttributedString(string: display.text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: color(display.color) ?? NSColor.labelColor
        ])
        let label = "MultiRun" + display.text
        button.setAccessibilityLabel(label)
        button.cell?.setAccessibilityLabel(label)
    }

    @objc private func togglePanel(_ button: NSStatusBarButton) {
        guard !quitting, model?.terminating != true else { return }
        panel?.toggle(below: button)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !quitting, model?.terminating != true { model?.showWindow() }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) { model?.activationEnded() }
    func applicationDidResignActive(_ notification: Notification) { model?.recheckRelaunch() }

    private func closePanel() {
        if let panel { panel.close() }
        else if model?.panelOpen == true { model?.setPanelOpen(false) }
    }

    func dismissInterface() {
        closePanel()
        mainWindow?.hide()
    }

    private func requestQuit(forUpdate: Bool = false) -> Bool {
        guard !quitting else { return true }
        isRestartingForUpdate = forUpdate
        NSApp.terminate(nil)
        if !quitting { isRestartingForUpdate = false }
        return quitting
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        lifecycle = .quitting
        pendingLinks.removeAll()
        model?.beginTermination()
        dismissInterface()
        stopRequests?(); stopRequests = nil
        guard let model else { return .terminateNow }
        Task {
            await model.prepareForTermination(isUpdateRestart: isRestartingForUpdate)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopRequests?(); stopRequests = nil
        NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }
}
