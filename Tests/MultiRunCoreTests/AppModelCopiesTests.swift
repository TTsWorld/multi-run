import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class AppModelCopiesTests: XCTestCase {
    private func didEnter(_ semaphore: DispatchSemaphore) -> Bool { semaphore.wait(timeout: .now()) == .success }
    func testCopyIsBackgroundWorkDoesNotHoldCatalogLockAndPublishesProgress() async throws {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let tree = CloneTree(clone: { source, destination in
            XCTAssertFalse(Thread.isMainThread)
            entered.signal()
            guard release.wait(timeout: .now() + 5) == .success else { throw MultiRunError("合成复制超时") }
            try FileManager.default.copyItem(at: source, to: destination)
            return true
        })
        let f = try AppModelFixture(tree: tree), source = try f.profile(), other = try f.profile(.claude, "其他")
        let data = f.store.directories(for: source).data!
        try Data("登录数据".utf8).write(to: data.appendingPathComponent("only-file"))
        let copy = Task { try await f.model.duplicate(source, name: "复制结果", quit: false, withHistory: false) }
        let deadline = Date().addingTimeInterval(3)
        while !didEnter(entered) && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(f.model.copyingProfiles.contains(source.id))
        XCTAssertTrue(f.model.notices.contains { $0.contains("正在复制") })
        XCTAssertTrue(f.model.rename(other, to: "主线程仍可操作"))
        release.signal()
        let result = try await copy.value
        XCTAssertFalse(f.model.copyingProfiles.contains(source.id))
        XCTAssertEqual(try String(contentsOf: f.store.directories(for: result.profile).data!.appendingPathComponent("only-file"), encoding: .utf8), "登录数据")
        XCTAssertTrue(f.model.notices.contains { $0.contains("同一个 Claude 账号") })
        XCTAssertFalse(f.model.notices.contains { $0.contains("正在复制") })
    }
    func testRunningSourceRequiresQuitAndRestartsAfterCopy() async throws {
        let f = try AppModelFixture(), source = try f.profile()
        let before = f.running(source)
        f.workspace.removeOnTerminate = true
        do { _ = try await f.model.duplicate(source, name: "拒绝", quit: false, withHistory: false); XCTFail("运行时不能直接复制") } catch {}
        XCTAssertFalse(try f.store.load().contains { $0.name == "拒绝" })
        _ = try await f.model.duplicate(source, name: "成功", quit: true, withHistory: false)
        XCTAssertEqual(f.workspace.terminations, [before.identity])
        XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertEqual(f.controller.state(for: source), .running)
    }
    func testCodexCopyPreservesIdentityRulesGroupAndHistory() async throws {
        let f = try AppModelFixture(), source = try f.profile(.codex)
        let home = f.store.ownDirectories(for: source).home!
        try Data("model = 'synthetic'\n".utf8).write(to: home.appendingPathComponent("config.toml"))
        try Data("合成登录".utf8).write(to: home.appendingPathComponent("auth.json"))
        let sessions = home.appendingPathComponent("sessions")
        try f.files.fm.createDirectory(at: sessions, withIntermediateDirectories: false)
        try Data("合成会话\n".utf8).write(to: sessions.appendingPathComponent("one.jsonl"))
        let group = try await f.controller.createGroup(client: .codex, name: "团队", seed: .empty)
        _ = try await f.controller.changeGroup(source, to: .group(group.id))
        let current = try XCTUnwrap(f.store.load().first { $0.id == source.id })
        let copied = try await f.model.duplicate(current, name: "只复制设置", quit: false, withHistory: false)
        let first = copied.profile, firstHome = f.store.ownDirectories(for: first).home!
        XCTAssertEqual(first.group, .group(group.id))
        XCTAssertFalse(f.files.fm.fileExists(atPath: firstHome.appendingPathComponent("auth.json").path))
        XCTAssertFalse(f.files.fm.fileExists(atPath: firstHome.appendingPathComponent("sessions").path))
        XCTAssertNotEqual(first.id, source.id); XCTAssertNotEqual(first.color, source.color)
        XCTAssertLessThanOrEqual(FileSafety.realPath(firstHome).utf8.count, 60)
        XCTAssertNoThrow(try f.store.validateOwnership(first))
        let history = try await f.model.duplicate(current, name: "带历史", quit: false, withHistory: true)
        let second = history.profile
        XCTAssertEqual(try tree(f.store.ownDirectories(for: second).home!.appendingPathComponent("sessions")), try tree(sessions))
        XCTAssertTrue(f.model.notices.contains { $0.contains("登录信息没有复制") })
    }
    func testCopyFailureKeepsListAndSourceAndCleansProgress() async throws {
        let f = try AppModelFixture(tree: CloneTree(clone: { _, _ in throw MultiRunError("合成复制失败") })), source = try f.profile()
        try Data("不能丢".utf8).write(to: f.store.ownDirectories(for: source).data!.appendingPathComponent("sentinel"))
        let before = try f.store.load(), data = try tree(f.store.managedRoot(for: source))
        do { _ = try await f.model.duplicate(source, name: "失败", quit: false, withHistory: false); XCTFail("必须失败") } catch {}
        XCTAssertEqual(try f.store.load(), before)
        XCTAssertEqual(try tree(f.store.managedRoot(for: source)), data)
        XCTAssertTrue(f.model.copyingProfiles.isEmpty)
        XCTAssertFalse(try f.files.fm.contentsOfDirectory(atPath: f.store.paths.profiles.path).contains { $0.hasPrefix(".partial-") })
    }
    func testStartupPartialCleanupHonorsOwnershipShapeAndUseCheck() async throws {
        let f = try AppModelFixture()
        let partial = try f.files.directory("profiles/.partial-\(UUID().uuidString)")
        let unrelated = try f.files.directory("profiles/.partial-not-an-id")
        f.controller.startMonitoring(); defer { f.controller.stopMonitoring() }
        XCTAssertFalse(f.files.fm.fileExists(atPath: partial.path))
        XCTAssertTrue(f.files.fm.fileExists(atPath: unrelated.path))
        XCTAssertTrue(f.openFiles.reads.contains { $0.path == partial.path })
    }

    func testDuplicateCodexAppliesTheSameSixtyByteLimitBeforeCopying() throws {
        let f = try Fixture()
        let profiles = try f.directory(String(repeating: "long", count: 15))
        let paths = MultiRunPaths(support: f.paths.support, profiles: profiles, userHome: f.paths.userHome)
        let store = ProfileStore(paths: paths, directoryIsInUse: { _ in false })
        let operations = AccountOperations(store: store, openFiles: AccountsNoOpenFiles(), tree: CloneTree(clone: { _, _ in XCTFail("路径不符合要求前不能开始复制"); return false }))
        XCTAssertThrowsError(try operations.proposedDuplicate(.system(.codex), name: "不能创建")) { XCTAssertTrue($0.localizedDescription.contains("60 字节")) }
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: profiles.path), [])
        XCTAssertTrue(try store.load().allSatisfy { $0.origin == .system })
    }

    func testCodexSettingsCopyDoesNotQuitRunningSource() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        _ = f.running(p)
        _ = try await f.model.duplicate(p, name: "设置副本", quit: false, withHistory: false)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    func testInvalidDuplicateNameIsRejectedBeforeQuittingSource() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.workspace.removeOnTerminate = true
        do { _ = try await f.controller.duplicate(p, name: " ", quit: true); XCTFail("应拒绝空名称") } catch {}
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.workspace.launches, 0)
    }
}
