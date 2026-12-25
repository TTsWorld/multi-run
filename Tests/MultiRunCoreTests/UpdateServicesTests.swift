import CryptoKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class UpdateServicesTests: XCTestCase {
    func testUpdateTerminationAllowsMainActorCleanupDuringNestedRunLoop() async throws {
        let f = try AppModelFixture(), requested = expectation(description: "退出动作完成")
        let request = Task { @MainActor in
            f.model.requestUpdateTermination {
                var cleaned = false
                Task { @MainActor in cleaned = true }
                let deadline = Date().addingTimeInterval(0.5)
                while !cleaned && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
                XCTAssertTrue(cleaned, "terminateLater 的嵌套 run loop 必须能执行准备退出的主线程任务")
                requested.fulfill()
                return true
            }
        }
        _ = await request.value
        await fulfillment(of: [requested], timeout: 2)
    }
    func testCancelledUpdateTerminationSignalsWatcherAndAcceptedExitDoesNot() async throws {
        for accepted in [false, true] {
            let f = try AppModelFixture(), r = try UpdateTestRig()
            let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator,
                                 accountLaunchers: f.launchers, updater: r.updater)
            model.updatePrompt = RecordingUpdatePresentation(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
            model.start()
            var requests = 0
            model.onTerminateForUpdate = { [weak model] in
                guard let model else { return XCTFail("更新退出前应用模型必须存在") }
                requests += 1
                model.requestUpdateTermination { accepted }
            }
            _ = await r.updater.install(r.release)
            await f.drain()
            try await Task.sleep(nanoseconds: 20_000_000)
            XCTAssertEqual(requests, 1)
            let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
            XCTAssertEqual(r.fixture.fm.fileExists(atPath: update.cancellation.path), !accepted)
            await model.prepareForTermination(isUpdateRestart: accepted)
        }
    }
    func testRealIsolatedUpdatesRequireValidOverridesAndPhysicalTargetInsideRoot() throws {
        let f = try Fixture(), target = try f.app("MultiRun", version: "1.0.0", bundle: "dev.multirun.app")
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let valid = ["MULTIRUN_HOME": f.root.path, "MULTIRUN_UPDATE_FEED": "http://127.0.0.1:8123/latest", "MULTIRUN_UPDATE_KEY": key]
        for scenario in ["valid", "missing-key", "bad-key", "missing-feed", "outside", "symlink"] {
            var environment = valid, app = target
            switch scenario {
            case "missing-key": environment["MULTIRUN_UPDATE_KEY"] = nil
            case "bad-key": environment["MULTIRUN_UPDATE_KEY"] = "bad"
            case "missing-feed": environment["MULTIRUN_UPDATE_FEED"] = nil
            case "outside": app = URL(fileURLWithPath: "/Applications/MultiRun.app")
            case "symlink":
                let link = f.root.appendingPathComponent("outside")
                try f.fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/Applications"))
                app = link.appendingPathComponent("MultiRun.app")
            default: break
            }
            let options = DevelopmentOptions(environment: environment, publicKey: "", applicationURL: app)
            let services = UpdateServices(paths: f.paths, options: options)
            XCTAssertEqual(options.realUpdateTesting, scenario == "valid")
            XCTAssertEqual(services.packages.loader is SystemUpdateLoader, scenario == "valid")
            XCTAssertEqual(services.packages.installer is SystemUpdateInstaller, scenario == "valid")
            XCTAssertEqual(services.relauncher is SystemUpdateRelauncher, scenario == "valid")
        }
        var environment = valid
        let captured = LaunchEnvironment.prepareProcess(environment: { environment }, unset: { environment[$0] = nil })
        XCTAssertEqual(captured.updateEnvironment, valid)
        XCTAssertNil(environment["MULTIRUN_UPDATE_KEY"])
        XCTAssertNil(environment["MULTIRUN_UPDATE_FEED"])
        XCTAssertFalse(f.fm.fileExists(atPath: f.paths.systemCalls.path))
    }
    func testLaunchRegistersEarlyAndConfirmsOnlyAfterServicesAreReady() async throws {
        let r = try UpdateTestRig(), f = try AppModelFixture()
        let update = try await r.packages.prepare(r.release, at: r.current, support: r.support)
        try r.packages.commit(update, support: r.support)
        let process = try XCTUnwrap(ProcessInspector.identity(pid: getpid()))
        try Data(PreparedUpdate.record(process).utf8).write(to: update.watcher)
        let options = DevelopmentOptions(environment: ["MULTIRUN_HOME": r.fixture.root.path], publicKey: "", applicationURL: r.current)
        let services = UpdateServices(paths: r.fixture.paths, options: options)
        try services.beginLaunch(process: process)
        XCTAssertTrue(r.fixture.fm.fileExists(atPath: update.launching.path))
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers,
                             updates: services)
        await f.drain()
        XCTAssertFalse(model.ready)
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
        model.start()
        await model.launchConfirmation?.value
        XCTAssertTrue(model.ready)
        XCTAssertEqual(try String(contentsOf: update.confirmation, encoding: .utf8), update.token.uuidString)
        await model.prepareForTermination()
    }
    func testModeSkipAndCheckRecordsPersistAndPanelOrLoginEndImmediatelyRechecksRelaunch() async throws {
        for blockedBy in ["panel", "login"] {
            let f = try AppModelFixture(), r = try UpdateTestRig()
            let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers,
                                 updater: r.updater)
            model.updatePrompt = RecordingUpdatePresentation(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
            model.start()
            model.settingsChanged { $0.updateMode = .automatic }
            XCTAssertEqual(r.updater.preferences.mode, .automatic)
            _ = await r.updater.check(manual: true)
            await f.drain()
            XCTAssertNotNil(try SettingsStore.read(paths: f.files.paths).lastUpdateCheck)
            r.updater.skip(r.release)
            await f.drain()
            XCTAssertEqual(try SettingsStore.read(paths: f.files.paths).skippedUpdateVersion, r.release.version)
            if blockedBy == "panel" { model.setPanelOpen(true) }
            else {
                let p = try f.profile(.codex); _ = f.running(p)
                try await model.signIn.start(p)
            }
            var terminated = false
            model.onTerminateForUpdate = { terminated = true }
            _ = await r.updater.install(r.release)
            XCTAssertFalse(terminated, blockedBy)
            if blockedBy == "panel" { model.setPanelOpen(false) }
            else { model.signIn.finish() }
            await f.drain()
            XCTAssertTrue(terminated, blockedBy)
            XCTAssertEqual(try recordedEffects(r.fixture.root).filter { $0.name == "update.relaunch" }.count, 1)
            await model.prepareForTermination(isUpdateRestart: true)
        }
    }
    func testCLIUpdateCheckWithoutKeyFailsLocallyWithOrWithoutRunningManager() async throws {
        let f = try AppModelFixture(), target = try f.files.app("Manager", version: "1.0.0", bundle: "dev.multirun.app")
        var output: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: ["MULTIRUN_HOME": f.files.root.path], output: { output.append($0) }, target: target)
        do { try await cli.run(["update", "--check"]); XCTFail("没有公钥必须失败") }
        catch { XCTAssertTrue(error.localizedDescription.contains("公钥")) }
        XCTAssertTrue(output.isEmpty)
        XCTAssertFalse(try recordedEffects(f.files.root).contains { $0.name.hasPrefix("update.download") })
        let manager = try f.store.acquireManagerLock(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
        let stop = bus.observeRequests(root: f.files.paths.support) { request in XCTFail("--check 不能转发"); return ManagerControlReply(request: request, result: "已受理") }; defer { stop() }
        try Data("损坏".utf8).write(to: f.files.paths.settings)
        let local = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { output.append($0) }, notifications: bus, target: target)
        do { try await local.run(["update", "--check"]); XCTFail("没有公钥必须失败") }
        catch { XCTAssertTrue(error.localizedDescription.contains("公钥")) }
        XCTAssertTrue(output.isEmpty)
        withExtendedLifetime(manager) {}
    }
}

