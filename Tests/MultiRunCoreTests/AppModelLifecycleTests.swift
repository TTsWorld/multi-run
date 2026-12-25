import AppKit
import Combine
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class AppModelLifecycleTests: XCTestCase {
    func testAccountWrappersRestoreCountersAndNotifyUpdaterAfterSuccessAndFailure() async throws {
        let f = try AppModelFixture(), model = f.model
        var completed = 0
        model.updater.relaunchContext = { [weak model] in
            XCTAssertEqual(model?.accountOperations, 0)
            completed += 1
            return UpdateRelaunchContext(interfaceInUse: true, signingIn: false)
        }
        defer { model.updater.relaunchContext = nil }
        let value = try await model.accountOperation { XCTAssertEqual(model.accountOperations, 1); return 42 }
        XCTAssertEqual(value, 42); XCTAssertEqual(model.accountOperations, 0)
        do {
            try await model.accountOperation { () async throws -> Void in
                XCTAssertEqual(model.accountOperations, 1)
                throw MultiRunError("同步入口失败")
            }
            XCTFail("应抛出操作错误")
        } catch { XCTAssertEqual(error.localizedDescription, "同步入口失败") }
        model.accountTask { XCTAssertEqual(model.accountOperations, 1); throw MultiRunError("任务入口失败") }
        XCTAssertEqual(model.accountOperations, 1)
        try await waitForAccountOperations(model)
        XCTAssertTrue(model.notices.contains("任务入口失败"))
        XCTAssertEqual(completed, 3)
    }
    private func model(_ f: AppModelFixture, updater: Updater? = nil, relay: LinkRelay? = nil) -> AppModel {
        let recorder = SystemCallRecorder(file: f.files.paths.systemCalls)
        let result = AppModel(store: f.store, controller: f.controller, relay: relay, locator: f.locator, accountLaunchers: f.launchers,
                              dialogs: RecordingDialogs(recorder: recorder), updater: updater)
        result.updatePrompt = RecordingUpdatePresentation(recorder: recorder)
        return result
    }
    func testUserQuitBlocksRelaunchBeforePanelClosesAndFinishesOfflineUpdateWithClientQuit() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), p = try f.profile()
        let client = f.running(p); f.workspace.removeOnTerminate = true
        try f.model.settingsStore.update { $0.quitClientsOnExit = true }
        let model = model(f, updater: r.updater)
        model.start(); model.setPanelOpen(true)
        var restarted = false, closed = false
        model.onTerminateForUpdate = { restarted = true }
        _ = await r.updater.install(r.release)
        model.onClosePanel = {
            closed = true; XCTAssertTrue(model.terminating)
            model.setPanelOpen(false)
        }
        model.quitApplication { XCTAssertTrue(closed); return true }
        XCTAssertFalse(restarted)
        await model.prepareForTermination()
        XCTAssertEqual(try r.version(at: r.current), "2.0.0")
        XCTAssertEqual(try PreparedUpdate.load(support: r.support)?.restart, false)
        XCTAssertTrue(f.workspace.terminations.contains(client.identity))
        XCTAssertFalse(try recordedEffects(r.fixture.root).contains { $0.name == "update.relaunch" })
        model.onClosePanel = nil
    }
    func testClosingPanelForNestedDialogsCannotCommitAnUpdate() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), model = model(f, updater: r.updater)
        model.start(); model.setPanelOpen(true)
        let dialogs = model.dialogs as! RecordingDialogs
        var restarted = false
        model.onTerminateForUpdate = { restarted = true }
        _ = await r.updater.install(r.release)
        model.onClosePanel = { model.setPanelOpen(false) }
        dialogs.inspect = { _ in
            XCTAssertFalse(restarted); XCTAssertEqual(model.updater.relaunchContext?().presentingDialog, true)
            XCTAssertEqual(try? r.version(at: r.current), "1.0.0")
            dialogs.inspect = { _ in
                model.updater.relaunchConditionsChanged()
                XCTAssertFalse(restarted); XCTAssertEqual(model.presentingDialogs, 2)
            }
            _ = model.present(NSAlert())
        }
        _ = model.present(NSAlert())
        await f.drain()
        XCTAssertTrue(restarted)
        dialogs.inspect = nil; model.onClosePanel = nil
        await model.prepareForTermination(isUpdateRestart: true)
    }
    func testOpeningAccountKeepsPendingUpdateBlockedUntilLaunchCompletes() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), p = try f.profile(), model = model(f, updater: r.updater)
        model.start(); model.setPanelOpen(true)
        var restarted = false; model.onTerminateForUpdate = { restarted = true }
        _ = await r.updater.install(r.release)
        f.workspace.delayLaunch = true
        model.open(p); model.setPanelOpen(false)
        let deadline = Date().addingTimeInterval(2)
        while f.workspace.gate == nil && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(f.workspace.gate); XCTAssertFalse(restarted)
        XCTAssertEqual(model.updater.relaunchContext?().accountOperation, true)
        f.workspace.gate?.resume(); f.workspace.gate = nil
        while model.accountOperations > 0 && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(restarted)
        await model.prepareForTermination(isUpdateRestart: true)
    }
    func testStartupDoesNotRestartServicesAfterExitBegins() async throws {
        let f = try AppModelFixture(), model = model(f)
        await model.prepareForTermination()
        model.start()
        XCTAssertFalse(model.ready)
        XCTAssertNil(f.workspace.onChange)
    }
    func testDockRestoresBeforeIndependentCleanup() async throws {
        let f = try AppModelFixture(), relay = try RelayFixture(), p = try f.profile()
        try f.model.settingsStore.update { $0.launcherApps = true; $0.quitClientsOnExit = true }
        let model = model(f, relay: relay.relay)
        model.start()
        f.workspace.removeOnTerminate = true
        let process = f.running(p); try f.controller.refresh()
        try f.launchers.addToDock(p)
        let app = try XCTUnwrap(f.launchers.applications[p.id])
        try f.launchers.dock.update(refresh: [app])
        XCTAssertFalse(f.dockSystem.entries!.contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true })
        relay.system.handler = relay.own
        await model.prepareForTermination()
        XCTAssertTrue(f.dockSystem.entries!.contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true })
        XCTAssertTrue(f.workspace.terminations.contains(process.identity))
        XCTAssertEqual(relay.system.handler, relay.official)
        let calls = try recordedEffects(f.files.root).map(\.name)
        XCTAssertLessThan(try XCTUnwrap(calls.lastIndex(of: "dock.write")), try XCTUnwrap(calls.firstIndex(of: "workspace.terminate")))
    }
    func testExitStopsWaitingForStalledClientCleanupAtTheDeadline() async throws {
        let f = try AppModelFixture(), p = try f.profile(), model = model(f)
        try f.model.settingsStore.update { $0.quitClientsOnExit = true }
        model.start()
        _ = f.running(p); try f.controller.refresh()
        // 时钟停在客户端刚启动的时刻，永远等不满 5 秒，退出请求发不出去。
        f.clock.value = Date(timeIntervalSince1970: 10); f.clock.step = 0
        let start = ContinuousClock.now
        await model.prepareForTermination(timeout: 0.05)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        f.clock.step = 10; await f.drain()
    }
    func testRepairedSettingsStartMonitoringAndPreserveAllUpdatePreferences() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig()
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let model = model(f, updater: r.updater)
        model.start()
        var good = AppSettings(); good.updateMode = .ask; good.skippedUpdateVersion = "9.9.9"
        good.nextUpdateCheck = r.clock.date.addingTimeInterval(999_999)
        try JSONEncoder().encode(good).write(to: f.files.paths.settings)
        r.clock.advance(10); model.refresh()
        XCTAssertEqual(r.updater.preferences, good.updatePreferences)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(r.updater.outcome, .available(r.release))
        XCTAssertEqual(try SettingsStore.read(paths: f.files.paths).skippedUpdateVersion, "9.9.9")
        await model.prepareForTermination()
    }
    func testSingleInstanceLockPrecedesUpdateRegistrationAndRecoveryFailureDoesNotAbortStartup() throws {
        let f = try AppModelFixture()
        var registered = false
        let held = try f.store.acquireManagerLock()
        XCTAssertThrowsError(try MultiRunMain.prepareStartup(store: f.store) { registered = true })
        XCTAssertFalse(registered)
        withExtendedLifetime(held) {}
    }
    func testUpdateRecoveryFailureReturnsLockAndVisibleNotice() throws {
        let f = try AppModelFixture()
        let (lock, notice) = try MultiRunMain.prepareStartup(store: f.store) { throw MultiRunError("合成恢复失败") }
        XCTAssertTrue(notice?.contains("合成恢复失败") == true)
        XCTAssertThrowsError(try f.store.acquireManagerLock())
        withExtendedLifetime(lock) {}
    }
}

