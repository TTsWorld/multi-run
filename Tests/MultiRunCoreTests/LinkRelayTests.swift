import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class FakeRelaySystem: LinkRelaySystem {
    var recorder: SystemCallRecorder?
    var handler: ClientApplication?
    var processList: [ApplicationProcess] = []
    var frontmost: ProcessIdentity?
    var setCalls: [ClientApplication] = []
    var sent: [ProcessIdentity] = []
    var opened: [ClientApplication] = []
    var activated: [ProcessIdentity] = []
    var suspendSetting = false
    var gate: CheckedContinuation<Void, Never>?
    var failSetting = false
    var failDelivery = false
    var failOpen = false
    var maximumConcurrent = 0
    var concurrent = 0
    var reads = 0
    var readProcesses: ((Int) -> [ApplicationProcess])?
    var applications: [ApplicationProcess] { reads += 1; return readProcesses?(reads) ?? processList }

    func setHandler(_ application: ClientApplication) async throws {
        recorder?.record("link.setHandler", [application.url.path])
        concurrent += 1; maximumConcurrent = max(concurrent, maximumConcurrent)
        defer { concurrent -= 1 }
        setCalls.append(application)
        if suspendSetting { await withCheckedContinuation { gate = $0 } }
        if failSetting { throw MultiRunError("系统拒绝设置") }
        handler = application
    }
    func activate(_ process: ProcessIdentity) { activated.append(process) }
    func send(_ url: URL, to process: ProcessIdentity) throws {
        recorder?.record("link.send", [Log.redact(url), String(process.pid)])
        if failDelivery { throw MultiRunError(url.absoluteString) }
        sent.append(process)
    }
    func open(_ url: URL, with application: ClientApplication) async throws {
        recorder?.record("link.open", [Log.redact(url), application.url.path])
        if failOpen { throw MultiRunError(url.absoluteString) }
        opened.append(application)
    }
}

@MainActor
final class RelayFixture {
    let files: Fixture
    let system = FakeRelaySystem()
    let own: ClientApplication
    let official: ClientApplication
    let clock = TestClock()
    var sleeps: [TimeInterval] = []
    var relay: LinkRelay!
    init(hasClaude: Bool = true, disabled: Bool = false) throws {
        files = try Fixture()
        system.recorder = SystemCallRecorder(file: files.paths.systemCalls)
        own = ClientApplication(url: files.root.appendingPathComponent("MultiRun.app"), bundleIdentifier: "test.multirun")
        official = ClientApplication(url: files.root.appendingPathComponent("Claude.app"), bundleIdentifier: "test.claude")
        if hasClaude { _ = try files.store.create(client: .claude, name: "工作") }
        system.handler = official
        let options = DevelopmentOptions(environment: disabled ? ["MULTIRUN_CLAUDE_APP": official.url.path] : [:])
        relay = LinkRelay(store: files.store, own: own, official: official, system: system, options: options,
                          now: { [clock] in clock.value }, sleep: { [weak self] seconds in
            guard let self else { return }
            self.sleeps.append(seconds)
            self.clock.value.addTimeInterval(seconds)
            await Task.yield()
        })
    }
    func process(pid: pid_t, started: TimeInterval = 1, data: URL?, bundle: String = "test.claude") -> ApplicationProcess {
        ApplicationProcess(pid: pid, startedAt: Date(timeIntervalSince1970: started), bundleIdentifier: bundle,
                           bundleURL: official.url, arguments: ["fake"] + (data.map { ["--user-data-dir=\($0.path)"] } ?? []))
    }
    func profile() throws -> Profile { try XCTUnwrap(files.store.load().first { $0.client == .claude && $0.origin != .system }) }
    func drain() async { for _ in 0..<150 { await Task.yield() } }
    func releaseSetting() { system.suspendSetting = false; system.gate?.resume(); system.gate = nil }
}

@MainActor
final class LinkRelayTests: XCTestCase {
    func testMultiClaudePresenceTransitionsChooseOnlyRequiredActions() {
        XCTAssertEqual(LinkRelay.multiClaudeAction(wasRunning: false, isRunning: false), .none)
        XCTAssertEqual(LinkRelay.multiClaudeAction(wasRunning: false, isRunning: true), .check)
        XCTAssertEqual(LinkRelay.multiClaudeAction(wasRunning: true, isRunning: true), .none)
        XCTAssertEqual(LinkRelay.multiClaudeAction(wasRunning: true, isRunning: false), .terminated)
    }

