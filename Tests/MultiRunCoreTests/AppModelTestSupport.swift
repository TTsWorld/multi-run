import XCTest
@testable import MultiRunCore
@testable import MultiRunApp

let accountsVariables = TerminalSession.accountVariables

@MainActor
func waitForAccountOperations(_ model: AppModel) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while model.accountOperations > 0, ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
    XCTAssertEqual(model.accountOperations, 0)
}

final class IntegrationOpenFiles: OpenFilesInspecting {
    private let lock = NSLock()
    private var currentUsers: [OpenFileProcess] = []
    private var inspected: [URL] = []
    var users: [OpenFileProcess] {
        get { lock.lock(); defer { lock.unlock() }; return currentUsers }
        set { lock.lock(); defer { lock.unlock() }; currentUsers = newValue }
    }
    var reads: [URL] { lock.lock(); defer { lock.unlock() }; return inspected }
    func processes(using directory: URL) throws -> [OpenFileProcess] {
        lock.lock(); defer { lock.unlock() }; inspected.append(directory); return currentUsers
    }
}

@MainActor
final class AppModelFixture {
    let files: Fixture
    let store: ProfileStore
    let locator: ClientLocator
    let workspace = FakeWorkspace()
    let clock = TestClock()
    let openFiles = IntegrationOpenFiles()
    let accounts: AccountOperations
    let controller: InstanceController
    let launchers: AccountLaunchers
    let dockSystem: RecordingDockSystem
    let model: AppModel

    init(tree: CloneTree = CloneTree(), sessions: ClaudeCodeSessions? = nil) throws {
        files = try Fixture(); store = files.store
        let claude = try files.app("Claude", bundle: "test.claude"), codex = try files.app("Codex", bundle: "test.codex")
        locator = ClientLocator(options: DevelopmentOptions(environment: ["MULTIRUN_HOME": files.root.path, "MULTIRUN_CLAUDE_APP": claude.path, "MULTIRUN_CODEX_APP": codex.path]),
                                home: files.paths.userHome, applications: files.root, registered: { _ in nil })
        accounts = AccountOperations(store: store, openFiles: openFiles, tree: tree)
        let actions = RuntimeActions(), workspace = self.workspace, clock = self.clock
        workspace.recorder = SystemCallRecorder(file: files.paths.systemCalls)
        controller = InstanceController(store: store, runtimes: actions.store(root: files.paths.runtimes), locator: locator, accounts: accounts,
                                        claudeCodeSessions: sessions ?? ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }), workspace: workspace,
                                        readArguments: { workspace.arguments[$0] }, now: { clock.value }, pause: { await clock.pause() })
        let recorder = SystemCallRecorder(file: files.paths.systemCalls)
        dockSystem = RecordingDockSystem(recorder: recorder)
        let dock = DockTiles(ownedApplications: [], system: dockSystem, schedule: { _, _ in })
        let generated = LauncherStore(root: files.paths.launchers, system: RecordingLauncherSystem(recorder: recorder))
        launchers = AccountLaunchers(store: store, locator: locator, launchers: generated, dock: dock, makeIcon: { _, _ in Data("合成图标".utf8) })
        model = AppModel(store: store, controller: controller, relay: nil, locator: locator, accountLaunchers: launchers, dialogs: RecordingDialogs(recorder: recorder))
        model.updatePrompt = RecordingUpdatePresentation(recorder: recorder)
        model.refresh()
    }
    func profile(_ client: ClientKind = .claude, _ name: String = "工作") throws -> Profile {
        let p = try store.create(client: client, name: name); model.refresh(); return p
    }
    func running(_ profile: Profile, pid: pid_t = 1201) -> ApplicationProcess {
        let app = locator.find(profile.client)!
        return workspace.add(pid: pid, app: app.url,
                             args: ["fake"] + (store.directories(for: profile).data.map { ["--user-data-dir=" + $0.path] } ?? []), bundle: app.bundleIdentifier)
    }
    func drain() async { for _ in 0..<100 { await Task.yield() } }
}

@MainActor
func lifecycleModel(_ f: ControllerFixture, relay: LinkRelay? = nil) -> AppModel {
    AppModel(store: f.files.store, controller: f.controller, relay: relay,
             locator: ClientLocator(options: DevelopmentOptions(environment: ["MULTIRUN_CLAUDE_APP": f.official.path]),
                                    home: f.files.root, applications: f.files.root, registered: { _ in nil }))
}

// 和在分身设置里改完点"保存"一样。
extension AppModel {
    @discardableResult
    func edit(_ profile: Profile, _ change: (inout ProfileSettingsForm) -> Void) -> SettingsOutcome {
        var form = settingsForm(for: profile)
        change(&form)
        return saveSettings(form)
    }
    @discardableResult
    func rename(_ profile: Profile, to name: String) -> Bool { edit(profile) { $0.values.name = name } == .saved }
    func toggleDock(_ profile: Profile) { edit(profile) { $0.values.docked.toggle() } }
}
