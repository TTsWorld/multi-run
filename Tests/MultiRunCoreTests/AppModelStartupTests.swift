import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class AppModelStartupTests: XCTestCase {
    private func pendingLaunch() async throws -> (UpdateTestRig, AppModelFixture, AppModel, PreparedUpdate) {
        let r = try UpdateTestRig(), f = try AppModelFixture()
        let update = try await r.packages.prepare(r.release, at: r.current, support: r.support)
        try r.packages.commit(update, support: r.support)
        let process = try XCTUnwrap(ProcessInspector.identity(pid: getpid()))
        try Data(PreparedUpdate.record(process).utf8).write(to: update.watcher)
        let services = UpdateServices(paths: r.fixture.paths, options: DevelopmentOptions(environment: ["MULTIRUN_HOME": r.fixture.root.path], publicKey: "", applicationURL: r.current))
        try services.beginLaunch(process: process)
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers,
                             updates: services)
        return (r, f, model, update)
    }
    func testBusyUpdateLockOnlyBlocksConfirmationNotStartup() async throws {
        let (r, f, model, update) = try await pendingLaunch()
        defer { withExtendedLifetime((r, f)) {} }
        var held: FileLock? = try FileLock(url: r.support.appendingPathComponent("update.lock"))
        model.start()
        XCTAssertTrue(model.ready)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
        held = nil; withExtendedLifetime(held) {}
        await model.launchConfirmation?.value
        XCTAssertEqual(try String(contentsOf: update.confirmation, encoding: .utf8), update.token.uuidString)
        await model.prepareForTermination()
    }
    func testNormalExitBeforeReadyConfirmsAndNeverWaitsForUpdateLock() async throws {
        for lockBusy in [false, true] {
            let (r, f, model, update) = try await pendingLaunch()
            defer { withExtendedLifetime((r, f)) {} }
            var updateLock: FileLock? = try lockBusy ? FileLock(url: r.support.appendingPathComponent("update.lock")) : nil
            XCTAssertFalse(model.ready)
            XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
            let start = ContinuousClock.now
            await model.prepareForTermination(timeout: 0.04)
            XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(250))
            if lockBusy { XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path)) }
            else { XCTAssertEqual(try String(contentsOf: update.confirmation, encoding: .utf8), update.token.uuidString) }
            updateLock = nil; withExtendedLifetime(updateLock) {}
            await model.launchConfirmation?.value
            XCTAssertEqual(try String(contentsOf: update.confirmation, encoding: .utf8), update.token.uuidString)
        }
    }
    func testNormalExitBeforeStartupTaskRunsStillConfirmsLaunch() async throws {
        let (r, f, model, update) = try await pendingLaunch()
        defer { withExtendedLifetime((r, f)) {} }
        XCTAssertFalse(model.started)
        await model.prepareForTermination()
        XCTAssertEqual(try String(contentsOf: update.confirmation, encoding: .utf8), update.token.uuidString)
        XCTAssertFalse(model.ready)
    }
}
