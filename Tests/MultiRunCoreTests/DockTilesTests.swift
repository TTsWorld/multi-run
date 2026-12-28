import Darwin
import XCTest
@testable import MultiRunCore

final class DockTilesTests: XCTestCase {
    func testMovesRemovesAndTouchesOnlyKnownLauncherTiles() throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))
        let a = f.root.appendingPathComponent("A.app"), b = f.root.appendingPathComponent("B.app"), moved = f.root.appendingPathComponent("New.app"), foreign = f.root.appendingPathComponent("Foreign.app")
        let opaque: [String: Any] = ["tile-type": "spacer-tile", "GUID": 42]
        let system = RecordingDockSystem(recorder: recorder, entries: [DockTiles.entry(for: foreign), DockTiles.entry(for: a), opaque, DockTiles.entry(for: b)])
        let dock = DockTiles(ownedApplications: [a, b], system: system)
        try dock.update(moved: [(a, moved), (foreign, b)], removed: [b, foreign])
        XCTAssertEqual(system.entries!.compactMap(DockTiles.path(of:)), [foreign.path, moved.path])
        XCTAssertEqual(system.entries![2] as NSDictionary, opaque as NSDictionary)
        XCTAssertThrowsError(try dock.add(foreign))
        try dock.add(moved)
        XCTAssertEqual(system.entries!.count, 3)
    }

    func testRefreshRereadsPreservesUserChangesAndRestoresAtOriginalPosition() throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))
        let a = f.root.appendingPathComponent("A.app"), before = f.root.appendingPathComponent("Before.app"), after = f.root.appendingPathComponent("After.app"), added = f.root.appendingPathComponent("UserAdded.app")
        let system = RecordingDockSystem(recorder: recorder, entries: [DockTiles.entry(for: before), DockTiles.entry(for: a), DockTiles.entry(for: after)])
        var delayed: [() -> Void] = [], delays: [Double] = []
        let dock = DockTiles(ownedApplications: [a], system: system, schedule: { delay, action in delays.append(delay); delayed.append(action) })
        try dock.update(refresh: [a])
        XCTAssertEqual(delays, [3]); XCTAssertTrue(dock.hasPendingRestore)
        XCTAssertEqual(system.entries!.compactMap(DockTiles.path(of:)), [before.path, after.path])
        system.entries = [DockTiles.entry(for: added), DockTiles.entry(for: before)]
        delayed[0]()
        XCTAssertEqual(system.entries!.compactMap(DockTiles.path(of:)), [added.path, a.path, before.path])
        XCTAssertFalse(dock.hasPendingRestore)
        try dock.update(refresh: [a])
        try dock.restorePending()
        XCTAssertFalse(dock.hasPendingRestore)
        delayed[1]()
        XCTAssertEqual(system.entries!.filter { DockTiles.path(of: $0) == a.path }.count, 1)
    }

    func testUnreadableListNeverWritesAndPendingRestoreSurvivesReadFailure() throws {
        let f = try Fixture(), file = f.root.appendingPathComponent("calls.jsonl"), recorder = SystemCallRecorder(file: file), app = f.root.appendingPathComponent("A.app")
        let system = RecordingDockSystem(recorder: recorder, entries: nil)
        let dock = DockTiles(ownedApplications: [app], system: system, schedule: { _, _ in })
        XCTAssertThrowsError(try dock.add(app)); XCTAssertThrowsError(try dock.update(removed: [app]))
        var log = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(log.contains("dock.write")); XCTAssertFalse(log.contains("dock.restart"))
        system.entries = [DockTiles.entry(for: app)]
        try dock.update(refresh: [app])
        system.entries = nil
        XCTAssertThrowsError(try dock.restorePending()); XCTAssertTrue(dock.hasPendingRestore)
        system.entries = []; try dock.restorePending()
        XCTAssertTrue(try dock.paths().contains(app.standardizedFileURL.path)); XCTAssertFalse(dock.hasPendingRestore)
        log = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(log.contains("dock.restart"))
    }
    func testFailedWriteDoesNotRestartDockOrScheduleRestore() throws {
        let f = try Fixture(), file = f.root.appendingPathComponent("calls.jsonl"), app = f.root.appendingPathComponent("A.app")
        let system = RecordingDockSystem(recorder: SystemCallRecorder(file: file), entries: [DockTiles.entry(for: app)])
        system.failWrite = true
        let dock = DockTiles(ownedApplications: [app], system: system, schedule: { _, _ in XCTFail("写入失败不能安排恢复") })
        XCTAssertThrowsError(try dock.update(refresh: [app])); XCTAssertFalse(dock.hasPendingRestore)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("dock.restart"))
        XCTAssertEqual(system.entries!.count, 1)
    }

    func testDockAdapterSynchronizesBeforeReadAndRestartsWithoutGracefulExit() throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))
        var synchronized = false, events: [String] = []
        let system = MacDockSystem(synchronize: { events.append("sync"); synchronized = true; return true }, readEntries: {
            events.append("read"); XCTAssertTrue(synchronized); return [["user": "fresh"]]
        }, writeEntries: { _ in events.append("write") }, run: { url, arguments in
            recorder.record("dock.restart", [url.path] + arguments)
            XCTAssertEqual(url.path, "/usr/bin/killall"); XCTAssertEqual(arguments, ["-KILL", "Dock"]); events.append("restart")
        })
        XCTAssertEqual(try system.read().first?["user"] as? String, "fresh")
        try system.write([]); try system.restart()
        XCTAssertEqual(events, ["sync", "read", "write", "sync", "restart"])
        let unreadable = MacDockSystem(synchronize: { false }, readEntries: { XCTFail("同步失败不能读取缓存"); return [] }, writeEntries: { _ in XCTFail("不能写") }, run: { _, _ in XCTFail("不能重启") })
        XCTAssertThrowsError(try unreadable.read())
    }

    func testDockRestoreOutlivesTemporaryController() throws {
        let f = try Fixture(), app = f.root.appendingPathComponent("A.app")
        let system = RecordingDockSystem(recorder: SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl")), entries: [DockTiles.entry(for: app)])
        var action: (() -> Void)?
        do {
            let dock = DockTiles(ownedApplications: [app], system: system, schedule: { _, callback in action = callback })
            try dock.update(refresh: [app])
        }
        XCTAssertEqual(system.entries!.count, 0)
        action?()
        XCTAssertEqual(system.entries!.compactMap(DockTiles.path(of:)), [app.path])
    }
}