extension AppModelLifecycleTests {
    func testConfirmedCopyBlocksRelaunchBeforeItsTaskStarts() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), source = try f.profile(.codex), model = model(f, updater: r.updater)
        model.start(); model.setPanelOpen(true)
        let dialogs = model.dialogs as! RecordingDialogs; dialogs.response = .alertFirstButtonReturn
        var terminated = false
        model.onTerminateForUpdate = {
            terminated = true
            XCTAssertTrue((try? f.store.load().contains { $0.name == source.name + " 副本" }) == true)
        }
        model.onClosePanel = { model.setPanelOpen(false) }
        defer { model.onTerminateForUpdate = nil; model.onClosePanel = nil }
        _ = await r.updater.install(r.release)
        model.confirmDuplicate(source)
        XCTAssertFalse(terminated)
        XCTAssertEqual(model.updater.relaunchContext?().accountOperation, true)
        let deadline = Date().addingTimeInterval(2)
        while !terminated && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(terminated)
        await model.prepareForTermination(isUpdateRestart: true)
    }
}

extension AppModelLifecycleTests {
    func testRejectedUserQuitRestoresReadinessAndAllowsControlAndSettingsAgain() async throws {
        let f = try AppModelFixture(), model = f.model
        model.start(); model.setPanelOpen(true)
        model.onClosePanel = { model.setPanelOpen(false) }
        defer { model.onClosePanel = nil }
        model.quitApplication { XCTAssertTrue(model.terminating); XCTAssertFalse(model.ready); return false }
        XCTAssertFalse(model.terminating); XCTAssertTrue(model.ready)
        XCTAssertTrue(model.updater.relaunchContext?().ready == true)
        let status = await model.handleControl(ManagerControlRequest(root: f.files.paths.support, command: .show))
        XCTAssertNil(status.error)
        model.updater.setMode(.off); await f.drain()
        XCTAssertEqual(try SettingsStore.read(paths: f.files.paths).updateMode, .off)
        await model.prepareForTermination()
    }
    func testStartingAndStoppingStatesBlockUpdateUntilTheySettle() async throws {
        for state in [InstanceState.starting, .stopping] {
            let f = try AppModelFixture(), r = try UpdateTestRig(), p = try f.profile(), model = model(f, updater: r.updater)
            model.start(); model.setPanelOpen(true)
            var terminated = false; model.onTerminateForUpdate = { terminated = true }
            _ = await r.updater.install(r.release)
            f.controller.states[p.id] = state
            XCTAssertEqual(model.updater.relaunchContext?().accountOperation, true)
            model.setPanelOpen(false)
            XCTAssertFalse(terminated)
            f.controller.states[p.id] = .stopped
            XCTAssertEqual(model.updater.relaunchContext?().accountOperation, false)
            model.updater.relaunchConditionsChanged()
            XCTAssertTrue(terminated)
            await model.prepareForTermination(isUpdateRestart: true)
        }
    }
}

