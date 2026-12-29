import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class FakeWorkspace: InstanceWorkspace {
    var recorder: SystemCallRecorder?
    var processList: [ApplicationProcess] = []
    var applications: [ApplicationProcess] {
        get { onReadApplications?(); return processList }
        set { processList = newValue }
    }
    var frontmost: ProcessIdentity?
    var arguments: [pid_t: [String]] = [:]
    var launches = 0
    var launchStartedAt: Date?
    var visibleWindowPIDs: Set<pid_t>?
    var activations: [ProcessIdentity] = []
    var terminations: [ProcessIdentity] = []
    var failLaunch = false
    var instantExit = false
    var omitArguments = false
    var removeOnTerminate = false
    var terminateAccepted = true
    var returned: ApplicationProcess?
    var gate: CheckedContinuation<Void, Never>?
    var delayLaunch = false
    var onReadApplications: (() -> Void)?
    var onChange: ((InstanceWorkspaceChange) -> Void)?
    func observeChanges(_ changed: @escaping (InstanceWorkspaceChange) -> Void) -> () -> Void {
        onChange = changed
        return { [weak self] in self?.onChange = nil }
    }
    func notifyChange(_ change: InstanceWorkspaceChange = .other) {
        recorder?.record("workspace.changed")
        onChange?(change)
    }
    func notifyTermination(_ process: ApplicationProcess) {
        processList.removeAll { $0.identity == process.identity }
        hiddenProcesses.removeAll { $0.identity == process.identity }
        arguments[process.identity.pid] = nil
        notifyChange(.terminated(ApplicationProcess(pid: process.identity.pid, startedAt: nil,
                                                    bundleIdentifier: process.bundleIdentifier, bundleURL: process.bundleURL,
                                                    isTerminated: true)))
    }
    var hideLaunchedProcess = false
    var hiddenProcesses: [ApplicationProcess] = []
    func isAlive(_ identity: ProcessIdentity) -> Bool {
        (processList + hiddenProcesses).contains { !$0.isTerminated && $0.identity == identity }
    }
    func hasVisibleWindow(pid: pid_t) -> Bool { visibleWindowPIDs?.contains(pid) ?? true }

    func launch(_ plan: LaunchPlan) async throws -> ApplicationProcess {
        recorder?.record("workspace.launch", [plan.applicationURL.path] + plan.arguments)
        launches += 1
        let shouldFail = failLaunch
        if delayLaunch { await withCheckedContinuation { gate = $0 } }
        if shouldFail { throw MultiRunError("模拟启动失败") }
        if let returned { return returned }
        let process = ApplicationProcess(pid: pid_t(100 + launches), startedAt: launchStartedAt ?? Date(timeIntervalSince1970: Double(launches)),
                                         bundleIdentifier: ClientLocator.info(plan.applicationURL)?["CFBundleIdentifier"] as? String ?? "test.claude", bundleURL: plan.applicationURL, isTerminated: instantExit)
        if !instantExit {
            if hideLaunchedProcess { hiddenProcesses.append(process) }
            else { processList.append(process) }
        }
        if !omitArguments { arguments[process.identity.pid] = ["fake"] + plan.arguments }
        return process
    }
    func activate(_ process: ProcessIdentity) { recorder?.record("workspace.activate", [String(process.pid)]); activations.append(process) }
    func terminate(_ process: ProcessIdentity) -> Bool {
        recorder?.record("workspace.terminate", [String(process.pid)])
        terminations.append(process)
        if removeOnTerminate && terminateAccepted { processList.removeAll { $0.identity == process } }
        return terminateAccepted
    }
    func add(pid: pid_t, started: TimeInterval = 10, app: URL?, args: [String]?, bundle: String = "test.claude") -> ApplicationProcess {
        let process = ApplicationProcess(pid: pid, startedAt: Date(timeIntervalSince1970: started), bundleIdentifier: bundle, bundleURL: app)
        processList.append(process)
        arguments[pid] = args
        return process
    }
}

@MainActor
final class TestClock {
    var value = Date(timeIntervalSince1970: 100)
    var step: TimeInterval = 0.1
    func pause() async { value.addTimeInterval(step); await Task.yield() }
}

@MainActor
final class ControllerFixture {
    let files: Fixture
    let profile: Profile
    let official: URL
    let workspace = FakeWorkspace()
    let clock = TestClock()
    let actions = RuntimeActions()
    let controller: InstanceController

    init(client: ClientKind = .claude, bothClients: Bool = false) throws {
        files = try Fixture()
        workspace.recorder = SystemCallRecorder(file: files.paths.systemCalls)
        let store = files.store
        profile = try store.create(client: client, name: "工作")
        official = try files.app(bundle: "test.\(client.rawValue)")
        var environment = ["MULTIRUN_\(client.rawValue.uppercased())_APP": official.path]
        if bothClients {
            let other: ClientKind = client == .claude ? .codex : .claude
            let otherApp = try files.app("Other", bundle: "test.\(other.rawValue)")
            environment["MULTIRUN_\(other.rawValue.uppercased())_APP"] = otherApp.path
        }
        let locator = ClientLocator(options: DevelopmentOptions(environment: environment),
                                    home: files.root, applications: files.root, registered: { _ in nil })
        let workspace = self.workspace, clock = self.clock
        controller = InstanceController(store: store, runtimes: actions.store(root: files.paths.runtimes), locator: locator,
                                        accounts: AccountOperations(store: store, openFiles: AccountsNoOpenFiles()),
                                        claudeCodeSessions: ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }),
                                        workspace: workspace, readArguments: { workspace.arguments[$0] }, now: { clock.value }, pause: { await clock.pause() })
    }
    var copyURL: URL { files.paths.runtimes.appendingPathComponent("\(profile.id.uuidString)/\(ClientSpec(profile.client).title) 工作.app") }
    var bundleID: String { "test.\(profile.client.rawValue)" }
    func bare(pid: pid_t = 50, args: [String]? = ["fake"]) -> ApplicationProcess {
        workspace.add(pid: pid, app: copyURL, args: args, bundle: bundleID)
    }
    func drain() async {
        for _ in 0..<150 { await Task.yield() }
    }
}