    func testTakesOverOnlyWhenAllThreeConditionsHold() async throws {
        let eligible = try RelayFixture()
        eligible.relay.check(); await eligible.relay.settle()
        XCTAssertEqual(eligible.system.handler, eligible.own)
        XCTAssertEqual(eligible.system.setCalls, [eligible.own])
        for missing in ["multiClaude", "profile", "handler", "unknownHandler", "override"] {
            let f = try RelayFixture(hasClaude: missing != "profile", disabled: missing == "override")
            if missing == "profile" { _ = try f.files.store.create(client: .codex, name: "只有 Codex") }
            if missing == "multiClaude" { f.system.processList = [f.process(pid: 55, data: nil, bundle: "me.somalabs.multiclaude")] }
            if missing == "handler" { f.system.handler = ClientApplication(url: f.files.root.appendingPathComponent("Other.app"), bundleIdentifier: "other") }
            if missing == "unknownHandler" { f.system.handler = nil }
            let before = f.system.handler
            f.relay.check(); await f.relay.settle()
            XCTAssertEqual(f.system.handler, before, missing)
            XCTAssertTrue(f.system.setCalls.isEmpty, missing)
        }
    }

    func testGivesBackWhenMultiClaudeRunsOrLastClaudeProfileIsRemoved() async throws {
        for condition in ["multiClaude", "lastProfile"] {
            let f = try RelayFixture(disabled: condition == "override")
            f.system.handler = f.own
            if condition == "multiClaude" { f.system.processList = [f.process(pid: 55, data: nil, bundle: "me.somalabs.multiclaude")] }
            if condition == "lastProfile" {
                let p = try f.profile()
                _ = try f.files.store.deleteLocked(p, isRunning: { _ in false }, trash: f.files.trash)
            }
            f.relay.profilesDidChange(); await f.relay.settle()
            XCTAssertEqual(f.system.handler, f.official, condition)
        }
    }

    func testStartupSelfHandlerWithoutEligibleProfileIsRestored() async throws {
        let f = try RelayFixture(hasClaude: false)
        f.system.handler = f.own
        f.relay.applicationDidStart()
        await f.drain()
        XCTAssertEqual(f.system.handler, f.official)
        XCTAssertEqual(f.sleeps, [2])
    }

    func testHandlerSettingsAreSerializedAndLatestReturnIntentWins() async throws {
        let f = try RelayFixture()
        f.system.suspendSetting = true
        f.relay.check()
        for _ in 0..<100 where f.system.gate == nil { await Task.yield() }
        XCTAssertTrue(f.relay.isSettingHandler)
        let p = try f.profile()
        _ = try f.files.store.deleteLocked(p, isRunning: { _ in false }, trash: f.files.trash)
        f.relay.profilesDidChange()
        f.releaseSetting()
        await f.relay.settle()
        XCTAssertEqual(f.system.setCalls, [f.own, f.official])
        XCTAssertEqual(f.system.maximumConcurrent, 1)
        XCTAssertEqual(f.system.handler, f.official)
    }

    func testLatestTakeoverIntentDuringReturnIsAppliedAfterward() async throws {
        let f = try RelayFixture(hasClaude: false)
        f.system.handler = f.own
        f.system.suspendSetting = true
        f.relay.check()
        for _ in 0..<100 where f.system.gate == nil { await Task.yield() }
        _ = try f.files.store.create(client: .claude, name: "第一个")
        f.relay.profilesDidChange()
        f.releaseSetting()
        await f.relay.settle()
        XCTAssertEqual(f.system.setCalls, [f.official, f.own])
        XCTAssertEqual(f.system.maximumConcurrent, 1)
        XCTAssertEqual(f.system.handler, f.own)
    }

    func testLifecycleDelaysAndNoPollingOrStealingFromOtherHandlers() async throws {
        let f = try RelayFixture()
        f.relay.applicationDidStart(); await f.drain()
        f.system.handler = f.official
        f.relay.claudeDidLaunch(); await f.drain()
        f.system.handler = f.official
        f.relay.multiClaudeDidTerminate(); await f.drain()
        XCTAssertEqual(f.sleeps, [2, 6, 2])
        let calls = f.system.setCalls.count
        f.system.handler = ClientApplication(url: f.files.root.appendingPathComponent("Other.app"), bundleIdentifier: "other")
        f.relay.check(); await f.relay.settle()
        await f.drain()
        XCTAssertEqual(f.system.setCalls.count, calls)
        XCTAssertEqual(f.system.handler?.bundleIdentifier, "other")
    }

