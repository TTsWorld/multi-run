import Combine
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class AppModelTests: XCTestCase {
    private func model(_ f: ControllerFixture, relay: LinkRelay? = nil) -> AppModel {
        AppModel(store: f.files.store, controller: f.controller, relay: relay,
                 locator: ClientLocator(options: DevelopmentOptions(environment: ["MULTIRUN_CLAUDE_APP": f.official.path]),
                                        home: f.files.root, applications: f.files.root, registered: { _ in nil }))
    }

    func testStartupFailureRequestsTheWindowAndShowsOneDismissibleNotice() async throws {
        let f = try ControllerFixture(), model = model(f)
        f.workspace.failLaunch = true
        var shown = 0
        model.onNotice = { shown += 1 }
        model.open(f.profile)
        try await waitForAccountOperations(model)
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(model.notices.count, 1)
        model.dismissNotice(try XCTUnwrap(model.notices.first))
        XCTAssertTrue(model.notices.isEmpty)
        model.refresh()
        XCTAssertTrue(model.notices.isEmpty)
        XCTAssertEqual(shown, 1)
    }

    func testRemovingSaysTheDataIsStillThereAndHowToGetItBack() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        var shown = 0
        f.model.onNotice = { shown += 1 }
        await f.model.remove(p)
        XCTAssertEqual(f.model.notices, ["已从列表移除“工作”，数据还留着。要找回，点 ⋯ → 从其他工具导入。"])
        XCTAssertEqual(shown, 1)
        // 没移除成功时不能说移除了。
        let running = try f.profile(.claude, "在用")
        _ = f.running(running); f.model.refresh()
        await f.model.remove(running)
        XCTAssertEqual(f.model.notices.count, 1)
        XCTAssertTrue(f.model.notices[0].contains("仍在运行"))
    }

    func testRejectedDeleteRequestsTheWindowWithoutChangingData() async throws {
        let f = try ControllerFixture(), model = model(f)
        _ = f.workspace.add(pid: 710, app: f.official,
                            args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        let root = f.files.store.managedRoot(for: f.profile), before = try tree(root)
        var shown = 0
        model.onNotice = { shown += 1 }
        await model.delete(f.profile)
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(model.notices.count, 1)
        XCTAssertEqual(try tree(root), before)
    }

    func testLinkNeedingUserChoiceRequestsTheWindowWithoutExposingLink() async throws {
        let f = try ControllerFixture(), links = try RelayFixture()
        links.system.processList = [links.process(pid: 711, data: nil), links.process(pid: 712, data: nil)]
        let model = model(f, relay: links.relay)
        var shown = 0
        model.onNotice = { shown += 1 }
        model.handle(URL(string: "claude://callback?code=private-test-value")!)
        await f.drain()
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(model.notices.count, 1)
        XCTAssertTrue(model.notices[0].contains("窗口"))
        XCTAssertFalse(model.notices[0].contains("private-test-value"))
    }

    func testPersistentCatalogFailureStaysDismissedAcrossRefreshes() throws {
        let f = try ControllerFixture(), model = model(f)
        let original = try Data(contentsOf: f.files.paths.catalog)
        try Data("损坏".utf8).write(to: f.files.paths.catalog)
        var shown = 0
        model.onNotice = { shown += 1 }
        model.refresh()
        XCTAssertEqual(model.notices.count, 1)
        let text = try XCTUnwrap(model.notices.first)
        model.dismissNotice(text)
        var updates = 0
        let observation = model.objectWillChange.sink { updates += 1 }
        model.refresh()
        model.refresh()
        XCTAssertTrue(model.notices.isEmpty)
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(shown, 0)
        try original.write(to: f.files.paths.catalog)
        model.refresh()
        try Data("再次损坏".utf8).write(to: f.files.paths.catalog)
        model.refresh()
        XCTAssertEqual(model.notices, [text])
        withExtendedLifetime(observation) {}
    }

    func testBackgroundRelayFailureDoesNotRequestTheWindow() async throws {
        let f = try ControllerFixture(), links = try RelayFixture(), model = model(f, relay: links.relay)
        var shown = 0
        model.onNotice = { shown += 1 }
        links.system.failSetting = true
        links.relay.check()
        await links.relay.settle()
        XCTAssertEqual(model.notices.count, 1)
        XCTAssertEqual(shown, 0)
        model.dismissNotice(try XCTUnwrap(model.notices.first))
        links.relay.check()
        await links.relay.settle()
        XCTAssertTrue(model.notices.isEmpty)
        XCTAssertEqual(shown, 0)
    }

    func testSuccessfulNewOperationClearsLocalOneShotFailure() async throws {
        let f = try ControllerFixture(), model = model(f)
        _ = f.workspace.add(pid: 820, app: f.official,
                            args: ["fake", "--user-data-dir=\(f.files.store.directories(for: f.profile).data!.path)"])
        await model.delete(f.profile)
        XCTAssertEqual(model.notices.count, 1)
        try model.createProfile(.claude, name: "新增")
        XCTAssertTrue(model.notices.isEmpty)
    }

    func testPersistentDismissedCatalogFailureDoesNotReopenOnAnotherOperation() async throws {
        let f = try ControllerFixture(), model = model(f)
        try Data("损坏".utf8).write(to: f.files.paths.catalog)
        model.refresh()
        model.dismissNotice(try XCTUnwrap(model.notices.first))
        var shown = 0
        model.onNotice = { shown += 1 }
        model.open(f.profile)
        await f.drain()
        XCTAssertTrue(model.notices.isEmpty)
        XCTAssertEqual(shown, 0)
    }

    func testDismissedRelayFailureReturnsAfterRecovery() async throws {
        let f = try ControllerFixture(), links = try RelayFixture(), model = model(f, relay: links.relay)
        links.system.failSetting = true
        links.relay.check()
        await links.relay.settle()
        let text = try XCTUnwrap(model.notices.first)
        model.dismissNotice(text)
        links.system.failSetting = false
        links.relay.check()
        await links.relay.settle()
        XCTAssertNil(links.relay.notice)
        links.system.handler = links.official
        links.system.failSetting = true
        links.relay.check()
        await links.relay.settle()
        XCTAssertEqual(model.notices, [text])
    }

    func testTerminalFailureKeepsPanelOpenAndSuccessClosesIt() async throws {
        for accepted in [false, true] {
            let f = try ControllerFixture()
            var opened: [URL] = []
            let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                                 locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }),
                                 openTerminalScript: { opened.append($0); return accepted })
            var closed = 0, shown = 0
            model.onNotice = { shown += 1 }
            model.terminal(f.profile, close: { closed += 1 })
            try await waitForAccountOperations(model)
            XCTAssertEqual(opened.count, 1)
            XCTAssertEqual(closed, accepted ? 1 : 0)
            XCTAssertEqual(shown, accepted ? 0 : 1)
            XCTAssertEqual(model.notices.count, accepted ? 0 : 1)
        }
    }

    func testRelayCatalogErrorDisappearsAutomaticallyAfterListRepair() async throws {
        let f = try ControllerFixture(), links = try RelayFixture()
        let relay = LinkRelay(store: f.files.store, own: links.own, official: links.official, system: links.system)
        let model = lifecycleModel(f, relay: relay)
        let original = try Data(contentsOf: f.files.paths.catalog)
        try Data("损坏".utf8).write(to: f.files.paths.catalog)
        relay.check(); model.refresh()
        XCTAssertEqual(model.notices.count, 1)
        try original.write(to: f.files.paths.catalog)
        model.refresh()
        await relay.settle()
        XCTAssertNil(relay.notice)
        XCTAssertTrue(model.notices.isEmpty)
    }

    func testDismissedCorrectionIssueStaysDismissedAcrossOperationsAndReturnsOnlyAfterRecovery() async throws {
        let f = try ControllerFixture(), model = lifecycleModel(f)
        let owner = f.files.store.managedRoot(for: f.profile).appendingPathComponent("owner.json")
        let original = try Data(contentsOf: owner)
        try Data("{}".utf8).write(to: owner)
        _ = f.bare()
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        let text = try XCTUnwrap(model.notices.first)
        model.dismissNotice(text)
        XCTAssertTrue(model.rename(f.profile, to: "改名"))
        XCTAssertTrue(model.notices.isEmpty)
        try f.controller.refresh()
        XCTAssertTrue(model.notices.isEmpty)
        f.workspace.removeOnTerminate = true
        try original.write(to: owner)
        model.refresh()
        await f.drain()
        XCTAssertTrue(model.notices.isEmpty)
        f.workspace.applications.removeAll()
        f.clock.value.addTimeInterval(21)
        try Data("{}".utf8).write(to: owner)
        _ = f.bare(pid: 999)
        model.refresh()
        XCTAssertEqual(model.notices, [text])
    }

    func testDeletingWhileBareCorrectionWaitsCancelsItWithoutAnUnrelatedError() async throws {
        let f = try ControllerFixture(), model = lifecycleModel(f)
        f.clock.step = 0
        _ = f.workspace.add(pid: 998, started: 100,
                            app: f.files.paths.runtimes.appendingPathComponent("\(f.profile.id.uuidString)/Claude 工作.app"), args: ["fake"])
        f.controller.startMonitoring()
        defer { f.controller.stopMonitoring() }
        await f.drain()
        await model.delete(f.profile)
        XCTAssertFalse(try f.files.store.load().contains { $0.id == f.profile.id })
        f.clock.value.addTimeInterval(5)
        await f.drain()
        XCTAssertTrue(model.notices.isEmpty)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.workspace.launches, 0)
    }
}
