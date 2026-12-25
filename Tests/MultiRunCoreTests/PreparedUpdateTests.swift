import XCTest
@testable import MultiRunCore

@MainActor final class PreparedUpdateTests: XCTestCase {
    func testLiveWatcherNeverAcknowledgesStartupReconciliation() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        try Data("9000|200".utf8).write(to: update.watcher)
        let before = try tree(update.folder)
        _ = try PreparedUpdate.reconcile(support: r.support, app: r.current, version: "2.0.0", replace: r.packages.installer.replace, isAlive: { _ in true })
        XCTAssertEqual(try tree(update.folder), before)
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
    }
    func testCrashedNewAppIsConfirmedWhenItStartsSuccessfullyAgain() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        try PreparedUpdate.beginLaunch(support: r.support, app: r.current, version: "2.0.0", process: ProcessIdentity(pid: 9001, startedAt: Date(timeIntervalSince1970: 201)))
        try Data("9000|200".utf8).write(to: update.watcher)
        _ = try PreparedUpdate.reconcile(support: r.support, app: r.current, version: "2.0.0", replace: r.packages.installer.replace, isAlive: { _ in false })
        XCTAssertEqual(try r.version(at: r.current), "2.0.0"); XCTAssertNil(try PreparedUpdate.load(support: r.support))
    }
    func testLogoutBeforeNewAppStartsAndWatcherPIDIsReused() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.launching.path))
        try Data("9000|200".utf8).write(to: update.watcher)
        let reused = ProcessIdentity(pid: 9000, startedAt: Date(timeIntervalSince1970: 500))
        _ = try PreparedUpdate.reconcile(support: r.support, app: r.current, version: "2.0.0", replace: r.packages.installer.replace, isAlive: { $0 == reused })
        XCTAssertEqual(try r.version(at: r.current), "2.0.0"); XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.folder.path))
    }
    func testManualReplacementAndUncommittedStageAreCleanedWithoutChangingApp() async throws {
        for manual in [false, true] {
            let r = try UpdateTestRig()
            let update = try await r.packages.prepare(r.release, at: r.current, support: r.support)
            try update.save(support: r.support)
            if manual {
                let info = r.current.appendingPathComponent("Contents/Info.plist")
                var values = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as! [String: Any]
                values["CFBundleShortVersionString"] = "9.0"
                try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: info)
            }
            let original = try tree(r.current)
            _ = try PreparedUpdate.reconcile(support: r.support, app: r.current, version: manual ? "9.0" : "1.0.0", replace: r.packages.installer.replace, isAlive: { _ in false })
            XCTAssertNil(try PreparedUpdate.load(support: r.support)); XCTAssertEqual(try tree(r.current), original)
        }
    }
    func testLiveWatcherIsPreservedAndOfflineRecordDoesNotBlockFutureUpdates() async throws {
        let r = try UpdateTestRig()
        _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        try Data("9000|200".utf8).write(to: update.watcher)
        _ = try PreparedUpdate.reconcile(support: r.support, app: r.current, version: "1.0.0", replace: r.packages.installer.replace, isAlive: { $0.pid == 9000 })
        XCTAssertNotNil(try PreparedUpdate.load(support: r.support)); XCTAssertEqual(try r.version(at: r.current), "2.0.0")
        let offline = try UpdateTestRig()
        _ = try await runUpdateCommand([], updater: offline.updater)
        let pending = try XCTUnwrap(PreparedUpdate.load(support: offline.support))
        _ = try PreparedUpdate.reconcile(support: offline.support, app: offline.current, version: "1.0.0", replace: offline.packages.installer.replace, isAlive: { _ in false })
        XCTAssertNil(try PreparedUpdate.load(support: offline.support))
        XCTAssertEqual(try offline.version(at: offline.current), "2.0.0")
        XCTAssertTrue(offline.fixture.fm.fileExists(atPath: pending.backup.path))
        try await PreparedUpdate.confirmLaunch(support: offline.support, app: offline.current, version: "2.0.0")
        XCTAssertFalse(offline.fixture.fm.fileExists(atPath: pending.folder.path))
    }
    func testLaunchConfirmationWaitsForLock() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        try Data("9000|200".utf8).write(to: update.watcher)
        var held: FileLock? = try FileLock(url: r.support.appendingPathComponent("update.lock")), completed = false
        let confirming = Task { try await PreparedUpdate.confirmLaunch(support: r.support, app: r.current, version: "2.0.0", isAlive: { _ in true }); completed = true }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(completed); XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.confirmation.path))
        withExtendedLifetime(held) {}; held = nil
        try await confirming.value
        XCTAssertEqual(try String(contentsOf: update.confirmation, encoding: .utf8), update.token.uuidString)
        try PreparedUpdate.beginLaunch(support: r.support, app: r.current, version: "2.0.0", process: ProcessIdentity(pid: 9001, startedAt: Date(timeIntervalSince1970: 201)))
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.launching.path))
    }
    func testWrongLaunchConfirmationCannotDiscardBackup() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let plan = try XCTUnwrap(PreparedUpdate.load(support: r.support))
        try await PreparedUpdate.confirmLaunch(support: r.support, app: r.current, version: "1.0.0")
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: plan.confirmation.path))
        try Data("9999|200".utf8).write(to: plan.watcher)
        try await PreparedUpdate.confirmLaunch(support: r.support, app: r.current, version: "2.0.0", isAlive: { _ in true })
        XCTAssertEqual(try String(contentsOf: plan.confirmation, encoding: .utf8), plan.token.uuidString)
        XCTAssertTrue(r.fixture.fm.fileExists(atPath: plan.backup.path))
    }
}