    func testTerminationReturnsHandlerAndWaitsNoLongerThanThreeSeconds() async throws {
        let f = try RelayFixture()
        f.relay.check(); await f.relay.settle()
        await f.relay.prepareForTermination()
        XCTAssertEqual(f.system.handler, f.official)
        let delayed = try RelayFixture()
        delayed.system.suspendSetting = true
        delayed.relay.check()
        for _ in 0..<100 where delayed.system.gate == nil { await Task.yield() }
        let start = delayed.clock.value
        await delayed.relay.prepareForTermination()
        XCTAssertLessThanOrEqual(delayed.clock.value.timeIntervalSince(start), 3.1)
        XCTAssertGreaterThanOrEqual(delayed.clock.value.timeIntervalSince(start), 3)
        delayed.releaseSetting()
        await delayed.relay.settle()
        XCTAssertEqual(delayed.system.handler, delayed.official)
    }

    func testTransferPrefersFrontClaudeThenLastUsedThenOfficialApp() async throws {
        let f = try RelayFixture()
        let p = try f.profile(), data = f.files.store.directories(for: p).data!
        let front = f.process(pid: 10, data: data), last = f.process(pid: 11, data: nil)
        let url = URL(string: "claude://callback?code=private-test-value")!
        f.system.processList = [front, last]
        f.system.frontmost = front.identity
        try await f.relay.handle(url, lastUsed: last.identity)
        XCTAssertEqual(f.system.sent, [front.identity])
        f.system.frontmost = nil
        try await f.relay.handle(url, lastUsed: last.identity)
        XCTAssertEqual(f.system.sent, [front.identity, last.identity])
        f.system.processList = []
        try await f.relay.handle(url, lastUsed: last.identity)
        XCTAssertEqual(f.system.opened, [f.official])
        try await f.relay.handle(URL(string: "codex://callback")!, lastUsed: last.identity)
        XCTAssertEqual(f.system.opened, [f.official])
        XCTAssertEqual(f.system.sent.count, 2)
    }

    func testAllClaudeWindowsCanReceiveLinksButUnconfirmedProcessesCannot() async throws {
        for scenario in ["unreadable", "unknownDirectory", "wrongBundle", "noStart"] {
            let f = try RelayFixture()
            var process = f.process(pid: 10, data: nil)
            var previous = process.identity
            if scenario == "unreadable" { process.arguments = nil }
            if scenario == "unknownDirectory" { process.arguments = ["fake", "--user-data-dir=/unknown"] }
            if scenario == "wrongBundle" { process = f.process(pid: 10, data: nil, bundle: "other") }
            if scenario == "noStart" {
                process = ApplicationProcess(pid: 10, startedAt: nil, bundleIdentifier: "test.claude", arguments: ["fake"])
                previous = process.identity
            }
            f.system.processList = [process]
            if scenario == "noStart" {
                do { try await f.relay.handle(URL(string: "claude://test")!, lastUsed: previous); XCTFail("无法确认身份应拒绝") } catch {}
                XCTAssertTrue(f.system.sent.isEmpty)
                XCTAssertTrue(f.system.opened.isEmpty)
            } else {
                try await f.relay.handle(URL(string: "claude://test")!, lastUsed: previous)
                if scenario == "wrongBundle" { XCTAssertEqual(f.system.opened, [f.official]); XCTAssertTrue(f.system.sent.isEmpty) }
                else { XCTAssertEqual(f.system.sent, [process.identity]); XCTAssertTrue(f.system.opened.isEmpty) }
            }
        }
    }

    func testPIDReusedBetweenSelectionAndSendingIsRejected() async throws {
        let f = try RelayFixture()
        let original = f.process(pid: 10, data: nil), reused = f.process(pid: 10, started: 2, data: nil)
        f.system.readProcesses = { $0 == 1 ? [original] : [reused] }
        do { try await f.relay.handle(URL(string: "claude://callback?code=private-test-value")!, lastUsed: original.identity); XCTFail("不应发送") }
        catch { XCTAssertFalse(error.localizedDescription.contains("private-test-value")) }
        XCTAssertTrue(f.system.sent.isEmpty)
        XCTAssertTrue(f.system.opened.isEmpty)
    }

