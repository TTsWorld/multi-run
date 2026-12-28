import XCTest
@testable import MultiRunCore

// 上次启动时间：从识别到的进程记，写进单独的小文件。
@MainActor
final class LastLaunchedTests: XCTestCase {
    private func run(_ f: AppModelFixture, _ profile: Profile, pid: pid_t, at seconds: TimeInterval) {
        let app = f.locator.find(profile.client)!
        _ = f.workspace.add(pid: pid, started: seconds, app: app.url,
                            args: ["fake"] + (f.store.directories(for: profile).data.map { ["--user-data-dir=" + $0.path] } ?? []),
                            bundle: app.bundleIdentifier)
    }
    private func stamp(_ f: AppModelFixture) throws -> [AnyHashable] {
        let attributes = try f.files.fm.attributesOfItem(atPath: f.files.paths.lastLaunched.path)
        return [attributes[.systemFileNumber] as? Int, attributes[.modificationDate] as? Date]
    }

    func testRunningProcessesAreRecordedAndOnlyNewerTimesAreWritten() throws {
        let f = try AppModelFixture(), p = try f.profile()
        XCTAssertFalse(f.files.fm.fileExists(atPath: f.files.paths.lastLaunched.path))
        let catalog = try Data(contentsOf: f.store.paths.catalog)
        run(f, p, pid: 11, at: 1_000.123456)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.lastLaunched, [p.id: Date(timeIntervalSince1970: 1_000.123456)])
        XCTAssertEqual(f.store.lastLaunched(), f.controller.lastLaunched)
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), catalog)
        let first = try stamp(f)
        try f.controller.refresh(); try f.controller.refresh()
        XCTAssertEqual(try stamp(f), first, "状态没变时不写盘")

        // 多个进程取最晚的；更早的进程不覆盖。
        run(f, p, pid: 12, at: 900)
        try f.controller.refresh()
        XCTAssertEqual(try stamp(f), first)
        run(f, p, pid: 13, at: 2_000)
        try f.controller.refresh()
        XCTAssertEqual(f.controller.lastLaunched[p.id], Date(timeIntervalSince1970: 2_000))

        // 退出以后记录还在，重新打开应用也读得到。
        f.workspace.processList = []
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: p), .stopped)
        XCTAssertEqual(ProfileStore(paths: f.files.paths).lastLaunched()[p.id], Date(timeIntervalSince1970: 2_000))
    }

    func testRemovingOrDeletingAProfileForgetsItsTime() async throws {
        let f = try AppModelFixture(), p = try f.profile(), q = try f.profile(.claude, "个人"), r = try f.profile(.codex)
        for (index, profile) in [p, q, r].enumerated() { run(f, profile, pid: pid_t(20 + index), at: 1_000) }
        try f.controller.refresh()
        XCTAssertEqual(Set(f.store.lastLaunched().keys), [p.id, q.id, r.id])
        f.workspace.processList = []
        try await f.controller.remove(p)
        XCTAssertEqual(Set(f.store.lastLaunched().keys), [q.id, r.id])
        XCTAssertEqual(Set(f.controller.lastLaunched.keys), [q.id, r.id])
        try await f.controller.delete(q)
        XCTAssertEqual(Set(f.store.lastLaunched().keys), [r.id])
        XCTAssertEqual(Set(f.controller.lastLaunched.keys), [r.id])
    }

    func testADamagedFileCountsAsNoRecordAndIsReplaced() throws {
        let f = try AppModelFixture(), p = try f.profile()
        try Data("{ 不是 JSON".utf8).write(to: f.files.paths.lastLaunched)
        XCTAssertEqual(f.store.lastLaunched(), [:])
        try f.controller.refresh()
        XCTAssertEqual(f.controller.lastLaunched, [:])
        run(f, p, pid: 31, at: 1_000)
        try f.controller.refresh()
        XCTAssertEqual(f.store.lastLaunched(), [p.id: Date(timeIntervalSince1970: 1_000)])
    }

    func testAFailedWriteOnlyLogsAndIsNotRetriedOnEveryRefresh() throws {
        let f = try AppModelFixture(), p = try f.profile(), log = f.files.root.appendingPathComponent("test.log")
        Log.configure(file: log)
        defer { Log.configure(file: nil) }
        // 同名目录让写入失败。
        _ = try f.files.directory("support/last-launched.json")
        run(f, p, pid: 41, at: 1_000)
        XCTAssertNoThrow(try f.controller.refresh())
        try f.controller.refresh()
        XCTAssertEqual(f.controller.state(for: p), .running)
        XCTAssertNil(f.controller.notice)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8).components(separatedBy: "无法记录上次启动时间").count, 2)
    }
}
