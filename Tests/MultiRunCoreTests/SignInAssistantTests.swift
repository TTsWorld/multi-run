import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class SignInAssistantTests: XCTestCase {
    func testClaudeLoginPrioritizesChosenProcessReadsOnlyNewLogLinesAndCompletes() async throws {
        let f = try AppModelFixture(), p = try f.profile(), other = try f.profile(.claude, "另一个")
        let system = FakeRelaySystem()
        let official = f.locator.find(.claude)!
        let relay = LinkRelay(store: f.store, own: ClientApplication(url: f.files.root.appendingPathComponent("Manager.app"), bundleIdentifier: "test.manager"), official: official, system: system)
        let directory = try f.files.directory("user/Library/Logs/Claude"), file = directory.appendingPathComponent("main.log")
        try Data("[Auth] ASWebAuth completed\n".utf8).write(to: file)
        let chosen = f.running(p), front = f.running(other, pid: 1302)
        system.processList = [chosen, front]; system.frontmost = front.identity
        let assistant = SignInAssistant(controller: f.controller, store: f.store, relay: relay, now: { f.clock.value })
        try await assistant.start(p)
        XCTAssertTrue(assistant.isActive)
        assistant.poll(); XCTAssertTrue(assistant.isActive)
        try await relay.handle(URL(string: "claude://callback?code=synthetic-secret")!)
        XCTAssertEqual(system.sent, [chosen.identity])
        let handle = try FileHandle(forWritingTo: file); try handle.seekToEnd(); try handle.write(contentsOf: Data("[Auth] Using system browser\naccount active and logged in\n".utf8)); try handle.close()
        assistant.poll()
        XCTAssertFalse(assistant.isActive); XCTAssertTrue(assistant.notice?.contains("登录完成") == true); XCTAssertNil(relay.preferredTarget)
        XCTAssertEqual(f.workspace.terminations.count, 0)
    }
    func testCodexOccupiedPortDoesNotOpenAndLoginIsSerialAndTimesOut() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let ports = RecordingLoginPortSystem(recorder: SystemCallRecorder(file: f.files.paths.systemCalls), occupied: [1455])
        let assistant = SignInAssistant(controller: f.controller, store: f.store, relay: nil, port: LoginPort(system: ports), now: { f.clock.value })
        do { try await assistant.start(p); XCTFail("占用端口时不能启动") } catch { XCTAssertTrue(error.localizedDescription.contains("另一个 Codex")) }
        XCTAssertEqual(f.workspace.launches, 0)
        ports.occupied = []
        try await assistant.start(p)
        XCTAssertTrue(assistant.notice?.contains("一次只登录一个") == true)
        do { try await assistant.start(.system(.codex)); XCTFail("同一时间不能登录两个") } catch {}
        f.clock.value.addTimeInterval(600)
        assistant.poll()
        XCTAssertFalse(assistant.isActive); XCTAssertTrue(assistant.notice?.contains("10 分钟") == true)
        assistant.finish(); XCTAssertNil(assistant.notice)
    }
    func testFinishWhileWindowIsOpeningDoesNotRestoreLateLoginState() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.workspace.delayLaunch = true; f.clock.step = 0
        let assistant = SignInAssistant(controller: f.controller, store: f.store, relay: nil)
        let start = Task { try await assistant.start(p) }
        while f.workspace.gate == nil { await Task.yield() }
        assistant.finish()
        f.workspace.gate?.resume(); f.workspace.gate = nil
        try await start.value
        XCTAssertFalse(assistant.isActive); XCTAssertNil(assistant.notice)
    }
    func testClaudeCodeChecksAreThrottledDismissibleAndClearAfterFix() async throws {
        var candidates: [ClaudeCodeProcess] = [], home: String?, reads = 0
        let checker = ClaudeCodeSessions(processes: { candidates }, environment: { _ in reads += 1; return ClaudeCodeEnvironment(configDirectory: home) })
        let f = try AppModelFixture(sessions: checker), p = try f.profile()
        let own = f.store.ownDirectories(for: p)
        candidates = [ClaudeCodeProcess(pid: 4000, executable: own.data!.appendingPathComponent("claude-code/project/claude.app/Contents/MacOS/claude"))]
        _ = f.running(p)
        f.controller.startMonitoring(); defer { f.controller.stopMonitoring() }
        let first = try XCTUnwrap(f.model.notices.first { $0.contains("Claude Code 会话") })
        XCTAssertTrue(first.contains(own.home!.path))
        f.model.dismissNotice(first)
        _ = f.model.rename(p, to: "新名字")
        XCTAssertEqual(reads, 1); XCTAssertTrue(f.model.notices.isEmpty)
        f.clock.value.addTimeInterval(61); f.model.refresh()
        XCTAssertTrue(f.model.notices.isEmpty)
        home = own.home!.path; f.clock.value.addTimeInterval(61); f.model.refresh()
        XCTAssertTrue(f.model.notices.isEmpty)
        home = nil; f.clock.value.addTimeInterval(61); f.model.refresh()
        XCTAssertTrue(f.model.notices.contains { $0.contains("新名字") && $0.contains("Claude Code 会话") })
        f.workspace.applications.removeAll(); f.model.refresh()
        XCTAssertTrue(f.model.notices.isEmpty)
    }

    func testDismissingLoginNoticeEndsAssistantAndSuccessHasFeedback() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        let log = try f.files.directory("user/Library/Logs/Claude").appendingPathComponent("main.log")
        try Data().write(to: log)
        _ = f.running(p)
        try await f.model.signIn.start(p)
        f.model.dismissNotice(try XCTUnwrap(f.model.signIn.notice))
        XCTAssertFalse(f.model.signIn.isActive)
        f.model.signIn.finish()
        try await f.model.signIn.start(p)
        try Data("[Auth] ASWebAuth completed\n".utf8).write(to: log)
        f.model.signIn.poll()
        XCTAssertTrue(f.model.notices.contains { $0.contains("登录完成") })
    }
}

extension SignInAssistantTests {
    func testSuccessAndTimeoutNoticesClearOnTheNextUserOperation() async throws {
        let f = try AppModelFixture(), p = try f.profile(), clock = f.clock
        let assistant = SignInAssistant(controller: f.controller, store: f.store, relay: nil, now: { clock.value })
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers, signIn: assistant)
        let log = try f.files.directory("user/Library/Logs/Claude").appendingPathComponent("main.log")
        try Data().write(to: log)
        _ = f.running(p)
        try await assistant.start(p)
        try Data("[Auth] ASWebAuth completed\n".utf8).write(to: log)
        assistant.poll()
        XCTAssertTrue(model.notices.contains { $0.contains("登录完成") })
        XCTAssertTrue(model.rename(p, to: "下一次操作"))
        XCTAssertNil(assistant.notice); XCTAssertFalse(model.notices.contains { $0.contains("登录完成") })
        let current = try XCTUnwrap(f.store.load().first { $0.id == p.id })
        try await assistant.start(current)
        clock.value.addTimeInterval(600); assistant.poll()
        XCTAssertTrue(model.notices.contains { $0.contains("10 分钟") })
        model.edit(current) { $0.values.color = 4 }
        XCTAssertNil(assistant.notice); XCTAssertFalse(model.notices.contains { $0.contains("10 分钟") })
    }
}