    func testErrorsNeverExposeLinkContentsAndRelayWritesNoFiles() async throws {
        let f = try RelayFixture()
        let process = f.process(pid: 10, data: nil)
        f.system.processList = [process]
        f.system.frontmost = process.identity
        let url = URL(string: "claude://callback?code=private-test-value")!
        let before = try tree(f.files.root)
        f.system.failDelivery = true
        do { try await f.relay.handle(url); XCTFail("应报告发送失败") }
        catch {
            XCTAssertFalse(error.localizedDescription.contains("private-test-value"))
            XCTAssertFalse(error.localizedDescription.contains("claude:"))
            XCTAssertTrue(error.localizedDescription.contains("自动化"))
        }
        f.system.processList = []
        f.system.failOpen = true
        do { try await f.relay.handle(url); XCTFail("应报告打开失败") }
        catch { XCTAssertFalse(error.localizedDescription.contains("private-test-value")) }
        XCTAssertEqual(try tree(f.files.root).filter { $0.key != "/system-calls.jsonl" }, before)
        XCTAssertFalse(try String(contentsOf: f.files.paths.systemCalls, encoding: .utf8).contains("private-test-value"))
        XCTAssertFalse(f.relay.notice?.contains("private-test-value") == true)
    }

    func testSettingFailureIsReportedWithoutRepeatedRequests() async throws {
        let f = try RelayFixture()
        f.system.failSetting = true
        f.relay.check(); await f.relay.settle()
        XCTAssertNotNil(f.relay.notice)
        XCTAssertEqual(f.system.setCalls.count, 1)
        XCTAssertFalse(f.relay.isSettingHandler)
    }

    func testResolvedRelayFailureClearsSourceAndSameFailureCanPublishAgain() async throws {
        let f = try RelayFixture()
        f.system.failSetting = true
        f.relay.check()
        await f.relay.settle()
        let first = try XCTUnwrap(f.relay.notice)
        f.system.failSetting = false
        f.relay.check()
        await f.relay.settle()
        XCTAssertNil(f.relay.notice)
        f.system.handler = f.official
        f.system.failSetting = true
        var messages: [String?] = []
        let observation = f.relay.$notice.dropFirst().sink { messages.append($0) }
        f.relay.check()
        await f.relay.settle()
        XCTAssertEqual(messages, [first])
        withExtendedLifetime(observation) {}
    }

    private func noticeModel(_ f: RelayFixture) -> AppModel {
        let store = f.files.store, locator = ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil })
        let controller = InstanceController(store: store, runtimes: RuntimeActions().store(root: f.files.paths.runtimes), locator: locator,
                                            accounts: AccountOperations(store: store, openFiles: AccountsNoOpenFiles()),
                                            claudeCodeSessions: ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }), workspace: FakeWorkspace())
        return AppModel(store: store, controller: controller, relay: f.relay, locator: locator)
    }
    func testRelayCatalogFailureStaysDismissedUntilRecovery() throws {
        let f = try RelayFixture(), model = noticeModel(f)
        let original = try Data(contentsOf: f.files.paths.catalog)
        try Data("损坏".utf8).write(to: f.files.paths.catalog)
        f.relay.check()
        XCTAssertNotNil(f.relay.notice)
        let notice = try XCTUnwrap(f.relay.notice)
        model.dismissNotice(notice)
        f.relay.check()
        XCTAssertFalse(model.notices.contains(notice))
        try original.write(to: f.files.paths.catalog)
        f.relay.check()
        try Data("损坏".utf8).write(to: f.files.paths.catalog)
        f.relay.check()
        XCTAssertNotNil(f.relay.notice)
        XCTAssertTrue(model.notices.contains(notice))
    }

    func testPersistentRelaySettingFailureDoesNotRepublishAfterDismissal() async throws {
        let f = try RelayFixture()
        f.system.failSetting = true
        f.relay.check()
        await f.relay.settle()
        XCTAssertNotNil(f.relay.notice)
        let model = noticeModel(f), notice = try XCTUnwrap(f.relay.notice)
        model.dismissNotice(notice)
        f.relay.check()
        await f.relay.settle()
        XCTAssertFalse(model.notices.contains(notice))
    }

    func testSettledLinkRelayDoesNotPublishForIdenticalChecks() async throws {
        let f = try RelayFixture()
        f.relay.check()
        await f.relay.settle()
        var updates = 0
        let observation = f.relay.objectWillChange.sink { updates += 1 }
        f.relay.check()
        await f.relay.settle()
        XCTAssertEqual(updates, 0)
        withExtendedLifetime(observation) {}
    }

    func testDevelopmentOverrideNeverRestoresSelfHandler() async throws {
        let f = try RelayFixture(disabled: true)
        f.system.handler = f.own
        f.relay.check()
        await f.relay.settle()
        await f.relay.prepareForTermination()
        XCTAssertTrue(f.system.setCalls.isEmpty)
        XCTAssertEqual(f.system.handler, f.own)
    }

    func testLinkGoesToAnUnlistedFrontmostClaude() async throws {
        let f = try RelayFixture()
        let process = f.process(pid: 902, data: URL(fileURLWithPath: "/unlisted"))
        f.system.processList = [process]
        f.system.frontmost = process.identity
        try await f.relay.handle(URL(string: "claude://test")!)
        XCTAssertEqual(f.system.sent, [process.identity])
        XCTAssertTrue(f.system.opened.isEmpty)
    }

    func testLinkGoesToTheOnlyClaudeButAmbiguousWindowsAreRefused() async throws {
        let f = try RelayFixture()
        let first = f.process(pid: 903, data: nil), second = f.process(pid: 904, data: nil)
        f.system.processList = [first]
        try await f.relay.handle(URL(string: "claude://test")!)
        XCTAssertEqual(f.system.sent, [first.identity])
        f.system.processList.append(second)
        do { try await f.relay.handle(URL(string: "claude://test")!); XCTFail("多个窗口时不能猜测目标") }
        catch { XCTAssertTrue(error.localizedDescription.contains("窗口")) }
        XCTAssertTrue(f.system.opened.isEmpty)
        XCTAssertEqual(f.system.sent, [first.identity])
    }

    func testReleasedRelayCannotWriteAfterFixtureCleanup() async throws {
        var f: Fixture? = try Fixture()
        let root = f!.root, store = f!.store, system = FakeRelaySystem()
        let official = ClientApplication(url: root.appendingPathComponent("Claude.app"), bundleIdentifier: "test.claude")
        system.handler = official
        var resume: CheckedContinuation<Void, Never>?
        var relay: LinkRelay? = LinkRelay(store: store, own: ClientApplication(url: root.appendingPathComponent("Manager.app"), bundleIdentifier: "test.manager"), official: official, system: system,
                                         sleep: { _ in await withCheckedContinuation { resume = $0 } })
        relay!.applicationDidStart()
        for _ in 0..<100 where resume == nil { await Task.yield() }
        XCTAssertNotNil(resume)
        weak var released = relay
        relay = nil; f = nil
        XCTAssertNil(released)
        released = nil
        resume?.resume(); resume = nil
        for _ in 0..<100 { await Task.yield() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}

extension LinkRelay {
    func settle() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while isSettingHandler && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(isSettingHandler, "登录链接处理程序的操作没有完成")
    }
}

