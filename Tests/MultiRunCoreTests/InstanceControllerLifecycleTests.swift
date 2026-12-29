import Combine
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class InstanceControllerLifecycleTests: XCTestCase {

    func testDefaultQuitAndQuitAllOnlyTargetRequestedClient() async throws {
        let f = try ControllerFixture()
        let defaultClaude = f.workspace.add(pid: 501, app: f.official, args: ["fake"])
        let own = f.workspace.add(pid: 502, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        let codex = f.workspace.add(pid: 503, app: f.official, args: ["fake"], bundle: ClientSpec(.codex).bundleIdentifier)
        f.workspace.removeOnTerminate = true
        let errors = await f.controller.quitAll(.claude)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(Set(f.workspace.terminations), [defaultClaude.identity, own.identity])
        XCTAssertTrue(f.workspace.isAlive(codex.identity))
        XCTAssertEqual(f.controller.state(for: .system(.claude)), .stopped)
    }

    func testQuitAndWaitReportsConfirmationWithoutForceTermination() async throws {
        let f = try ControllerFixture()
        _ = try await f.controller.open(f.profile)
        do { try await f.controller.quitAndWait(f.profile, timeout: 1); XCTFail("仍在运行时应失败") }
        catch { XCTAssertTrue(error.localizedDescription.contains("可能在等你确认")) }
        XCTAssertEqual(f.workspace.terminations.count, 1)
        f.workspace.removeOnTerminate = true
        f.workspace.applications.removeAll()
        try await f.controller.quitAndWait(f.profile)
    }

    func testOpenAllFollowsClientOrderAndSummarizesFailures() async throws {
        let f = try ControllerFixture()
        let second = try f.files.store.create(client: .claude, name: "第二个")
        try f.files.store.move(second, to: .position(1))
        var order: [UUID] = []
        let observer = f.controller.$states.sink { states in
            for p in [second, .system(.claude), f.profile] where states[p.id] == .starting && !order.contains(p.id) { order.append(p.id) }
        }
        let errors = await f.controller.openAll(.claude)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(order, [second.id, Profile.system(.claude).id, f.profile.id])
        XCTAssertEqual(f.workspace.launches, 3)
        withExtendedLifetime(observer) {}
        let failed = try ControllerFixture()
        failed.workspace.failLaunch = true
        let failures = await failed.controller.openAll(.claude)
        XCTAssertEqual(failures.count, 2)
        XCTAssertTrue(failures.joined().contains("默认")); XCTAssertTrue(failures.joined().contains("工作"))
        XCTAssertEqual(failed.controller.notice, failures.joined(separator: "\n"))
    }

    func testAutoOpenWaitsOneSecondIncludesDefaultsAndSkipsUpdateRestart() async throws {
        for restart in [false, true] {
            let f = try ControllerFixture()
            try f.files.store.apply(ProfileChanges(opensAtLaunch: true), to: .system(.claude))
            try f.files.store.apply(ProfileChanges(opensAtLaunch: true), to: f.profile)
            f.clock.step = 0
            f.controller.openAtLaunch(isRestart: restart)
            defer { f.controller.stopMonitoring() }
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 0)
            f.clock.value.addTimeInterval(1.1)
            f.clock.step = 0.01
            await f.drain()
            XCTAssertEqual(f.workspace.launches, restart ? 0 : 2)
        }
    }

    func testOpenAllAndAutoOpenWaitForDefaultCodexWindow() async throws {
        for atLaunch in [false, true] {
            let f = try ControllerFixture(client: .codex)
            let defaultProfile = Profile.system(.codex)
            try f.files.store.apply(ProfileChanges(opensAtLaunch: true), to: defaultProfile)
            try f.files.store.apply(ProfileChanges(opensAtLaunch: true), to: f.profile)
            f.clock.step = 0
            f.workspace.visibleWindowPIDs = []
            var allTask: Task<[String], Never>?
            if atLaunch {
                f.controller.openAtLaunch()
                f.clock.value.addTimeInterval(1)
            } else {
                allTask = Task { await f.controller.openAll(.codex) }
            }
            defer { f.controller.stopMonitoring(); allTask?.cancel() }
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 1)
            XCTAssertEqual(f.controller.state(for: defaultProfile), .running)
            XCTAssertEqual(f.controller.state(for: f.profile), .starting)
            f.workspace.visibleWindowPIDs = [101]
            await f.drain()
            XCTAssertEqual(f.workspace.launches, 2)
            XCTAssertEqual(f.controller.state(for: f.profile), .running)
            if let allTask {
                let errors = await allTask.value
                XCTAssertTrue(errors.isEmpty)
            }
        }
    }

    func testExitOptionSkipsDefaultDoesNotWaitForClientAndStopsWithinEightSeconds() async throws {
        let f = try ControllerFixture()
        _ = f.workspace.add(pid: 601, app: f.official, args: ["fake"])
        let own = f.workspace.add(pid: 602, started: f.clock.value.timeIntervalSince1970 - 1, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        try f.controller.refresh()
        await f.controller.prepareForTermination(quitClients: false)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        await f.controller.prepareForTermination(quitClients: true, isUpdateRestart: true)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        // 时间由测试推进，两个等待循环怎样交替都不影响结果。
        let start = f.clock.value
        f.clock.step = 0
        var finished = false
        Task { await f.controller.prepareForTermination(quitClients: true); finished = true }
        await wait { !f.controller.quitRequests.isEmpty }
        f.clock.value = start.addingTimeInterval(3.9)
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        // 进程启动满 5 秒时发出退出请求；客户端还活着，也不用等到 8 秒。
        f.clock.value = start.addingTimeInterval(4)
        await wait { finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(f.workspace.terminations, [own.identity])
        XCTAssertTrue(f.workspace.isAlive(own.identity))
    }

    func testOfficialClientUpdateReopensOnlyAffectedProfileAndKeepsDefaultWindow() async throws {
        let f = try ControllerFixture()
        f.clock.step = 0.01
        _ = f.workspace.add(pid: 701, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        var info = try XCTUnwrap(ClientLocator.info(f.official))
        info["CFBundleShortVersionString"] = "2.0"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: f.official.appendingPathComponent("Contents/Info.plist"))
        f.workspace.applications.removeAll()
        try f.controller.refresh()
        f.clock.value.addTimeInterval(1)
        let defaultApp = f.workspace.add(pid: 702, started: f.clock.value.timeIntervalSince1970, app: f.official, args: ["fake"])
        try f.controller.refresh()
        XCTAssertEqual(f.workspace.launches, 0)
        f.clock.value.addTimeInterval(3.1)
        try f.controller.refresh()
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertTrue(f.workspace.isAlive(defaultApp.identity))
        XCTAssertTrue(f.controller.notice?.contains("更新了，已重新打开：工作") == true)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    func testBackgroundExternalLaunchClearsResolvedStartupFailure() async throws {
        let f = try ControllerFixture(), model = lifecycleModel(f)
        f.workspace.failLaunch = true
        model.open(f.profile); await f.drain()
        XCTAssertEqual(model.notices.count, 1)
        _ = f.workspace.add(pid: 880, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        model.refresh()
        XCTAssertTrue(model.notices.isEmpty)
    }

    func testExplicitQuitIsNotReopenedWhenAnOfficialUpdateFollows() async throws {
        let f = try ControllerFixture()
        _ = f.workspace.add(pid: 881, app: f.official, args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        f.workspace.removeOnTerminate = true
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        try await f.controller.quit(f.profile)
        var info = try XCTUnwrap(ClientLocator.info(f.official))
        info["CFBundleShortVersionString"] = "2.0"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: f.official.appendingPathComponent("Contents/Info.plist"))
        try f.controller.refresh()
        f.clock.value.addTimeInterval(1)
        _ = f.workspace.add(pid: 882, started: f.clock.value.timeIntervalSince1970, app: f.official, args: ["fake"])
        try f.controller.refresh()
        f.clock.value.addTimeInterval(4)
        try f.controller.refresh(); await f.drain()
        XCTAssertEqual(f.workspace.launches, 0)
        XCTAssertEqual(f.controller.state(for: f.profile), .stopped)
    }

    func testExitDeadlineCancelsQuitThatCannotBecomeReadyWithinEightSeconds() async throws {
        let f = try ControllerFixture()
        // 这个合成进程 35 秒后才能退出，远在总时限之后。
        _ = f.workspace.add(pid: 905, started: f.clock.value.timeIntervalSince1970 + 30, app: f.official,
                            args: ["fake", "--user-data-dir=" + f.files.store.directories(for: f.profile).data!.path])
        let start = f.clock.value
        f.clock.step = 0
        var finished = false
        Task { await f.controller.prepareForTermination(quitClients: true); finished = true }
        await wait { !f.controller.quitRequests.isEmpty }
        f.clock.value = start.addingTimeInterval(7.9)
        await f.drain()
        XCTAssertFalse(finished)
        f.clock.value = start.addingTimeInterval(8)
        await wait { finished }
        XCTAssertTrue(finished)
        // 超时后退出请求已经取消，进程就绪了也不会再发出去。
        f.clock.value = start.addingTimeInterval(40)
        await wait { f.controller.quitRequests.isEmpty }
        XCTAssertTrue(f.controller.quitRequests.isEmpty)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    // 只用来等另一个任务走到某一步；条件一直不成立时由调用处的断言报告。
    private func wait(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() && ContinuousClock.now < deadline { await Task.yield() }
    }
}
