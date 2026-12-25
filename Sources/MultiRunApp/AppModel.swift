import AppKit
import Combine
import MultiRunCore

enum Page: Hashable {
    case accounts(ClientKind), settings, about
}

enum WindowSheet: Hashable, Identifiable {
    case newProfile(ClientKind), imports, profileSettings(UUID)
    var id: Self { self }
}

@MainActor
final class AppModel: ObservableObject {
    let updater: Updater
    let updates: UpdateServices
    @Published var checkingUpdate = false
    @Published var updateResult: UpdateOutcome?
    var accountOperations = 0, presentingDialogs = 0
    var launchConfirmation: Task<Void, Never>?
    var terminating = false
    // 换语言重开：旧进程退出时不退出分身。
    var reopening = false
    @Published var ready = false
    @Published var panelOpen = false
    var onTerminateForUpdate: (() -> Void)?
    var onQuitApplication: (() -> Bool)?
    lazy var updatePrompt: any UpdatePresenting = makeUpdatePrompt()
    let store: ProfileStore
    let controller: InstanceController
    let relay: LinkRelay?
    let settingsStore: SettingsStore
    let accountLaunchers: AccountLaunchers
    let signIn: SignInAssistant
    var signInNotice: String?
    var launcherNotices: [String] = []
    @Published var copyingProfiles: Set<UUID> = []
    var groups: [ProfileGroup] { controller.groups }
    let loginItem: any LoginItemSystem
    let dialogs: any DialogSystem
    let userActions: any UserActions
    let languagePreferences: any LanguagePreferences
    let reopener: any ApplicationReopening
    // 设置里选的语言，nil 是跟随系统。重新打开后才生效。
    @Published var languageChoice: AppLanguage?
    let icons = AccountIcons()
    var persistentControllerNotices: [String] = []
    var controllerIssues: [String: String] = [:]
    var dismissedIssues: Set<String> = []
    var settingsNotice: String?
    var started = false
    var userOperation = false
    var onClosePanel: (() -> Void)?
    var onShowWindow: (() -> Void)?
    var onNotice: (() -> Void)?
    var visibleWindow: () -> NSWindow? = { nil }
    var windowStatus: () -> (open: Bool, active: Bool) = { (false, false) }
    var activation: Task<Void, Never>?
    // 系统可能拒绝激活，到时限就不再当作正在打开窗口。
    var activationTimeout: Duration = .seconds(5)
    var appliedSettings: AppSettings?
    let locator: ClientLocator
    let openTerminalScript: (URL) -> Bool
    var observations = Set<AnyCancellable>()
    var message: String?
    var controllerNotice: String?
    var relayNotice: String?
    var dismissedNotices: Set<String> = []
    @Published private(set) var notices: [String] = []

    @Published var page = Page.accounts(.claude) {
        didSet { if case .accounts(let client) = page { lastClient = client } }
    }
    private(set) var lastClient = ClientKind.claude
    @Published var sheet: WindowSheet? {
        didSet { if sheet == nil && oldValue != nil { recheckRelaunch() } }
    }
    @Published var sidebarVisible = true
    @Published var candidates: [ImportCandidate] = []
    @Published var importedCandidates: Set<String> = []
    @Published var importError: String?

    convenience init(store: ProfileStore, options: DevelopmentOptions, updates: UpdateServices? = nil) {
        let locator = ClientLocator(options: options, home: store.paths.userHome)
        let controller = InstanceController(store: store, locator: locator)
        let relay: LinkRelay?
        if let official = locator.find(.claude) {
            relay = LinkRelay(store: store, own: ClientApplication(url: ApplicationBundle.url, bundleIdentifier: "dev.multirun.app"),
                              official: official, options: options)
        } else { relay = nil }
        self.init(store: store, controller: controller, relay: relay, locator: locator,
                  accountLaunchers: AccountLaunchers(store: store, locator: locator), options: options, updates: updates,
                  languagePreferences: store.paths.languagePreferences,
                  reopener: SystemApplicationReopener(application: ApplicationBundle.url, environment: options.environment))
    }

