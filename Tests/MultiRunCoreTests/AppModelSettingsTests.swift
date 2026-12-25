import Combine
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class AppModelSettingsTests: XCTestCase {
    private func coldModel(_ f: AppModelFixture, system: FakeRelaySystem) -> AppModel {
        let official = f.locator.find(.claude)!
        system.handler = official
        system.recorder = SystemCallRecorder(file: f.files.paths.systemCalls)
        let relay = LinkRelay(store: f.store, own: ClientApplication(url: f.files.root.appendingPathComponent("Manager.app"), bundleIdentifier: "test.manager"),
                              official: official, system: system)
        return AppModel(store: f.store, controller: f.controller, relay: relay, locator: f.locator, accountLaunchers: f.launchers,
                        dialogs: RecordingDialogs(recorder: SystemCallRecorder(file: f.files.paths.systemCalls)))
    }
    func testRepairingColdUnreadableSettingsKeepsLaunchersAndDockThroughPanelRefresh() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.setLauncherApps(true)
        f.model.toggleDock(p)
        f.model.settingsChanged { $0.loginInOwnWindow = false }
        let saved = try Data(contentsOf: f.files.paths.settings)
        let app = try XCTUnwrap(f.launchers.applications[p.id]), original = try tree(app)
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let system = FakeRelaySystem(), model = coldModel(f, system: system)
        model.start()
        XCTAssertTrue(system.setCalls.isEmpty)
        try saved.write(to: f.files.paths.settings)
        model.refresh()
        model.synchronizeLaunchers(userInitiated: false)
        await model.relay!.settle()
        XCTAssertTrue(model.settings.launcherApps)
        XCTAssertFalse(model.settings.loginInOwnWindow)
        XCTAssertEqual(try tree(app), original)
        XCTAssertTrue(f.dockSystem.entries!.contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true })
        XCTAssertTrue(system.setCalls.isEmpty)
        await model.prepareForTermination()
    }
    func testColdUnreadableSettingsStillReadProfilesTrackProcessesAndHandleOpenLinks() async throws {
        let f = try AppModelFixture(), managed = try f.profile()
        let imported = try f.store.importProfile(client: .claude, name: "导入", data: f.files.directory("external"))
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let system = FakeRelaySystem(), model = coldModel(f, system: system)
        model.start()
        XCTAssertTrue(model.profiles.contains { $0.id == managed.id })
        XCTAssertTrue(model.profiles.contains { $0.id == imported.id })
        let process = f.running(managed)
        f.workspace.notifyChange()
        XCTAssertEqual(model.state(managed), .running)
        model.handle(URL(string: "multirun://open?profile=" + managed.id.uuidString)!)
        await f.drain()
        XCTAssertEqual(f.workspace.activations.last, process.identity)
        f.workspace.applications.removeAll(); f.workspace.notifyChange()
        XCTAssertEqual(model.state(managed), .stopped)
        XCTAssertTrue(system.setCalls.isEmpty)
        await model.prepareForTermination()
    }
    func testCatalogOperationsCannotActivateRelayWithoutValidSettings() async throws {
        let f = try AppModelFixture(), removed = try f.profile(.claude, "移除"), deleted = try f.profile(.claude, "删除")
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let system = FakeRelaySystem(), model = coldModel(f, system: system)
        model.start()
        try model.createProfile(.claude, name: "新建")
        await model.remove(removed); await model.delete(deleted)
        let data = try f.files.directory("external-import")
        model.importCandidate(ImportCandidate(client: .claude, name: "导入", data: data, home: nil, source: .alias))
        await model.relay!.settle()
        XCTAssertTrue(system.setCalls.isEmpty)
        XCTAssertFalse(try f.store.load().contains { $0.id == deleted.id || $0.id == removed.id })
        XCTAssertTrue(try f.store.load().contains { $0.name == "导入" })
        let selected = try XCTUnwrap(f.store.load().first { $0.name == "新建" })
        let reply = await model.handleControl(ManagerControlRequest(root: f.files.paths.support, command: .login, arguments: [selected.id.uuidString]))
        XCTAssertTrue(reply.error?.contains("设置") == true)
        XCTAssertFalse(model.signIn.isActive)
        system.processList = [ApplicationProcess(pid: 999, startedAt: Date(timeIntervalSince1970: 1), bundleIdentifier: "test.claude", bundleURL: f.locator.find(.claude)!.url)]
        do { try await model.relay!.handle(URL(string: "claude://login/callback?token=synthetic")!); XCTFail("设置损坏时不转交登录链接") }
        catch { XCTAssertTrue(error.localizedDescription.contains("设置")) }
        XCTAssertTrue(system.sent.isEmpty); XCTAssertTrue(system.opened.isEmpty)
        await model.prepareForTermination()
    }
    func testIsolationUsesRealDialogsUntilATestExplicitlyInjectsThem() throws {
        let f = try AppModelFixture()
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers)
        XCTAssertTrue(model.dialogs is SystemDialogs)
        XCTAssertTrue(f.model.dialogs is RecordingDialogs)
    }
    func testDockReadFailureIsSilentWhenDisabledAndReportedOnlyOnceWhenEnabled() throws {
        let f = try AppModelFixture()
        _ = try f.profile()
        f.dockSystem.entries = nil
        f.model.refreshAccountCaches(); f.model.refresh()
        XCTAssertTrue(f.model.notices.isEmpty)
        f.model.settingsChanged { $0.launcherApps = true }
        XCTAssertEqual(f.model.notices.filter { $0.contains("程序坞") }.count, 1)
        f.model.dismissNotice(f.model.notices[0])
        for _ in 0..<3 { f.model.refresh(); f.model.synchronizeLaunchers(userInitiated: false) }
        XCTAssertTrue(f.model.notices.isEmpty)
        XCTAssertFalse(try recordedEffects(f.files.root).contains { $0.name == "dock.write" })
    }

    func testUnreadableSettingsRetainLastValidValuesAndDoNotDeleteLaunchers() throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.settingsChanged { $0.launcherApps = true; $0.loginInOwnWindow = false }
        let settings = f.model.settings, app = try XCTUnwrap(f.launchers.applications[p.id])
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        f.model.refresh()
        XCTAssertEqual(f.model.settings, settings)
        XCTAssertTrue(f.files.fm.fileExists(atPath: app.path))
        XCTAssertFalse(f.model.settingsStore.isWritable)
    }

    func testColdStartWithUnreadableSettingsDoesNotCorrectBareCopiesOrCleanLaunchers() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.toggleDock(p)
        let app = try XCTUnwrap(f.launchers.applications[p.id])
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers)
        _ = f.workspace.add(pid: 90, app: f.files.paths.runtimes.appendingPathComponent(p.id.uuidString + "/Claude.app"), args: ["fake"])
        f.workspace.removeOnTerminate = true
        model.start(); defer { f.controller.stopMonitoring() }
        await f.drain()
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertTrue(f.files.fm.fileExists(atPath: app.path))
    }

    func testLoginSettingImmediatelyReturnsAndRetakesHandler() async throws {
        let f = try ControllerFixture(), links = try RelayFixture()
        let relay = LinkRelay(store: f.files.store, own: links.own, official: links.official, system: links.system)
        let model = lifecycleModel(f, relay: relay)
        f.clock.step = 0
        model.start()
        defer { f.controller.stopMonitoring() }
        relay.check(); await relay.settle()
        XCTAssertEqual(links.system.handler, links.own)
        let before = try f.files.store.load()
        model.settingsChanged { $0.loginInOwnWindow = false }
        await relay.settle()
        XCTAssertEqual(links.system.handler, links.official)
        model.settingsChanged { $0.loginInOwnWindow = true }
        await relay.settle()
        XCTAssertEqual(links.system.handler, links.own)
        XCTAssertEqual(try f.files.store.load(), before)
    }
}

extension AppModelSettingsTests {
    func testColdUnreadableSettingsReturnOwnedClaudeHandlerDuringStartup() async throws {
        let f = try AppModelFixture(); _ = try f.profile()
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let system = FakeRelaySystem(), model = coldModel(f, system: system)
        system.handler = ClientApplication(url: f.files.root.appendingPathComponent("Manager.app"), bundleIdentifier: "test.manager")
        model.start()
        await f.drain(); await model.relay!.settle()
        XCTAssertTrue(model.relay!.isPaused)
        XCTAssertEqual(system.handler, f.locator.find(.claude))
        XCTAssertEqual(system.setCalls, [f.locator.find(.claude)!])
        await model.prepareForTermination()
    }
}