extension UpdateServicesTests {
    func testBusyUpdateLockDoesNotPreventLaunchRegistrationAndConfirmationWaits() async throws {
        let r = try UpdateTestRig()
        let update = try await r.packages.prepare(r.release, at: r.current, support: r.support)
        try r.packages.commit(update, support: r.support)
        let process = try XCTUnwrap(ProcessInspector.identity(pid: getpid()))
        try Data(PreparedUpdate.record(process).utf8).write(to: update.watcher)
        let services = UpdateServices(paths: r.fixture.paths, options: DevelopmentOptions(environment: ["MULTIRUN_HOME": r.fixture.root.path], applicationURL: r.current))
        var lock: FileLock? = try FileLock(url: r.fixture.paths.updateLock)
        try services.beginLaunch(process: process)
        XCTAssertTrue(r.fixture.fm.fileExists(atPath: update.launching.path))
        var completed = false
        let confirmation = Task { try await services.confirmLaunch(); completed = true }
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertFalse(completed); XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
        lock = nil; withExtendedLifetime(lock) {}
        try await confirmation.value
        XCTAssertTrue(completed)
    }
}

extension UpdateServicesTests {
    func testAuthorizedIsolatedRelaunchKeepsCapturedRootFeedKeyAndFakeClients() throws {
        let f = try Fixture(), target = try f.app("MultiRun", version: "1.0.0", bundle: "dev.multirun.app")
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let expected = ["MULTIRUN_HOME": f.root.path, "MULTIRUN_UPDATE_FEED": "http://127.0.0.1:8123/latest", "MULTIRUN_UPDATE_KEY": key,
                        "MULTIRUN_CLAUDE_APP": f.root.appendingPathComponent("Fake ' $\n.app").path]
        var environment = expected; environment["OPENAI_API_KEY"] = "never-capture"
        let services = UpdateServices(paths: f.paths, options: DevelopmentOptions(environment: environment, applicationURL: target))
        let relauncher = try XCTUnwrap(services.relauncher as? SystemUpdateRelauncher)
        XCTAssertEqual(relauncher.relaunchEnvironment, expected)
    }
    func testRelaunchAndRollbackScriptsPassUpdateFlagAndIsolationWithoutExecutingOpen() async throws {
        for confirms in [true, false] {
            let r = try UpdateTestRig(), plan = try await r.packages.prepare(r.release, at: r.current, support: r.support)
            try r.packages.commit(plan, support: r.support)
            let bin = try r.fixture.directory("stub-commands"), log = r.fixture.root.appendingPathComponent("open-arguments")
            let expected = ["MULTIRUN_HOME": r.fixture.root.path, "MULTIRUN_UPDATE_KEY": "public ' $HOME\nkey", "MULTIRUN_UPDATE_FEED": "http://127.0.0.1:1/latest"]
            try writeExecutable(bin.appendingPathComponent("open"), "printf '%s\\0' \"$#\" \"$@\" >> " + SystemCommands.quote(log.path) + "\n" + (confirms ? "printf '%s' " + SystemCommands.quote(plan.token.uuidString) + " > " + SystemCommands.quote(plan.confirmation.path) : ":"))
            try writeExecutable(bin.appendingPathComponent("sleep"), ":")
            let script = plan.folder.appendingPathComponent("test-relaunch.sh")
            try Data(SystemUpdateRelauncher.script(plan, support: r.support, parentPID: 0, commands: bin, confirmationSeconds: 0, relaunchEnvironment: expected).utf8).write(to: script)
            let result = try runTestScript(script)
            XCTAssertEqual(result.0, 0, result.1)
            let args = try String(contentsOf: log, encoding: .utf8).split(separator: "\0").map(String.init)
            let launch = ["-g", "-n", r.current.path] + expected.keys.sorted().flatMap { ["--env", $0 + "=" + expected[$0]!] } + ["--args", "--update-restart"]
            let record = [String(launch.count)] + launch
            XCTAssertEqual(args, confirms ? record : record + record)
            let shown = SystemUpdateRelauncher.script(plan, support: r.support, parentPID: 0, relaunchEnvironment: expected, showWindow: true)
            XCTAssertTrue(shown.contains("--args --update-restart --show-window"))
        }
    }
}