extension AppModelLifecycleTests {
    func testRestartWaitsWhileTheInterfaceIsInUseAndRemembersAnOpenWindow() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), model = model(f, updater: r.updater)
        var window = (open: true, active: true)
        model.windowStatus = { window }
        var terminated = false
        model.onTerminateForUpdate = { terminated = true }
        model.start()
        _ = await r.updater.install(r.release)
        XCTAssertFalse(terminated)
        XCTAssertEqual(model.updater.relaunchContext?().interfaceInUse, true)
        window = (false, true)
        XCTAssertEqual(model.updater.relaunchContext?().ready, true)
        XCTAssertEqual(model.updater.relaunchContext?().windowOpen, false)
        window = (true, false)
        model.sheet = .imports
        XCTAssertEqual(model.updater.relaunchContext?().presentingDialog, true)
        model.updater.relaunchConditionsChanged()
        XCTAssertFalse(terminated)
        // 弹窗关掉、应用在后台时重新判断一次。
        model.sheet = nil
        let deadline = ContinuousClock.now + .seconds(2)
        while !terminated && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(terminated)
        let relaunch = try recordedEffects(r.fixture.root).first { $0.name == "update.relaunch" }
        XCTAssertEqual(relaunch?.arguments.last, "--show-window")
        await model.prepareForTermination(isUpdateRestart: true)
    }

    func testSettingsPageShowsTheResultInPlaceAndTheMenuAlwaysPrompts() async throws {
        for (version, inPage, prompts) in [("2.0.0", true, 0), ("2.0.0", false, 1), ("1.0.0", true, 1), ("1.0.0", false, 1)] {
            let f = try AppModelFixture(), r = try UpdateTestRig(version: version), model = model(f, updater: r.updater)
            model.checkForUpdates(inPage: inPage)
            XCTAssertTrue(model.checkingUpdate)
            let deadline = ContinuousClock.now + .seconds(2)
            while model.checkingUpdate && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertEqual(model.updateResult, version == "1.0.0" ? .available(r.release) : .upToDate(version), "\(version) \(inPage)")
            XCTAssertEqual(try recordedEffects(f.files.root).filter { $0.name == "update.prompt" }.count, prompts, "\(version) \(inPage)")
        }
    }
}