    init(store: ProfileStore, controller: InstanceController, relay: LinkRelay?, locator: ClientLocator,
         settingsStore: SettingsStore? = nil, loginItem: (any LoginItemSystem)? = nil,
         userActions: (any UserActions)? = nil, openTerminalScript: ((URL) -> Bool)? = nil,
         accountLaunchers: AccountLaunchers? = nil, signIn: SignInAssistant? = nil, dialogs: (any DialogSystem)? = nil,
         options: DevelopmentOptions? = nil, updates: UpdateServices? = nil, updater: Updater? = nil,
         languagePreferences: (any LanguagePreferences)? = nil, reopener: (any ApplicationReopening)? = nil) {
        self.store = store; self.controller = controller; self.relay = relay; self.locator = locator
        let settingsStore = settingsStore ?? SettingsStore(paths: store.paths)
        self.settingsStore = settingsStore
        controller.automaticActionsEnabled = settingsStore.hasValidSettings
        relay?.isPaused = !settingsStore.hasValidSettings
        let options = options ?? DevelopmentOptions(environment: store.paths.isolatedRoot.map { ["MULTIRUN_HOME": $0.path] } ?? [:])
        let updates = updates ?? UpdateServices(paths: store.paths, options: options)
        self.updates = updates
        self.updater = updater ?? updates.updater(preferences: settingsStore.settings.updatePreferences)
        self.accountLaunchers = accountLaunchers ?? AccountLaunchers(store: store, locator: locator)
        self.signIn = signIn ?? SignInAssistant(controller: controller, store: store, relay: relay)
        let recorder = SystemCallRecorder(file: store.paths.systemCalls)
        self.loginItem = loginItem ?? (store.paths.isIsolated ? RecordingLoginItem(recorder: recorder) : SystemLoginItem())
        self.dialogs = dialogs ?? SystemDialogs()
        let actions = userActions ?? (store.paths.isIsolated ? RecordingUserActions(recorder: recorder) : SystemUserActions())
        self.userActions = actions
        // 不传就只记录：真实的偏好设置和重新打开只由上面的便利构造器给出。
        let preferences = languagePreferences ?? RecordingLanguagePreferences(paths: store.paths)
        self.languagePreferences = preferences
        languageChoice = preferences.choice
        self.reopener = reopener ?? RecordingApplicationReopener(recorder: recorder)
        self.openTerminalScript = openTerminalScript ?? actions.open
        for publisher in [controller.objectWillChange, relay?.objectWillChange].compactMap({ $0 }) {
            publisher.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observations)
        }
        controller.$notice.sink { [weak self] text in
            self?.controllerNotice = text
            self?.updateNotices()
        }.store(in: &observations)
        relay?.$notice.sink { [weak self] text in
            self?.relayNotice = text
            self?.updateNotices()
        }.store(in: &observations)
        controller.$noticeIssues.sink { [weak self] issues in self?.controllerIssues = issues; self?.updateNotices() }.store(in: &observations)
        controller.$persistentNotices.sink { [weak self] texts in
            self?.persistentControllerNotices = texts
            self?.updateNotices()
        }.store(in: &observations)
        settingsStore.$notice.sink { [weak self] text in
            self?.settingsNotice = text
            self?.updateNotices()
        }.store(in: &observations)
        settingsStore.onChange = { [weak self] value in
            self?.objectWillChange.send(); self?.applySettings(value)
        }
        applySettings(settingsStore.settings)
        self.signIn.$notice.sink { [weak self] text in self?.signInNotice = text; self?.updateNotices() }.store(in: &observations)
        self.signIn.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observations)
        controller.onApplicationsChanged = { [weak self] in self?.refreshAccountCaches() }
        controller.onClaudeLaunched = { [weak self] in
            guard let self, self.hasUsableSettings else { return }
            self.relay?.claudeDidLaunch()
        }
        controller.onProfilesChanged = { [weak self] in
            guard let self, self.hasUsableSettings else { return }
            self.relay?.profilesDidChange()
            self.synchronizeLaunchers(userInitiated: false)
        }
        controller.onProfilesRemoved = { [weak self] in self?.synchronizeLaunchers(userInitiated: false) }
        connectServices()
    }

    var hasUsableSettings: Bool { settingsStore.hasValidSettings }
    var settings: AppSettings { appliedSettings ?? settingsStore.settings }
    var loginAtLaunch: Bool { loginItem.isEnabled }
    var profiles: [Profile] { controller.profiles }
    var frontmost: UUID? { controller.frontmostProfileID }
    var runningCount: Int { ClientKind.allCases.reduce(0) { $0 + runningCount($1) } }
    func state(_ profile: Profile) -> InstanceState { controller.state(for: profile) }
    func available(_ client: ClientKind) -> Bool { locator.find(client) != nil }
    func runningCount(_ client: ClientKind) -> Int {
        profiles.filter { $0.client == client }.reduce(0) { $0 + (controller.instances[$1.id]?.count ?? 0) }
    }

    func dismissNotice(_ text: String) {
        if signIn.isActive, signIn.notice == text { signIn.finish() }
        dismissedNotices.insert(text)
        for (id, message) in activeIssues where message == text { dismissedIssues.insert(id) }
        updateNotices()
    }
    var activeIssues: [String: String] {
        var active = controllerIssues
        for id in copyingProfiles {
            if let profile = profiles.first(where: { $0.id == id }) { active["copy-" + id.uuidString] = L("正在复制“\(profile.name)”…", "Duplicating “\(profile.name)”…") }
        }
        return active
    }
    func updateNotices() {
        let conditions = activeIssues
        dismissedIssues.formIntersection(conditions.keys)
        let hidden = Set(conditions.filter { dismissedIssues.contains($0.key) }.map(\.value))
        let active = [controllerNotice, relayNotice, settingsNotice, message, signInNotice].compactMap { $0 } + persistentControllerNotices + launcherNotices + copyingProfiles.compactMap { id in profiles.first(where: { $0.id == id }).map { L("正在复制“\($0.name)”…", "Duplicating “\($0.name)”…") } }
        // 保留源错误才能区分“仍在持续”和“恢复后再次发生”。
        dismissedNotices.formIntersection(active)
        var seen: Set<String> = []
        let visible = active.filter { !dismissedNotices.contains($0) && !hidden.contains($0) && seen.insert($0).inserted }
        if notices != visible { notices = visible }
    }
    func report(_ text: String, userInitiated: Bool = true) {
        message = [controllerNotice, relayNotice].contains(text) ? nil : text
        updateNotices()
        if userInitiated && notices.contains(text) { onNotice?() }
    }
    func beginOperation() {
        message = nil
        updateNotices()
        controller.beginOperation()
        signIn.beginOperation()
    }

    func refreshAccountCaches() {
        locator.refresh()
        do { try accountLaunchers.refreshDockState() } catch { report(error.localizedDescription, userInitiated: false) }
    }
    func refresh() {
        refreshAccountCaches()
        settingsStore.reload()
        try? controller.refresh(); relay?.profilesDidChange()
        updateNotices()
    }
}