@MainActor
final class InstanceControllerTests: XCTestCase {
    func testShortLivedBareCopyTerminationReopensProfile() async throws {
        for client in ClientKind.allCases {
            let f = try ControllerFixture(client: client)
            try await f.controller.quit(f.profile)
            f.controller.startMonitoring()
            defer { f.controller.stopMonitoring() }
            let defaultProcess = f.workspace.add(pid: 70, app: f.official, args: ["fake"], bundle: f.bundleID)
            f.workspace.notifyChange()
            let bare = f.workspace.add(pid: 801, started: 100, app: f.copyURL, args: ["fake"], bundle: f.bundleID)
            f.workspace.notifyTermination(bare)
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1, client.rawValue)
            XCTAssertTrue(f.workspace.terminations.isEmpty)
            XCTAssertEqual(f.controller.instances[Profile.system(client).id]?.first?.identity, defaultProcess.identity)
            XCTAssertEqual(f.controller.state(for: f.profile), .running)
        }
    }

    func testBareCopyExitingDuringWaitReopensOnlyOnce() async throws {
        for client in ClientKind.allCases {
            for notify in [false, true] {
                let f = try ControllerFixture(client: client)
                f.clock.step = 0
                let bare = f.workspace.add(pid: 801, started: 100, app: f.copyURL, args: ["fake"], bundle: f.bundleID)
                f.controller.startMonitoring()
                defer { f.controller.stopMonitoring() }
                await f.drain()
                XCTAssertEqual(f.workspace.launches, 0)
                if notify { f.workspace.notifyTermination(bare) }
                else { f.workspace.applications.removeAll() }
                f.clock.value = Date(timeIntervalSince1970: 104)
                await f.drain()
                XCTAssertEqual(f.workspace.launches, 1, client.rawValue)
                XCTAssertTrue(f.workspace.terminations.isEmpty)
                f.workspace.notifyTermination(bare)
                await f.drain()
                XCTAssertEqual(f.workspace.launches, 1)
            }
        }
    }

    func testKnownCopyTerminationDoesNotReopenProfile() async throws {
        for client in ClientKind.allCases {
            for reason in ["normal", "quit", "crash"] {
                let f = try ControllerFixture(client: client)
                f.controller.startMonitoring()
                defer { f.controller.stopMonitoring() }
                let process: ApplicationProcess
                if reason == "quit" {
                    _ = try await f.controller.open(f.profile)
                    process = try XCTUnwrap(f.controller.instances[f.profile.id]?.first)
                    f.workspace.removeOnTerminate = true
                    try await f.controller.quit(f.profile)
                    XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
                } else {
                    process = f.bare(args: ["fake", "--user-data-dir=" + f.files.store.directories(for: f.profile).data!.path])
                    f.workspace.notifyChange(.launched(process))
                    XCTAssertEqual(f.controller.state(for: f.profile), .running)
                    if reason == "crash" {
                        f.workspace.applications.removeAll()
                        try f.controller.refresh()
                    }
                }
                let before = f.workspace.launches
                f.workspace.notifyTermination(process)
                f.clock.value.addTimeInterval(25)
                await f.drain()
                XCTAssertEqual(f.workspace.launches, before, "\(client.rawValue) \(reason)")
                XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
            }
        }
    }

    func testTerminatedCopyCorrectionGuards() async throws {
        for client in ClientKind.allCases {
            for reason in ["running", "starting", "quitting", "stopped-monitoring", "disabled", "foreign", "unlisted", "system", "bundle", "lock", "ownership"] {
                let f = try ControllerFixture(client: client)
                f.controller.startMonitoring()
                defer { f.controller.stopMonitoring() }
                var request: Task<pid_t, Error>?
                var lock: FileLock?
                var app = f.copyURL
                var bundle = f.bundleID
                switch reason {
                case "running": _ = try await f.controller.open(f.profile)
                case "starting":
                    f.clock.step = 0
                    f.workspace.delayLaunch = true
                    request = Task { try await f.controller.open(f.profile) }
                    await f.drain()
                    XCTAssertNotNil(f.workspace.gate)
                case "quitting":
                    _ = try await f.controller.open(f.profile)
                    try await f.controller.quit(f.profile)
                    XCTAssertEqual(f.controller.state(for: f.profile), .stopping)
                    f.workspace.applications.removeAll()
                case "stopped-monitoring": f.controller.stopMonitoring()
                case "disabled": f.controller.automaticActionsEnabled = false
                case "foreign": app = f.files.root.appendingPathComponent("Other.app")
                case "unlisted": app = f.files.paths.runtimes.appendingPathComponent("\(UUID().uuidString)/Other.app")
                case "system": app = f.files.paths.runtimes.appendingPathComponent("\(Profile.system(client).id.uuidString)/Other.app")
                case "bundle": bundle = "test.unrelated"
                case "lock": lock = try f.files.store.acquireProfileLock(f.profile.id)
                case "ownership":
                    try f.files.fm.removeItem(at: f.files.store.managedRoot(for: f.profile).appendingPathComponent("owner.json"))
                default: break
                }
                let before = f.workspace.launches
                let bare = f.workspace.add(pid: 801, app: app, args: ["fake"], bundle: bundle)
                f.workspace.notifyTermination(bare)
                await f.drain()
                XCTAssertEqual(f.workspace.launches, before, "\(client.rawValue) \(reason)")
                withExtendedLifetime(lock) {}
                if let request {
                    f.workspace.gate?.resume(); f.workspace.gate = nil
                    _ = try await request.value
                }
            }
        }
    }

    func testOwnLaunchThatExitsImmediatelyIsNotRetried() async throws {
        for client in ClientKind.allCases {
            let f = try ControllerFixture(client: client)
            f.controller.startMonitoring()
            defer { f.controller.stopMonitoring() }
            f.workspace.instantExit = true
            do { _ = try await f.controller.open(f.profile); XCTFail("操作应被拒绝") } catch {}
            f.workspace.instantExit = false
            f.workspace.notifyTermination(ApplicationProcess(pid: 101, startedAt: nil, bundleIdentifier: f.bundleID, bundleURL: f.copyURL))
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1, client.rawValue)
        }
    }

    func testTerminatedCopyCorrectionRateLimit() async throws {
        for client in ClientKind.allCases {
            let f = try ControllerFixture(client: client)
            f.clock.step = 0
            f.controller.startMonitoring()
            defer { f.controller.stopMonitoring() }
            f.workspace.notifyTermination(f.bare())
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1)
            let process = try XCTUnwrap(f.controller.instances[f.profile.id]?.first)
            f.workspace.notifyTermination(process)
            f.workspace.notifyTermination(f.bare(pid: 51))
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1)
            f.clock.value.addTimeInterval(20)
            f.workspace.notifyTermination(f.bare(pid: 52))
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 2)
        }
    }

    func testBareCopyExitingDuringOwnershipRecheckReopens() async throws {
        for client in ClientKind.allCases {
            let f = try ControllerFixture(client: client)
            f.clock.step = 0
            _ = f.workspace.add(pid: 801, started: 100, app: f.copyURL, args: ["fake"], bundle: f.bundleID)
            f.controller.startMonitoring()
            defer { f.controller.stopMonitoring() }
            await f.drain()
            f.workspace.onReadApplications = {
                f.workspace.onReadApplications = nil
                f.workspace.applications.removeAll()
            }
            f.clock.value.addTimeInterval(4)
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1)
            XCTAssertTrue(f.workspace.terminations.isEmpty)
        }
    }

    func testCorrectionTerminationNotificationDoesNotScheduleAgain() async throws {
        for client in ClientKind.allCases {
            let f = try ControllerFixture(client: client)
            f.clock.step = 0
            let bare = f.bare()
            f.controller.startMonitoring()
            defer { f.controller.stopMonitoring() }
            await f.drain()
            XCTAssertEqual(f.workspace.terminations, [bare.identity])
            XCTAssertEqual(f.workspace.launches, 0)
            f.workspace.notifyTermination(bare)
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1)
            XCTAssertEqual(f.controller.state(for: f.profile), .running)
        }
    }

    func testTerminatedCopyAndOfficialUpdateReopenOnlyOnce() async throws {
        for client in ClientKind.allCases {
            for officialFirst in [false, true] {
                let f = try ControllerFixture(client: client)
                f.clock.step = 0
                let process = f.workspace.add(pid: 701, app: f.official, args: ["fake", "--user-data-dir=" + f.files.store.directories(for: f.profile).data!.path], bundle: f.bundleID)
                f.controller.startMonitoring()
                defer { f.controller.stopMonitoring() }
                var info = try XCTUnwrap(ClientLocator.info(f.official))
                info["CFBundleShortVersionString"] = "2.0"
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: f.official.appendingPathComponent("Contents/Info.plist"))
                f.workspace.notifyTermination(process)
                _ = f.workspace.add(pid: 702, started: 101, app: f.official, args: ["fake"], bundle: f.bundleID)
                f.clock.value.addTimeInterval(5)
                if officialFirst {
                    try f.controller.refresh()
                    XCTAssertNotNil(f.controller.updateTask)
                }
                f.workspace.notifyTermination(f.bare())
                await f.drain()
                XCTAssertEqual(f.workspace.launches, 1)
                XCTAssertEqual(f.controller.state(for: f.profile), .running)
            }
        }
    }

    func testCorruptCatalogClearsLastClaudeBeforeThrowing() throws {
        let f = try ControllerFixture()
        let process = f.workspace.add(pid: 700, app: f.official, args: ["fake"])
        f.workspace.frontmost = process.identity
        try f.controller.refresh()
        XCTAssertEqual(f.controller.lastClaude, process.identity)
        let corrupt = Data("损坏的列表".utf8)
        try corrupt.write(to: f.files.paths.catalog)
        XCTAssertThrowsError(try f.controller.refresh())
        XCTAssertNil(f.controller.lastClaude)
        XCTAssertEqual(try Data(contentsOf: f.files.paths.catalog), corrupt)
    }

    func testLaunchFailureIncludesSystemReason() async throws {
        let f = try ControllerFixture()
        f.workspace.failLaunch = true
        do {
            _ = try await f.controller.open(f.profile)
            XCTFail("应该报告系统启动错误")
        } catch { XCTAssertTrue(error.localizedDescription.contains("模拟启动失败")) }
        XCTAssertTrue(f.controller.notice?.contains("模拟启动失败") == true)
    }

    func testYoungProcessWaitsAndDuplicateQuitUsesOneRequestWithFreshTimeout() async throws {
        let f = try ControllerFixture()
        f.clock.step = 0
        _ = f.workspace.add(pid: 701, started: 99, app: f.official,
                            args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        let first = Task { try await f.controller.quit(f.profile) }
        await f.drain()
        let second = Task { try await f.controller.quit(f.profile) }
        await f.drain()
        XCTAssertEqual(f.controller.state(for: f.profile), .stopping)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        f.clock.value = Date(timeIntervalSince1970: 103.9)
        try f.controller.refresh()
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        f.clock.value = Date(timeIntervalSince1970: 104)
        await f.drain()
        try await first.value
        try await second.value
        try await f.controller.quit(f.profile)
        XCTAssertEqual(f.workspace.terminations.count, 1)
        f.clock.value = Date(timeIntervalSince1970: 118.9)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: f.profile), .stopping)
        XCTAssertNil(f.controller.notice)
        f.clock.value = Date(timeIntervalSince1970: 119)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        XCTAssertTrue(f.controller.notice?.contains("可能在等你确认") == true)
    }

    func testWaitingQuitRechecksArgumentsAndPIDIdentity() async throws {
        for reused in [false, true] {
            let f = try ControllerFixture()
            f.clock.step = 0
            let args = ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"]
            _ = f.workspace.add(pid: 702, started: 99, app: f.official, args: args)
            let request = Task { try await f.controller.quit(f.profile) }
            await f.drain()
            XCTAssertTrue(f.workspace.terminations.isEmpty)
            if reused {
                f.workspace.applications.removeAll()
                _ = f.workspace.add(pid: 702, started: 102, app: f.official, args: args)
            } else { f.workspace.arguments[702] = nil }
            f.clock.value = Date(timeIntervalSince1970: 104)
            await f.drain()
            do { try await request.value; XCTFail("等待后无法确认原进程时必须拒绝退出") } catch {}
            XCTAssertTrue(f.workspace.terminations.isEmpty)
            XCTAssertNotEqual(f.controller.state(for: f.profile), .stopping)
        }
    }

    func testWaitingQuitDoesNotSignalAnAlreadyExitedProcess() async throws {
        let f = try ControllerFixture()
        f.clock.step = 0
        _ = f.workspace.add(pid: 703, started: 99, app: f.official,
                            args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        let request = Task { try await f.controller.quit(f.profile) }
        await f.drain()
        f.workspace.applications.removeAll()
        f.clock.value = Date(timeIntervalSince1970: 104)
        await f.drain()
        try await request.value
        try f.controller.refresh()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
    }

    func testBareCorrectionWaitsHalfASecondBeforeTerminateAndReopen() async throws {
        let f = try ControllerFixture()
        f.clock.step = 0
        f.workspace.removeOnTerminate = true
        let bare = f.workspace.add(pid: 800, started: 100,
                                   app: f.files.paths.runtimes.appendingPathComponent("\(f.profile.id.uuidString)/Claude 工作.app"), args: ["fake"])
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.workspace.launches, 0)
        f.clock.value = Date(timeIntervalSince1970: 100.4)
        try f.controller.refresh()
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        f.clock.value = Date(timeIntervalSince1970: 100.5)
        await f.drain()
        XCTAssertEqual(f.workspace.terminations, [bare.identity])
        XCTAssertEqual(f.workspace.launches, 1)
    }

    func testWaitingBareCorrectionRechecksArgumentsIdentityAndOwnership() async throws {
        for changed in ["unreadable", "directory", "pid", "owner", "cancel"] {
            let f = try ControllerFixture()
            f.clock.step = 0
            let app = f.files.paths.runtimes.appendingPathComponent("\(f.profile.id.uuidString)/Claude 工作.app")
            _ = f.workspace.add(pid: 801, started: 100, app: app, args: ["fake"])
            f.controller.startMonitoring()
            defer { f.controller.stopMonitoring() }
            await f.drain()
            switch changed {
            case "unreadable": f.workspace.arguments[801] = nil
            case "directory": f.workspace.arguments[801] = ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"]
            case "pid":
                f.workspace.applications.removeAll()
                _ = f.workspace.add(pid: 801, started: 102, app: app, args: ["fake"])
            case "owner": try f.files.fm.removeItem(at: f.files.store.managedRoot(for: f.profile).appendingPathComponent("owner.json"))
            default: f.controller.stopMonitoring()
            }
            f.clock.value = Date(timeIntervalSince1970: 104)
            await f.drain()
            XCTAssertTrue(f.workspace.terminations.isEmpty, changed)
            XCTAssertEqual(f.workspace.launches, 0, changed)
        }
    }

    func testNewControllerOperationClearsOneShotNoticeAndPublishesSameFailureAgain() async throws {
        let f = try ControllerFixture()
        f.workspace.failLaunch = true
        do { _ = try await f.controller.open(f.profile); XCTFail("应失败") } catch {}
        let first = try XCTUnwrap(f.controller.notice)
        var events: [String?] = []
        let observation = f.controller.$notice.dropFirst().sink { events.append($0) }
        do { _ = try await f.controller.open(f.profile); XCTFail("应再次失败") } catch {}
        XCTAssertEqual(events.count, 2)
        if events.count == 2 { XCTAssertNil(events[0]); XCTAssertEqual(events[1], first) }
        f.workspace.failLaunch = false
        _ = try await f.controller.open(f.profile)
        XCTAssertNil(f.controller.notice)
        withExtendedLifetime(observation) {}
    }

    func testQuitConfirmationNoticeClearsWhenProcessExits() async throws {
        let f = try ControllerFixture()
        _ = try await f.controller.open(f.profile)
        try await f.controller.quit(f.profile)
        f.clock.value.addTimeInterval(15)
        try f.controller.refresh()
        XCTAssertNotNil(f.controller.notice)
        f.workspace.applications.removeAll()
        try f.controller.refresh()
        XCTAssertNil(f.controller.notice)
    }

    func testOwnLaunchDoesNotCountAsClientUpdateRestart() async throws {
        let f = try ControllerFixture()
        _ = f.workspace.add(pid: 701, app: f.official, args: ["fake", "--user-data-dir=" + f.files.store.directories(for: f.profile).data!.path])
        f.controller.startMonitoring(); defer { f.controller.stopMonitoring() }
        var info = ClientLocator.info(f.official)!
        info["CFBundleShortVersionString"] = "2.0"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: f.official.appendingPathComponent("Contents/Info.plist"))
        f.workspace.applications.removeAll(); try f.controller.refresh()
        f.actions.failClone = true
        let second = try f.files.store.create(client: .claude, name: "主动打开")
        f.workspace.launchStartedAt = f.clock.value
        let pid = try await f.controller.open(second)
        XCTAssertEqual(f.workspace.applications.first { $0.identity.pid == pid }?.bundleURL, f.official)
        f.clock.value.addTimeInterval(4.1); try f.controller.refresh(); await f.drain()
        XCTAssertEqual(f.workspace.launches, 1)
        _ = f.workspace.add(pid: 702, started: f.clock.value.timeIntervalSince1970, app: f.official, args: ["fake"])
        try f.controller.refresh(); await f.drain()
        XCTAssertEqual(f.workspace.launches, 2)
    }

    func testCommandLineOpenDoesNotTerminateAnotherBareCopy() async throws {
        let f = try ControllerFixture()
        f.workspace.removeOnTerminate = true
        let bare = f.bare()
        let other = try f.files.store.create(client: .claude, name: "B")
        _ = try await f.controller.open(other)
        await f.drain()
        XCTAssertFalse(f.workspace.terminations.contains(bare.identity))
        XCTAssertEqual(f.workspace.launches, 1)
    }

    func testUnchangedRefreshDoesNotPublish() throws {
        let f = try ControllerFixture()
        try f.controller.refresh()
        var changes = 0
        let observation = f.controller.objectWillChange.sink { changes += 1 }
        try f.controller.refresh()
        try f.controller.refresh()
        XCTAssertEqual(changes, 0)
        withExtendedLifetime(observation) {}
    }

    func testDismissedCatalogNoticeDoesNotReappearOnEveryRefresh() throws {
        let f = try ControllerFixture()
        let original = try Data(contentsOf: f.files.paths.catalog)
        try Data("损坏".utf8).write(to: f.files.paths.catalog)
        XCTAssertThrowsError(try f.controller.refresh())
        XCTAssertNotNil(f.controller.notice)
        f.controller.dismissNotice()
        XCTAssertThrowsError(try f.controller.refresh())
        XCTAssertNil(f.controller.notice)
        try original.write(to: f.files.paths.catalog)
        try f.controller.refresh()
        try Data("再次损坏".utf8).write(to: f.files.paths.catalog)
        XCTAssertThrowsError(try f.controller.refresh())
        XCTAssertNotNil(f.controller.notice)
    }

    func testLastClaudeIncludesAnUnlistedWindow() throws {
        let f = try ControllerFixture()
        let unknown = f.workspace.add(pid: 900, app: f.official, args: ["fake", "--user-data-dir=/unlisted"])
        f.workspace.frontmost = unknown.identity
        try f.controller.refresh()
        XCTAssertNil(f.controller.frontmostProfileID)
        XCTAssertEqual(f.controller.lastClaude, unknown.identity)
    }

    func testDeleteMatchesTargetEvenBeforeFirstRefresh() async throws {
        let f = try ControllerFixture()
        _ = f.workspace.add(pid: 901, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        do { try await f.controller.delete(f.profile, trash: f.files.trash); XCTFail("操作应被拒绝") } catch {}
        XCTAssertTrue(f.files.fm.fileExists(atPath: f.files.store.managedRoot(for: f.profile).path))
    }

    func testCleanupFailureCannotTurnSuccessfulDeleteIntoFailure() async throws {
        let f = try Fixture(), store = f.store
        let profile = try store.create(client: .claude, name: "删除")
        _ = try f.directory("support/Runtimes.noindex/\(profile.id.uuidString)")
        let runtime = RuntimeStore(root: f.paths.runtimes, remove: { _ in throw MultiRunError("模拟删除失败") })
        let controller = InstanceController(store: store, runtimes: runtime,
                                            locator: ClientLocator(home: f.root, applications: f.root, registered: { _ in nil }), accounts: AccountOperations(store: store, openFiles: AccountsNoOpenFiles()), claudeCodeSessions: ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }), workspace: FakeWorkspace())
        try await controller.delete(profile, trash: f.trash)
        XCTAssertTrue(try store.load().allSatisfy { $0.origin == .system })
    }

    func testProcessCanBeAliveBeforeWorkspaceRegistration() async throws {
        let f = try ControllerFixture()
        f.workspace.hideLaunchedProcess = true
        let pid = try await f.controller.open(f.profile)
        XCTAssertEqual(pid, 101)
        XCTAssertTrue(f.workspace.applications.isEmpty)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        let repeated = try await f.controller.open(f.profile)
        XCTAssertEqual(repeated, pid)
        XCTAssertEqual(f.workspace.launches, 1)
    }

    func testControllerRemoveCleansRuntimeButPreservesImportedData() async throws {
        let f = try Fixture(), store = f.store, workspace = FakeWorkspace()
        let data = try f.directory("external")
        let profile = try store.importProfile(client: .claude, name: "导入", data: data)
        let runtime = try f.directory("support/Runtimes.noindex/\(profile.id.uuidString)")
        let controller = InstanceController(store: store, locator: ClientLocator(home: f.root, applications: f.root, registered: { _ in nil }), accounts: AccountOperations(store: store, openFiles: AccountsNoOpenFiles()), claudeCodeSessions: ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }), workspace: workspace)
        try await controller.remove(profile)
        XCTAssertTrue(try store.load().allSatisfy { $0.origin == .system })
        XCTAssertFalse(f.fm.fileExists(atPath: runtime.path))
        XCTAssertTrue(f.fm.fileExists(atPath: data.path))
    }

    func testControllerRemoveRespectsAnInFlightProfileLock() async throws {
        let f = try Fixture(), store = f.store
        let data = try f.directory("external")
        let profile = try store.importProfile(client: .claude, name: "导入", data: data)
        let lock = try store.acquireProfileLock(profile.id)
        let controller = InstanceController(store: store, locator: ClientLocator(home: f.root, applications: f.root, registered: { _ in nil }), accounts: AccountOperations(store: store, openFiles: AccountsNoOpenFiles()), claudeCodeSessions: ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }), workspace: FakeWorkspace())
        do { try await controller.remove(profile); XCTFail("操作应被拒绝") } catch {}
        XCTAssertEqual(try store.load().filter { $0.origin != .system }, [profile])
        withExtendedLifetime(lock) {}
    }

    func testListingIncludesStatusPIDDirectoriesAndSelectedOfficialApplication() async throws {
        let f = try ControllerFixture()
        let pid = try await f.controller.open(f.profile)
        let entry = try XCTUnwrap(f.controller.listings().first { $0.profile.id == f.profile.id })
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        XCTAssertEqual(json["state"] as? String, "running")
        XCTAssertEqual(json["pid"] as? Int, Int(pid))
        XCTAssertEqual(json["dataDirectory"] as? String, f.files.store.directories(for: f.profile).data!.path)
        XCTAssertEqual(json["applicationPath"] as? String, f.official.path)
        XCTAssertEqual(json["bundleIdentifier"] as? String, "test.claude")
    }

    func testLaunchPublishesStateAndRepeatedOpenActivatesSameProcess() async throws {
        let f = try ControllerFixture()
        var states: [InstanceState] = []
        let token = f.controller.$states.sink { states.append($0[f.profile.id] ?? .stopped) }
        let pid = try await f.controller.open(f.profile)
        XCTAssertEqual(pid, 101)
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        let secondPID = try await f.controller.open(f.profile)
        XCTAssertEqual(secondPID, pid)
        XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertEqual(f.workspace.activations.count, 1)
        XCTAssertTrue(states.contains(.starting)); XCTAssertTrue(states.contains(.running))
        withExtendedLifetime(token) {}
        XCTAssertNoThrow(try f.files.store.acquireProfileLock(f.profile.id))
    }

    func testDuplicateClicksDuringLaunchShareOneRequestAndHoldProfileLock() async throws {
        let f = try ControllerFixture()
        f.clock.step = 0
        f.workspace.delayLaunch = true
        let first = Task { try await f.controller.open(f.profile) }
        for _ in 0..<100 where f.workspace.gate == nil { await Task.yield() }
        XCTAssertEqual(f.controller.state(for: f.profile), .starting)
        XCTAssertThrowsError(try f.files.store.acquireProfileLock(f.profile.id))
        let second = Task { try await f.controller.open(f.profile) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(f.workspace.launches, 1)
        f.workspace.gate?.resume(); f.workspace.gate = nil
        let firstPID = try await first.value, secondPID = try await second.value
        XCTAssertEqual(firstPID, secondPID)
        XCTAssertEqual(f.workspace.launches, 1)
    }

    func testCodexWindowBlocksBothClientsWithoutDelayingItsOwnOpen() async throws {
        for client in ClientKind.allCases {
            let f = try ControllerFixture(client: .codex, bothClients: true)
            f.workspace.visibleWindowPIDs = []
            let started = f.clock.value
            let pid = try await f.controller.open(.system(.codex))
            XCTAssertLessThan(f.clock.value.timeIntervalSince(started), 10)
            XCTAssertEqual(f.controller.state(for: .system(.codex)), .running)

            let next = try f.files.store.create(client: client, name: "下一个")
            f.clock.step = 0
            let opening = Task { try await f.controller.open(next) }
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1)
            XCTAssertEqual(f.controller.state(for: next), .starting)
            f.workspace.visibleWindowPIDs = [pid]
            let nextPID = try await opening.value
            XCTAssertEqual(nextPID, 102)
        }
    }

    func testConcurrentCodexOpensWaitForEachNewWindowIncludingPendingCallback() async throws {
        let f = try ControllerFixture(client: .codex)
        let second = try f.files.store.create(client: .codex, name: "第二")
        let third = try f.files.store.create(client: .codex, name: "第三")
        f.clock.step = 0
        f.workspace.visibleWindowPIDs = []
        f.workspace.delayLaunch = true
        let first = Task { try await f.controller.open(f.profile) }
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 1)
        f.workspace.delayLaunch = false
        let next = Task { try await f.controller.open(second) }
        let last = Task { try await f.controller.open(third) }
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertEqual(f.controller.state(for: second), .starting)
        XCTAssertEqual(f.controller.state(for: third), .starting)
        f.workspace.gate?.resume(); f.workspace.gate = nil
        let pid = try await first.value
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 1)
        f.workspace.visibleWindowPIDs = [pid]
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 2)
        f.workspace.visibleWindowPIDs = [pid, 102]
        let pids = try await [next.value, last.value]
        XCTAssertEqual(Set(pids), [102, 103])
    }

    func testCodexExitFailureAndWindowTimeoutReleaseTheNextLaunch() async throws {
        for reason in ["exit", "failure", "timeout"] {
            let f = try ControllerFixture(client: .codex)
            let next = try f.files.store.create(client: .codex, name: "下一个")
            f.clock.step = 0
            f.workspace.visibleWindowPIDs = []
            f.workspace.delayLaunch = true
            f.workspace.failLaunch = reason == "failure"
            let first = Task { try await f.controller.open(f.profile) }
            await f.drain()
            let started = f.clock.value
            f.workspace.failLaunch = false
            f.workspace.delayLaunch = false
            let opening = Task { try await f.controller.open(next) }
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1, reason)
            f.workspace.gate?.resume(); f.workspace.gate = nil
            if reason == "failure" {
                do { _ = try await first.value; XCTFail("应报告启动失败") } catch {}
            } else {
                _ = try await first.value
                if reason == "exit" {
                    f.workspace.processList.removeAll()
                } else {
                    f.clock.value = started.addingTimeInterval(9.9)
                    await f.drain()
                    XCTAssertEqual(f.workspace.launches, 1)
                    f.clock.value = started.addingTimeInterval(10)
                }
            }
            let pid = try await opening.value
            XCTAssertEqual(pid, 102, reason)
        }
    }

    func testClaudeLaunchDoesNotWaitForWindow() async throws {
        let f = try ControllerFixture(bothClients: true)
        f.workspace.visibleWindowPIDs = []
        let started = f.clock.value
        _ = try await f.controller.open(f.profile)
        _ = try await f.controller.open(.system(.codex))
        XCTAssertLessThan(f.clock.value.timeIntervalSince(started), 10)
        XCTAssertEqual(f.workspace.launches, 2)
    }

    func testCancelWaitingLaunchLeavesNextLaunchBlockedUntilWindowAppears() async throws {
        let f = try ControllerFixture(client: .codex)
        let cancelled = try f.files.store.create(client: .codex, name: "取消")
        let next = try f.files.store.create(client: .codex, name: "下一个")
        f.clock.step = 0
        f.workspace.visibleWindowPIDs = []
        let pid = try await f.controller.open(f.profile)
        let waiting = Task { try await f.controller.open(cancelled) }
        await f.drain()
        XCTAssertEqual(f.controller.state(for: cancelled), .starting)
        waiting.cancel()
        do { _ = try await waiting.value; XCTFail("应取消启动") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(f.controller.state(for: cancelled), .stopped)
        XCTAssertNoThrow(try f.files.store.acquireProfileLock(cancelled.id))
        let opening = Task { try await f.controller.open(next) }
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 1)
        f.workspace.visibleWindowPIDs = [pid]
        let nextPID = try await opening.value
        XCTAssertEqual(nextPID, 102)
    }

    func testOwnershipTimeoutStartsAfterWindowWait() async throws {
        let f = try ControllerFixture(client: .codex)
        let next = try f.files.store.create(client: .codex, name: "下一个")
        f.clock.step = 0
        f.workspace.visibleWindowPIDs = []
        _ = try await f.controller.open(f.profile)
        let started = f.clock.value
        f.workspace.omitArguments = true
        let opening = Task { try await f.controller.open(next) }
        await f.drain()
        f.clock.value = started.addingTimeInterval(10)
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 2)
        f.clock.value = started.addingTimeInterval(29)
        await f.drain()
        XCTAssertEqual(f.controller.state(for: next), .starting)
        f.clock.value = started.addingTimeInterval(30)
        do { _ = try await opening.value; XCTFail("归属不能确认应超时") }
        catch { XCTAssertTrue(error.localizedDescription.contains("20 秒")) }
    }

    func testLaunchFailureAndImmediateExitReturnToStopped() async throws {
        for instantExit in [false, true] {
            let f = try ControllerFixture()
            f.workspace.failLaunch = !instantExit
            f.workspace.instantExit = instantExit
            do { _ = try await f.controller.open(f.profile); XCTFail("应报告启动失败") } catch {}
            XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
            XCTAssertNotNil(f.controller.notice)
            XCTAssertNoThrow(try f.files.store.acquireProfileLock(f.profile.id))
        }
    }

    func testSystemReturningAnotherProfileIsRejectedAndNeverTerminated() async throws {
        let f = try ControllerFixture()
        f.workspace.returned = f.workspace.add(pid: 70, app: f.official, args: ["fake"])
        do { _ = try await f.controller.open(f.profile); XCTFail("返回默认实例应失败") }
        catch { XCTAssertTrue(error.localizedDescription.contains("其他分身")) }
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.workspace.applications.count, 1)
    }

    func testUnreadableArgumentsWaitFor20SecondsAndReleaseLock() async throws {
        let f = try ControllerFixture()
        f.workspace.omitArguments = true
        do { _ = try await f.controller.open(f.profile); XCTFail("归属不能确认应超时") }
        catch { XCTAssertTrue(error.localizedDescription.contains("20 秒")) }
        XCTAssertGreaterThanOrEqual(f.clock.value.timeIntervalSince1970, 120)
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertNoThrow(try f.files.store.acquireProfileLock(f.profile.id))
    }

    func testWorkspaceCallbackThatNeverReturnsAlsoTimesOut() async throws {
        let f = try ControllerFixture()
        f.workspace.delayLaunch = true
        do { _ = try await f.controller.open(f.profile); XCTFail("应超时") } catch {}
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
        XCTAssertNoThrow(try f.files.store.acquireProfileLock(f.profile.id))
        f.workspace.gate?.resume(); f.workspace.gate = nil
        await f.drain()
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
        XCTAssertNoThrow(try f.files.store.acquireProfileLock(f.profile.id))
    }

    func testLateFailedCallbackCannotOverwriteALaterSuccessfulLaunch() async throws {
        let f = try ControllerFixture()
        f.workspace.delayLaunch = true
        f.workspace.failLaunch = true
        do { _ = try await f.controller.open(f.profile); XCTFail("第一次应超时") } catch {}
        let delayed = f.workspace.gate
        f.workspace.gate = nil
        f.workspace.delayLaunch = false
        f.workspace.failLaunch = false
        _ = try await f.controller.open(f.profile)
        delayed?.resume()
        await f.drain()
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        XCTAssertEqual(f.controller.instances[f.profile.id]?.first?.identity.pid, 102)
    }

    func testProcessAppearingWhileAcquiringLockIsReused() async throws {
        let f = try ControllerFixture()
        var reads = 0
        f.workspace.onReadApplications = {
            reads += 1
            if reads == 2 {
                f.workspace.onReadApplications = nil
                _ = f.workspace.add(pid: 80, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
            }
        }
        let pid = try await f.controller.open(f.profile)
        XCTAssertEqual(pid, 80)
        XCTAssertEqual(f.workspace.launches, 0)
        XCTAssertEqual(f.workspace.activations.count, 1)
    }

    func testHeldProfileLockAndBadOwnershipPreventLaunch() async throws {
        let f = try ControllerFixture()
        let lock = try f.files.store.acquireProfileLock(f.profile.id)
        do { _ = try await f.controller.open(f.profile); XCTFail("锁被占用应拒绝") } catch {}
        XCTAssertEqual(f.workspace.launches, 0)
        withExtendedLifetime(lock) {}
        let g = try ControllerFixture()
        try g.files.fm.removeItem(at: g.files.store.managedRoot(for: g.profile).appendingPathComponent("owner.json"))
        do { _ = try await g.controller.open(g.profile); XCTFail("没有归属证明应拒绝") } catch {}
        XCTAssertEqual(g.workspace.launches, 0)
    }

    func testQuitAllowsStoppedSystemAndRejectsUnreadableOwnership() async throws {
        let f = try ControllerFixture()
        try await f.controller.quit(.system(.claude))
        let pid = try await f.controller.open(f.profile)
        f.workspace.arguments[pid] = nil
        do { try await f.controller.quit(f.profile); XCTFail("无法确认归属必须拒绝退出") } catch {}
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        let spoofed = Profile(id: Profile.system(.claude).id, client: .claude, origin: .managed, name: "伪装")
        do { try await f.controller.quit(spoofed); XCTFail("默认配置的保留 ID 必须拒绝退出") } catch {}
    }

    func testQuitTimeoutExplainsConfirmationAndNeverForceKills() async throws {
        let f = try ControllerFixture()
        _ = try await f.controller.open(f.profile)
        try await f.controller.quit(f.profile)
        XCTAssertEqual(f.controller.state(for: f.profile), .stopping)
        f.clock.value.addTimeInterval(15)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        XCTAssertTrue(f.controller.notice?.contains("可能在等你确认") == true)
        XCTAssertEqual(f.workspace.terminations.count, 1)
    }

    func testQuitAndRefreshTrackExitAndFrontmostProfile() async throws {
        let f = try ControllerFixture()
        _ = try await f.controller.open(f.profile)
        f.workspace.frontmost = f.workspace.applications[0].identity
        try f.controller.refresh()
        XCTAssertEqual(f.controller.frontmostProfileID, f.profile.id)
        XCTAssertEqual(f.controller.lastClaude, f.workspace.frontmost)
        f.workspace.removeOnTerminate = true
        try await f.controller.quit(f.profile)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
    }

    func testPIDReuseIsNotRetainedDuringRefreshOrQuit() async throws {
        let f = try ControllerFixture()
        let pid = try await f.controller.open(f.profile)
        f.workspace.applications.removeAll()
        _ = f.workspace.add(pid: pid, started: 999, app: f.official, args: nil)
        try f.controller.refresh()
        XCTAssertNil(f.controller.instances[f.profile.id])
        do { try await f.controller.quit(f.profile); XCTFail("PID 被复用后不能退出旧归属") } catch {}
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    func testBareCopyIsCorrectedAndRateLimitedFor20Seconds() async throws {
        let f = try ControllerFixture()
        f.workspace.removeOnTerminate = true
        let bare = f.bare()
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.contains(bare.identity))
        XCTAssertEqual(f.workspace.launches, 1)
        _ = f.bare(pid: 51)
        try f.controller.refresh()
        await f.drain()
        XCTAssertEqual(f.workspace.terminations.count, 1)
        f.clock.value.addTimeInterval(21)
        try f.controller.refresh()
        await f.drain()
        XCTAssertEqual(f.workspace.terminations.count, 2)
        XCTAssertEqual(f.workspace.launches, 1)
    }

    func testUnreadableForeignAndStartingBareCopiesAreUntouched() async throws {
        let unreadable = try ControllerFixture()
        unreadable.controller.startMonitoring()
        defer { unreadable.controller.stopMonitoring() }
        _ = unreadable.bare(args: nil)
        try unreadable.controller.refresh()
        await unreadable.drain()
        XCTAssertTrue(unreadable.workspace.terminations.isEmpty)
        let foreign = try ControllerFixture()
        foreign.controller.startMonitoring()
        defer { foreign.controller.stopMonitoring() }
        _ = foreign.workspace.add(pid: 42, app: foreign.files.root.appendingPathComponent("Other.app"), args: ["fake"])
        try foreign.controller.refresh()
        await foreign.drain()
        XCTAssertTrue(foreign.workspace.terminations.isEmpty)
        let starting = try ControllerFixture()
        starting.controller.startMonitoring()
        defer { starting.controller.stopMonitoring() }
        starting.workspace.delayLaunch = true
        starting.clock.step = 0
        let launch = Task { try await starting.controller.open(starting.profile) }
        for _ in 0..<100 where starting.workspace.gate == nil { await Task.yield() }
        _ = starting.bare()
        try starting.controller.refresh()
        await starting.drain()
        XCTAssertNotNil(starting.workspace.gate)
        XCTAssertTrue(starting.workspace.terminations.isEmpty)
        starting.workspace.applications.removeAll()
        starting.workspace.gate?.resume(); starting.workspace.gate = nil
        _ = try await launch.value
    }

    func testDeleteUsesFreshProcessesAndRefusesUnreadableClient() async throws {
        let f = try ControllerFixture()
        _ = try await f.controller.open(f.profile)
        let before = try tree(f.files.store.managedRoot(for: f.profile))
        do { try await f.controller.delete(f.profile, trash: f.files.trash); XCTFail("操作应被拒绝") } catch {}
        f.workspace.arguments.removeAll()
        do { try await f.controller.delete(f.profile, trash: f.files.trash); XCTFail("操作应被拒绝") } catch {}
        XCTAssertEqual(try tree(f.files.store.managedRoot(for: f.profile)), before)
    }

    func testBareCopyWithoutOwnedDataIsNotAutomaticallyTerminated() async throws {
        let f = try ControllerFixture()
        _ = f.bare()
        try f.files.fm.removeItem(at: f.files.store.managedRoot(for: f.profile).appendingPathComponent("owner.json"))
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.workspace.launches, 0)
    }

    func testMonitoringCanBeStartedAndStoppedWithoutLaunchingAnything() async throws {
        let f = try ControllerFixture()
        f.controller.startMonitoring()
        f.controller.startMonitoring()
        f.controller.stopMonitoring()
        XCTAssertEqual(f.controller.profiles.count, 3)
        XCTAssertEqual(f.workspace.launches, 0)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    func testFailedBareCopyReopenRemainsVisibleUntilRunningOrRemoved() async throws {
        let f = try ControllerFixture()
        _ = f.bare(); f.workspace.removeOnTerminate = true; f.workspace.failLaunch = true
        f.controller.startMonitoring(); defer { f.controller.stopMonitoring() }
        await f.drain()
        XCTAssertEqual(f.workspace.terminations.count, 1)
        XCTAssertFalse(f.controller.persistentNotices.isEmpty)
        f.controller.beginOperation(); try f.controller.refresh()
        XCTAssertFalse(f.controller.persistentNotices.isEmpty)
        _ = f.workspace.add(pid: 200, app: f.official, args: ["fake", "--user-data-dir=" + f.files.store.directories(for: f.profile).data!.path])
        try f.controller.refresh()
        XCTAssertTrue(f.controller.persistentNotices.isEmpty)
    }
}
