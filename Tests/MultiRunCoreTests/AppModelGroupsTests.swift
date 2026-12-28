import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class AppModelGroupsTests: XCTestCase {
    func testSettingsSeedCanReadRunningSourceAndNewGroupJoinsCurrentProfile() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let home = f.store.ownDirectories(for: p).home!
        try Data("自己的规则".utf8).write(to: home.appendingPathComponent("AGENTS.md"))
        _ = f.running(p); f.workspace.removeOnTerminate = true
        let seed = try await f.controller.createGroup(client: .codex, name: "运行中可复制", seed: .profile(p))
        XCTAssertEqual(try String(contentsOf: f.store.groupHome(client: .codex, id: seed.id).appendingPathComponent("AGENTS.md"), encoding: .utf8), "自己的规则")
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        let group = try await f.model.createGroup(for: p, name: "新建并加入", seed: .empty, quit: true)
        XCTAssertEqual(try f.store.load().first { $0.id == p.id }?.group, .group(group.id))
        XCTAssertEqual(f.workspace.terminations.count, 1); XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertEqual(f.controller.state(for: p), .running)
    }

    func testCodeAndTerminalReconcileCodexGroupLinksBeforeExecution() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let group = try await f.controller.createGroup(client: .codex, name: "团队", seed: .empty)
        _ = try await f.controller.changeGroup(p, to: .group(group.id))
        let current = try XCTUnwrap(f.store.load().first { $0.id == p.id }), link = f.store.ownDirectories(for: p).home!.appendingPathComponent("AGENTS.md")
        try f.files.fm.removeItem(at: link)
        let shell = try AccountsShell(f.files)
        _ = try shell.stub("codex")
        var executed = false
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: ["PATH": shell.bin.path], output: { _ in }, execute: { _, _, _ in
            executed = true; XCTAssertEqual(FileSafety.info(link)!.st_mode & S_IFMT, S_IFLNK)
        }, accountLaunchers: f.launchers)
        try await cli.run(["code", p.id.uuidString])
        XCTAssertTrue(executed)
        try f.files.fm.removeItem(at: link)
        var closed = false
        f.model.terminal(current, close: { closed = true })
        let deadline = Date().addingTimeInterval(2)
        while !closed && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        try await waitForAccountOperations(f.model)
        XCTAssertTrue(closed); XCTAssertEqual(try XCTUnwrap(FileSafety.info(link)).st_mode & S_IFMT, S_IFLNK)
    }

    private func entered(_ semaphore: DispatchSemaphore) -> Bool { semaphore.wait(timeout: .now()) == .success }
    func testGroupChangeKeepsLinkWarningsAndReturnsReopenFailureAsAdditionalNotice() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let home = f.store.ownDirectories(for: p).home!, instruction = home.appendingPathComponent("AGENTS.md")
        try Data("原规则".utf8).write(to: instruction)
        let first = try await f.controller.createGroup(client: .codex, name: "原分组", seed: .empty)
        _ = try await f.controller.changeGroup(p, to: .group(first.id))
        try f.files.fm.removeItem(at: instruction); try Data("客户端替换的规则".utf8).write(to: instruction)
        let current = try XCTUnwrap(f.store.load().first { $0.id == p.id })
        _ = f.running(current); f.workspace.removeOnTerminate = true; f.workspace.failLaunch = true
        let new = try await f.model.createGroup(for: current, name: "新分组", seed: .empty, quit: true)
        XCTAssertEqual(try f.store.load().first { $0.id == p.id }?.group, .group(new.id))
        XCTAssertTrue(f.model.notices.contains { $0.contains("没有进入分组") })
        XCTAssertTrue(f.model.notices.contains { $0.contains("分组已更改") && $0.contains("无法重新打开") })
        XCTAssertFalse(f.model.notices.contains { $0.contains("未能加入") })
        XCTAssertEqual(f.workspace.launches, 1)
    }
    func testSelectingCurrentGroupDoesNotPresentDialogOrQuitOrReopen() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.model.refresh()
        var presented = false
        (f.model.dialogs as! RecordingDialogs).inspect = { _ in presented = true }
        XCTAssertEqual(f.model.edit(p) { $0.values.group = .ungrouped }, .saved)
        let notices = try await f.controller.changeGroup(p, to: nil, quit: true)
        XCTAssertTrue(notices.isEmpty); XCTAssertFalse(presented)
        XCTAssertTrue(f.workspace.terminations.isEmpty); XCTAssertEqual(f.workspace.launches, 0)
    }
    func testTerminalReconcileSkipsBusyOrRunningProfileAndWritesWarningsOnlyToStderr() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let home = f.store.ownDirectories(for: p).home!, link = home.appendingPathComponent("AGENTS.md")
        try Data("原规则".utf8).write(to: link)
        let group = try await f.controller.createGroup(client: .codex, name: "共享", seed: .empty)
        _ = try await f.controller.changeGroup(p, to: .group(group.id))
        let current = try XCTUnwrap(f.store.load().first { $0.id == p.id })
        try f.files.fm.removeItem(at: link)
        try Data("暂不核对".utf8).write(to: link)
        let shell = try AccountsShell(f.files); _ = try shell.stub("codex")
        var stdout: [String] = [], stderr: [String] = [], executions = 0
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: ["PATH": shell.bin.path],
                              output: { stdout.append($0) }, diagnostic: { stderr.append($0) }, execute: { _, args, _ in executions += 1; XCTAssertEqual(args, ["exec", "--json"]) }, accountLaunchers: f.launchers)
        var lock: FileLock? = try f.store.acquireProfileLock(p.id)
        try await cli.run(["code", p.id.uuidString, "exec", "--json"])
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "暂不核对")
        lock = nil
        withExtendedLifetime(lock) {}
        _ = f.running(current); f.model.refresh()
        f.model.terminal(current, close: {})
        try await waitForAccountOperations(f.model)
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "暂不核对")
        f.workspace.applications.removeAll(); f.model.refresh()
        try await cli.run(["code", p.id.uuidString, "exec", "--json"])
        XCTAssertEqual(executions, 2); XCTAssertTrue(stdout.isEmpty)
        XCTAssertEqual(stderr.count, 1); XCTAssertTrue(stderr[0].contains("没有进入分组"))
        XCTAssertEqual(FileSafety.info(link)!.st_mode & S_IFMT, S_IFLNK)
    }
    func testDeletingEmptyGroupScansOutsideListLockAndRechecksMembership() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        let group = try await f.controller.createGroup(client: .claude, name: "待删除", seed: .empty)
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let inspector = AccountsNoOpenFiles(users: { _ in
            XCTAssertFalse(Thread.isMainThread); entered.signal()
            guard resume.wait(timeout: .now() + 3) == .success else { throw MultiRunError("占用扫描不应持有列表锁") }
            return []
        })
        let operations = AccountOperations(store: f.store, openFiles: inspector)
        let task = Task.detached { try operations.deleteGroup(group) }
        var scanning = false
        for _ in 0..<2000 {
            if self.entered(entered) { scanning = true; break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(scanning)
        try f.store.setGroup(p, to: .group(group.id))
        resume.signal()
        do { try await task.value; XCTFail("扫描后已加入成员，不能删除") } catch { XCTAssertTrue(error.localizedDescription.contains("仍有成员")) }
        XCTAssertTrue(try f.store.loadGroups().contains { $0.id == group.id })
        XCTAssertTrue(f.files.fm.fileExists(atPath: operations.groupRoot(group).path))
    }
    func testQuittingBeforeGroupChangeWaitsForEveryProcessForAtMostTenSeconds() async throws {
        for scenario in ["helper", "git", "browser_crashpad_handler", "unknown", "terminal-timeout", "git-timeout"] {
            let f = try AppModelFixture(), p = try f.profile(.codex)
            f.clock.step = 0.1
            _ = f.running(p)
            let start = f.clock.value
            f.workspace.removeOnTerminate = true
            let clock = f.clock
            let expires = scenario.hasSuffix("timeout")
            var lastCheck = start
            let inspector = AccountsNoOpenFiles(users: { _ in
                lastCheck = clock.value
                if !expires, clock.value.timeIntervalSince(start) > 6 { return [] }
                return [OpenFileProcess(pid: 77, name: scenario)]
            })
            let operations = AccountOperations(store: f.store, openFiles: inspector)
            let controller = InstanceController(store: f.store, runtimes: RuntimeActions().store(root: f.files.paths.runtimes), locator: f.locator, accounts: operations, workspace: f.workspace,
                                                readArguments: { f.workspace.arguments[$0] }, now: { f.clock.value }, pause: { await f.clock.pause() })
            do {
                _ = try await controller.changeGroup(p, to: .defaultAccount, quit: true)
                XCTAssertFalse(expires)
            } catch {
                XCTAssertTrue(expires, error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains(scenario + "（77）"))
                XCTAssertTrue(error.localizedDescription.contains("如果刚退出客户端，它的后台任务可能还没结束，请稍等片刻再试。"))
            }
            // 量到最后一次查占用为止：之后重新打开客户端也会走假时钟。
            let waited = lastCheck.timeIntervalSince(start)
            XCTAssertEqual(f.workspace.launches, 1, scenario)
            if expires { XCTAssertGreaterThanOrEqual(waited, 10); XCTAssertLessThan(waited, 10.2) }
            else { XCTAssertGreaterThan(waited, 6); XCTAssertLessThan(waited, 7) }
        }
    }
}