extension AppModelLifecycleTests {
    func testOpeningTheWindowFromThePanelShowsItBeforeAnUpdateCanRestart() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), model = model(f, updater: r.updater)
        var window = (open: false, active: false), events: [String] = []
        model.windowStatus = { window }
        model.onShowWindow = { events.append("show"); window.open = true }
        model.activationTimeout = .seconds(60)
        var terminated = false
        model.onTerminateForUpdate = { terminated = true }
        model.start(); model.setPanelOpen(true)
        _ = await r.updater.install(r.release)
        XCTAssertFalse(terminated)
        model.openWindow(closingPanel: { events.append("close"); model.setPanelOpen(false) })
        XCTAssertEqual(events, ["show", "close"])
        // 应用还没激活，也不能当成没人在用。
        XCTAssertFalse(terminated)
        XCTAssertEqual(model.updater.relaunchContext?().interfaceInUse, true)
        window.active = true
        model.activationEnded()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(terminated)
        window.active = false
        model.updater.relaunchConditionsChanged()
        XCTAssertTrue(terminated)
        XCTAssertEqual(try recordedEffects(r.fixture.root).first { $0.name == "update.relaunch" }?.arguments.last, "--show-window")
        await model.prepareForTermination(isUpdateRestart: true)
    }

    func testRefusedActivationOnlyDelaysTheRestartForAWhile() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(), model = model(f, updater: r.updater)
        model.windowStatus = { (true, false) }
        model.activationTimeout = .milliseconds(100)
        var terminated = false
        model.onTerminateForUpdate = { terminated = true }
        model.start()
        model.showWindow()
        _ = await r.updater.install(r.release)
        XCTAssertFalse(terminated)
        let deadline = ContinuousClock.now + .seconds(2)
        while !terminated && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(terminated)
        XCTAssertNil(model.activation)
        await model.prepareForTermination(isUpdateRestart: true)
    }
}
