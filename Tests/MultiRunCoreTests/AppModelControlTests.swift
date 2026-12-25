import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class AppModelControlTests: XCTestCase {
    func testManagerDispatchesRealAccountAndUpdateObjects() async throws {
        let f = try ControllerFixture()
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }))
        var shown = 0
        model.onShowWindow = { shown += 1 }
        let show = ManagerControlRequest(root: f.files.paths.support, command: .show)
        let reply = await model.handleControl(show)
        XCTAssertEqual(reply.id, show.id); XCTAssertNil(reply.error); XCTAssertEqual(shown, 1)
        model.start()
        let login = await model.handleControl(ManagerControlRequest(root: f.files.paths.support, command: .login, arguments: [f.profile.id.uuidString]))
        XCTAssertNil(login.error)
        XCTAssertTrue(model.signIn.isActive == true)
        let deadline = ContinuousClock.now + .seconds(2)
        while f.controller.state(for: f.profile) != .running, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(f.controller.state(for: f.profile), .running)
        model.signIn.finish()
        let updateResult = await model.handleControl(ManagerControlRequest(root: f.files.paths.support, command: .update))
        XCTAssertTrue(updateResult.error?.contains("公钥") == true)
        await model.prepareForTermination()
    }

    func testIgnoredLinkDoesNotDismissAnExistingUserNotice() throws {
        let f = try ControllerFixture()
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }))
        model.report("已有的提示")
        let before = model.notices
        XCTAssertEqual(before.count, 1)
        var opened = 0
        model.onShowWindow = { opened += 1 }
        model.onNotice = { opened += 1 }
        model.handle(URL(string: "multirun://quit")!)
        model.handle(URL(string: "unknown://show")!)
        XCTAssertEqual(model.notices, before)
        XCTAssertEqual(opened, 0)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    func testControlLoginRepliesBeforeSlowClientFinishesLaunching() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.workspace.delayLaunch = true; f.clock.step = 0
        var reply: ManagerControlReply?
        let task = Task { reply = await f.model.handleControl(ManagerControlRequest(root: f.files.paths.support, command: .login, arguments: [p.id.uuidString])) }
        await f.drain()
        XCTAssertNotNil(reply)
        XCTAssertTrue(reply?.result.contains("已受理") == true)
        f.workspace.gate?.resume(); f.workspace.gate = nil
        await task.value; await f.drain(); f.model.signIn.finish()
    }
}

extension AppModelControlTests {
    func testOpenLinkReadsFreshCatalogEvenBeforeStartupWithUnreadableSettings() async throws {
        let f = try AppModelFixture()
        let p = try f.store.create(client: .claude, name: "刚新增")
        XCTAssertFalse(f.controller.profiles.contains { $0.id == p.id })
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers)
        model.handle(URL(string: "multirun://open?profile=" + p.id.uuidString)!)
        for _ in 0..<2000 {
            if f.controller.state(for: p) == .running { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try await waitForAccountOperations(model)
        XCTAssertEqual(f.controller.state(for: p), .running)
        XCTAssertEqual(f.workspace.launches, 1)
        await model.prepareForTermination()
    }
}
