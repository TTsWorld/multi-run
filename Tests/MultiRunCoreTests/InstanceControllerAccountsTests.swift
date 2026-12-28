import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class InstanceControllerAccountsTests: XCTestCase {
    private func entered(_ signal: DispatchSemaphore) -> Bool { signal.wait(timeout: .now()) == .success }

    func testOperationsAfterManualQuitWaitForExternalBackgroundProcesses() async throws {
        for action in ["delete", "remove", "duplicate", "group"] {
            let f = try AppModelFixture(), p = try f.profile(.codex)
            f.clock.step = 0.1
            _ = f.running(p); f.workspace.removeOnTerminate = true
            let start = f.clock.value, clock = f.clock, workspace = f.workspace
            let inspector = AccountsNoOpenFiles(users: { _ in
                clock.value.timeIntervalSince(start) > 6 ? [] : [OpenFileProcess(pid: 77, name: "git")]
            })
            f.store.directoryIsInUse = { directory in try inspector.requireUnused(directory); return false }
            let controller = InstanceController(store: f.store, runtimes: RuntimeActions().store(root: f.files.paths.runtimes), locator: f.locator,
                                                accounts: AccountOperations(store: f.store, openFiles: inspector), workspace: workspace,
                                                readArguments: { workspace.arguments[$0] }, now: { clock.value }, pause: { await clock.pause() })
            try await controller.quit(p)
            switch action {
            case "delete": try await controller.delete(p)
            case "remove": try await controller.remove(p)
            case "duplicate": _ = try await controller.duplicate(p, name: "副本", withHistory: true)
            default: _ = try await controller.changeGroup(p, to: .defaultAccount)
            }
            let waited = clock.value.timeIntervalSince(start)
            XCTAssertGreaterThan(waited, 6, action); XCTAssertLessThan(waited, 7, action)
        }
    }

    func testClientsQuitForAnOperationReopenWhenFilesStayBusy() async throws {
        for action in ["group", "duplicate"] {
            let f = try AppModelFixture(), p = try f.profile()
            _ = f.running(p); f.workspace.removeOnTerminate = true
            f.openFiles.users = [OpenFileProcess(pid: 77, name: "git")]
            do {
                if action == "group" { _ = try await f.controller.changeGroup(p, to: .defaultAccount, quit: true) }
                else { _ = try await f.controller.duplicate(p, name: "副本", quit: true) }
                XCTFail("目录被占用时必须报错")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("git（77）"), error.localizedDescription)
            }
            XCTAssertEqual(f.workspace.terminations.count, 1, action)
            XCTAssertEqual(f.workspace.launches, 1, action)
            XCTAssertNil(try f.store.load().first { $0.id == p.id }?.group, action)
            XCTAssertEqual(try f.store.load().count, 3, action)
        }
    }

    func testDuplicatePathLengthIsValidatedBeforeQuit() async throws {
        let f = try AppModelFixture()
        let paths = MultiRunPaths(support: f.files.paths.support, profiles: try f.files.directory(String(repeating: "long", count: 15)), userHome: f.files.paths.userHome)
        let store = ProfileStore(paths: paths, directoryIsInUse: { _ in false }), workspace = f.workspace
        let controller = InstanceController(store: store, locator: f.locator, accounts: AccountOperations(store: store, openFiles: AccountsNoOpenFiles()),
                                            workspace: workspace, readArguments: { workspace.arguments[$0] })
        _ = f.running(.system(.codex))
        do { _ = try await controller.duplicate(.system(.codex), name: "副本", quit: true, withHistory: true); XCTFail("过长路径必须拒绝") }
        catch { XCTAssertTrue(error.localizedDescription.contains("60 字节")) }
        XCTAssertTrue(workspace.terminations.isEmpty)
    }

    func testRemovalOccupancyChecksRunOffMainThread() async throws {
        for deleting in [false, true] {
            let f = try AppModelFixture(), p = try f.profile()
            var scanned = false
            f.store.directoryIsInUse = { _ in scanned = true; XCTAssertFalse(Thread.isMainThread); return false }
            if deleting { try await f.controller.delete(p) } else { try await f.controller.remove(p) }
            XCTAssertTrue(scanned)
            XCTAssertFalse(try f.store.load().contains { $0.id == p.id })
        }
    }

    func testDeleteOccupancyScanDoesNotBlockOtherCatalogOperations() async throws {
        let f = try AppModelFixture(), p = try f.profile(), other = try f.profile(.claude, "其他")
        let ready = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        f.store.directoryIsInUse = { _ in
            ready.signal()
            guard resume.wait(timeout: .now() + 3) == .success else { throw MultiRunError("扫描期间列表操作被阻塞") }
            return false
        }
        let deletion = Task { try await f.controller.delete(p) }
        var scanning = false
        for _ in 0..<2000 {
            if entered(ready) { scanning = true; break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(scanning)
        XCTAssertTrue(f.model.rename(other, to: "扫描时也可改名"))
        resume.signal()
        try await deletion.value
        XCTAssertEqual(try f.store.load().first { $0.id == other.id }?.name, "扫描时也可改名")
    }

    func testDuplicateReopenFailureReportsCompletedCopyAndDoesNotRetry() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.workspace.removeOnTerminate = true; f.workspace.failLaunch = true
        let result = try await f.controller.duplicate(p, name: "副本", quit: true)
        XCTAssertTrue(result.notices.contains { $0.contains("复制已完成") && $0.contains("无法重新打开") }, result.notices.joined())
        XCTAssertTrue(try f.store.load().contains { $0.id == result.profile.id })
        XCTAssertEqual(f.workspace.launches, 1)
    }

    func testOperationsDoNotQuitTheClientWhenTheProfileIsBusy() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.workspace.removeOnTerminate = true
        let lock = try f.store.acquireProfileLock(p.id)
        defer { withExtendedLifetime(lock) {} }
        do { _ = try await f.controller.duplicate(p, name: "副本", quit: true); XCTFail("锁被占用时必须报错") } catch {}
        do { _ = try await f.controller.changeGroup(p, to: .defaultAccount, quit: true); XCTFail("锁被占用时必须报错") } catch {}
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }
}