extension LinkRelayTests {
    func testPausedRelayReturnsHandlerButDoesNotTakeOverOrForwardToAnInstance() async throws {
        let f = try RelayFixture()
        f.system.handler = f.own; f.relay.isPaused = true
        f.relay.check(); await f.drain()
        XCTAssertEqual(f.system.handler, f.official)
        f.system.processList = [ApplicationProcess(pid: 100, startedAt: Date(timeIntervalSince1970: 100), bundleIdentifier: f.official.bundleIdentifier, bundleURL: f.official.url)]
        do { try await f.relay.handle(URL(string: "claude://login")!); XCTFail("暂停时不能转交") } catch {}
        XCTAssertTrue(f.system.sent.isEmpty)
        f.relay.check(); await f.drain()
        XCTAssertEqual(f.system.handler, f.official)
        f.system.handler = f.own
        await f.relay.prepareForTermination()
        XCTAssertEqual(f.system.handler, f.official)
    }
    func testPausedRelayWithoutClaudeInstancesOpensTheOfficialApplication() async throws {
        let f = try RelayFixture(); f.relay.isPaused = true
        try await f.relay.handle(URL(string: "claude://login")!)
        XCTAssertEqual(f.system.opened, [f.official])
        XCTAssertTrue(f.system.sent.isEmpty)
    }
}

extension LinkRelayTests {
    func testDeliveredLinksSwitchToTheTargetWindow() async throws {
        let f = try RelayFixture(), url = URL(string: "claude://login/callback?code=synthetic")!
        let target = f.process(pid: 731, data: nil)
        f.system.processList = [target]
        try await f.relay.handle(url)
        XCTAssertEqual(f.system.sent, [target.identity])
        XCTAssertEqual(f.system.activated, [target.identity])
        f.system.failDelivery = true
        do { try await f.relay.handle(url); XCTFail("发送失败要报告") } catch {}
        XCTAssertEqual(f.system.activated, [target.identity])
        f.system.processList = []
        try await f.relay.handle(url)
        XCTAssertEqual(f.system.opened, [f.official])
        XCTAssertEqual(f.system.activated, [target.identity])
    }
}
