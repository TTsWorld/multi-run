import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class CLICommandsTests: XCTestCase {
    func testCodeAndEnvKeepUserEnvironmentRemoveAllAccountSelectorsAndSetProfileHome() throws {
        let f = try ControllerFixture(), home = try XCTUnwrap(f.files.store.directories(for: f.profile).home)
        let bin = try f.files.directory("bin"), executable = bin.appendingPathComponent("claude")
        try Data("占位，不执行".utf8).write(to: executable)
        try f.files.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        var base = ["PATH": bin.path, "HOME": f.files.paths.userHome.path, "CUSTOM": "带空格、'和$符号"]
        for key in TerminalSession.accountVariables { base[key] = "原来的账号" }
        var outputs: [String] = [], executions: [(URL, [String], [String: String])] = []
        let cli = CLICommands(store: f.files.store, locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }),
                              controller: f.controller, environment: base, output: { outputs.append($0) },
                              execute: { executions.append(($0, $1, $2)) })
        try cli.env([f.profile.id.uuidString])
        let line = try XCTUnwrap(outputs.first)
        XCTAssertEqual(Set(line.split(separator: " ").dropFirst().map(String.init)), Set(TerminalSession.accountVariables))
        XCTAssertTrue(outputs.contains("export CLAUDE_CONFIG_DIR=" + SystemCommands.quote(home.path)))
        XCTAssertFalse(outputs.contains("export CUSTOM=" + SystemCommands.quote(base["CUSTOM"]!)))
        XCTAssertFalse(outputs.joined().contains("原来的账号"))
        try cli.code([f.profile.id.uuidString, "--resume", "会话 ID"])
        XCTAssertEqual(executions.count, 1)
        XCTAssertEqual(executions[0].0, executable)
        XCTAssertEqual(executions[0].1, ["--resume", "会话 ID"])
        XCTAssertEqual(executions[0].2["CUSTOM"], base["CUSTOM"])
        XCTAssertEqual(executions[0].2["CLAUDE_CONFIG_DIR"], home.path)
        XCTAssertFalse(executions[0].2.values.contains("原来的账号"))
        outputs = []
        try cli.env(["claude/default"])
        XCTAssertFalse(outputs.contains { $0.hasPrefix("unset ") })
        XCTAssertTrue(outputs.isEmpty)
    }

    func testProfileCommandsRenameDefaultsMoveValidateColorsAndPrintPaths() async throws {
        let f = try ControllerFixture()
        var lines: [String] = []
        let cli = CLICommands(store: f.files.store, locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }),
                              controller: f.controller, environment: [:], output: { lines.append($0) })
        try await cli.run(["rename", "claude/default", "日常"])
        try await cli.run(["color", "claude/default", "blue"])
        try await cli.run(["move", "claude/default", "down"])
        let profiles = try f.files.store.load().filter { $0.client == .claude }
        XCTAssertEqual(profiles.last?.name, "日常")
        XCTAssertEqual(profiles.last?.color, 1)
        try cli.path(["claude/default", "--home"])
        XCTAssertEqual(lines.last, f.files.paths.userHome.appendingPathComponent(".claude").path)
        try cli.list(["--json"])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines.last!.utf8)) as? [[String: Any]])
        XCTAssertTrue(rows.contains { $0["name"] as? String == "日常" && $0["homeDirectory"] as? String == f.files.paths.userHome.appendingPathComponent(".claude").path })
        XCTAssertThrowsError(try cli.color([f.profile.id.uuidString, "不存在的颜色"]))
        XCTAssertThrowsError(try cli.move([f.profile.id.uuidString, "0"]))
        XCTAssertThrowsError(try cli.targets(["--all", "invalid"]))
        try cli.version([])
        XCTAssertFalse(lines.last?.isEmpty ?? true)
    }

    func testDeleteRequiresConfirmationAndUsesOnlyInjectedTemporaryTrash() async throws {
        let f = try ControllerFixture()
        let cli = CLICommands(store: f.files.store, locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }),
                              controller: f.controller, environment: [:], confirm: { prompt in
            XCTAssertTrue(prompt.contains("登录信息和本机会话")); XCTAssertTrue(prompt.contains("终端")); return false
        })
        do { try await cli.delete([f.profile.id.uuidString]); XCTFail("未确认不能删除") } catch {}
        XCTAssertTrue(f.files.fm.fileExists(atPath: f.files.store.managedRoot(for: f.profile).path))
        try await cli.delete([f.profile.id.uuidString, "--yes"])
        XCTAssertFalse(try f.files.store.load().contains { $0.id == f.profile.id })
        XCTAssertTrue(try String(contentsOf: f.files.paths.systemCalls, encoding: .utf8).contains("trash"))
    }

    func testCLIForwardsAndWaitsForManagerReplyWithoutLaunchingAnApp() async throws {
        let f = try ControllerFixture(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
        let lock = try f.files.store.acquireManagerLock()
        var received: [ManagerControlRequest] = [], lines: [String] = []
        let stop = bus.observeRequests(root: f.files.paths.support) { request in received.append(request); return ManagerControlReply(request: request, result: "已受理") }
        defer { stop(); withExtendedLifetime(lock) {} }
        let cli = CLICommands(store: f.files.store, locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }),
                              controller: f.controller, environment: [:], output: { lines.append($0) }, notifications: bus)
        try await cli.run(["login", f.profile.id.uuidString])
        try await cli.run(["update"])
        XCTAssertEqual(received.map(\.command), [.login, .update])
        XCTAssertEqual(received.first?.arguments, [f.profile.id.uuidString])
        XCTAssertEqual(lines, ["已受理", "已受理"])
        XCTAssertEqual(f.workspace.launches, 0)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }

    func testGroupCommandsListCopySeedJoinLeaveAndDelete() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) },
                              confirm: { _ in false }, accountLaunchers: f.launchers)
        try await cli.run(["group", "create", "codex", "团队"])
        let group = try XCTUnwrap(f.store.loadGroups().first)
        XCTAssertTrue(lines.joined().contains(group.id.uuidString))
        try await cli.run(["group", "set", p.id.uuidString, "团队"])
        try await cli.run(["list"])
        XCTAssertTrue(lines.contains { $0.contains("codex/工作") && $0.contains("团队") })
        try await cli.run(["group", "list"])
        XCTAssertTrue(lines.contains { $0.contains("1 个成员") })
        do { try await cli.run(["group", "delete", "codex", "团队", "--yes"]); XCTFail("不能删除有成员的分组") } catch {}
        try await cli.run(["group", "set", p.id.uuidString, "none"])
        do { try await cli.run(["group", "delete", "codex", "团队"]); XCTFail("未确认不能删除") } catch {}
        try await cli.run(["group", "delete", "codex", "团队", "--yes"])
        XCTAssertTrue(try f.store.loadGroups().isEmpty)
        XCTAssertFalse(f.files.fm.fileExists(atPath: f.accounts.groupRoot(group).path))
    }
    func testDuplicateCLIValidatesFlagsAndRequiresExplicitQuit() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        let old = f.running(p); f.workspace.removeOnTerminate = true
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        do { try await cli.run(["duplicate", p.id.uuidString, "拒绝"]); XCTFail("必须要求 --quit") } catch { XCTAssertTrue(error.localizedDescription.contains("--quit")) }
        try await cli.run(["duplicate", p.id.uuidString, "成功", "--quit"])
        XCTAssertTrue(try f.store.load().contains { $0.name == "成功" && $0.id != p.id })
        XCTAssertEqual(f.workspace.terminations, [old.identity]); XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertTrue(lines.joined().contains("同一个 Claude 账号"))
        do { try await cli.run(["duplicate", p.id.uuidString, "无效", "--unknown"]); XCTFail("无效参数必须拒绝") } catch {}
    }
    func testStandaloneClaudeLoginRefusesOtherWindowsButAllowsOnlyTarget() async throws {
        let f = try AppModelFixture(), p = try f.profile(), other = try f.profile(.claude, "另一个")
        _ = f.running(other)
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        do { try await cli.run(["login", p.id.uuidString]); XCTFail("其他 Claude 窗口存在时应要求应用") }
        catch { XCTAssertTrue(error.localizedDescription.contains("请先打开 Multi-run")) }
        XCTAssertEqual(f.workspace.launches, 0)
        f.workspace.applications.removeAll()
        try await cli.run(["login", p.id.uuidString])
        XCTAssertEqual(f.workspace.launches, 1)
        XCTAssertTrue(lines.joined().contains("窗口里登录"))
    }
    func testRunningManagerLoginForwardsWithoutOpeningAClientLocally() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        let bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.files.paths.systemCalls)), lock = try f.store.acquireManagerLock()
        var requests: [ManagerControlRequest] = []
        let stop = bus.observeRequests(root: f.store.paths.support) { request in requests.append(request); return ManagerControlReply(request: request) }
        defer { stop(); withExtendedLifetime(lock) {} }
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], notifications: bus, accountLaunchers: f.launchers)
        try await cli.run(["login", p.id.uuidString])
        XCTAssertEqual(requests.map(\.command), [.login]); XCTAssertEqual(requests.first?.arguments, [p.id.uuidString])
        XCTAssertEqual(f.workspace.launches, 0)
    }
    func testOccupiedCodexLoginPortAndOpenFilesFailureReachCLI() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let port = LoginPort(system: RecordingLoginPortSystem(recorder: SystemCallRecorder(file: f.files.paths.systemCalls), occupied: [1455]))
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], accountLaunchers: f.launchers, loginPort: port)
        do { try await cli.run(["login", p.id.uuidString]); XCTFail("端口占用不能打开") } catch { XCTAssertTrue(error.localizedDescription.contains("另一个 Codex")) }
        XCTAssertEqual(f.workspace.launches, 0)
        f.openFiles.users = [OpenFileProcess(pid: 500, name: "合成编辑器")]
        do { try await cli.run(["remove", p.id.uuidString]); XCTFail("目录占用不能移除") } catch { XCTAssertTrue(error.localizedDescription.contains("合成编辑器（500）")) }
        XCTAssertTrue(try f.store.load().contains { $0.id == p.id })
    }

    func testE2EProfileActionsCompilesWithoutExecutingIt() throws {
        let f = try Fixture()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let binary = f.root.appendingPathComponent("ProfileActions")
        let process = Process()
        process.executableURL = root.appendingPathComponent("Tests/FakeClient/build-profile-actions.sh")
        process.arguments = [binary.path, Bundle(for: Self.self).bundleURL.deletingLastPathComponent().path]
        let error = Pipe()
        process.standardOutput = FileHandle.nullDevice; process.standardError = error
        try process.run()
        let diagnostic = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: diagnostic, as: UTF8.self))
        XCTAssertFalse(String(decoding: diagnostic, as: UTF8.self).contains("warning:"))
        XCTAssertTrue(f.fm.isExecutableFile(atPath: binary.path))
    }

    func testCLIFlushesDockRestorationBeforeReturning() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.toggleDock(p)
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in }, accountLaunchers: f.launchers)
        try await cli.run(["rename", p.id.uuidString, "新名称"])
        let app = try XCTUnwrap(f.launchers.applications[p.id])
        XCTAssertFalse(f.launchers.dock.hasPendingRestore)
        XCTAssertTrue(f.dockSystem.entries!.contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true })
    }

    func testEnvPrintsOnlyAccountEditsAndDefaultPrintsNothing() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: ["PATH": "/synthetic", "CUSTOM_SECRET": "never-print"], output: { lines.append($0) }, accountLaunchers: f.launchers)
        try await cli.run(["env", p.id.uuidString])
        XCTAssertEqual(lines.count, 2)
        XCTAssertFalse(lines.joined().contains("never-print")); XCTAssertFalse(lines.joined().contains("export PATH="))
        lines = []; try await cli.run(["env", "claude/default"])
        XCTAssertTrue(lines.isEmpty)
    }
}

extension CLICommandsTests {
    func testUpdateCheckIsLocalAndReadOnlyEvenWithRunningManagerAndHeldUpdateLock() async throws {
        for scenario in ["new", "current", "error"] {
            let f = try AppModelFixture(), r = try UpdateTestRig()
            let manager = try f.store.acquireManagerLock()
            let updateLock = try FileLock(url: r.support.appendingPathComponent("update.lock"))
            let bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
            let stop = bus.observeRequests(root: f.files.paths.support) { request in
                XCTFail("--check 不能转交应用")
                return ManagerControlReply(request: request, result: "错误的转交")
            }
            defer { stop() }
            if scenario == "current" {
                let release = UpdateRelease(version: "1.0.0", archive: URL(string: "https://github.com/TTsWorld/multi-run/releases/download/v1.0.0/MultiRun-1.0.0.zip")!, signature: URL(string: "https://github.com/TTsWorld/multi-run/releases/download/v1.0.0/MultiRun-1.0.0.zip.sig")!)
                r.payload.feed = try UpdateTestRig.feed(release, size: 1)
            }
            r.payload.failFeed = scenario == "error"
            let before = try tree(r.support), preferences = r.updater.preferences
            var printed: [String] = []
            let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { printed.append($0) }, notifications: bus, updater: r.updater, accountLaunchers: f.launchers)
            do {
                try await cli.run(["update", "--check"])
                XCTAssertNotEqual(scenario, "error")
                XCTAssertTrue(printed.last?.contains(scenario == "new" ? "可以更新" : "已是最新") == true)
            } catch { XCTAssertEqual(scenario, "error"); XCTAssertTrue(error.localizedDescription.contains("下载失败")) }
            XCTAssertEqual(try tree(r.support), before)
            XCTAssertEqual(r.updater.preferences, preferences)
            XCTAssertNil(r.updater.outcome)
            withExtendedLifetime((manager, updateLock)) {}
        }
    }
    func testFailedUpdateThrowsInsteadOfPrintingSuccessfulCommandResult() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig(); r.payload.failFeed = true
        var printed: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { printed.append($0) }, updater: r.updater, accountLaunchers: f.launchers)
        do { try await cli.run(["update"]); XCTFail("失败必须交给命令行入口返回非零") }
        catch { XCTAssertTrue(error.localizedDescription.contains("下载失败")) }
        XCTAssertTrue(printed.isEmpty)
    }
}

extension CLICommandsTests {
    func testGroupNamesAndPrefixesTakePrecedenceOverIDPrefixesWithoutNumbersOrQualifiedNames() async throws {
        let f = try AppModelFixture()
        let first = try await f.controller.createGroup(client: .codex, name: "原分组", seed: .empty)
        let name = String(first.id.uuidString.prefix(1))
        let named = try await f.controller.createGroup(client: .codex, name: name, seed: .empty)
        let literal = try await f.controller.createGroup(client: .codex, name: "codex/" + name, seed: .empty)
        let number = name == "1" ? "2" : "1"
        let numeric = try await f.controller.createGroup(client: .codex, name: number + " 项目", seed: .empty)
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in }, accountLaunchers: f.launchers)
        XCTAssertEqual(try cli.selectedGroup(name, client: .codex), named)
        XCTAssertEqual(try cli.selectedGroup("codex/" + name, client: .codex), named)
        XCTAssertEqual(try cli.selectedGroup("codex/codex/" + name, client: .codex), literal)
        XCTAssertEqual(try cli.selectedGroup("原", client: .codex), first)
        XCTAssertEqual(try cli.selectedGroup(number, client: .codex), numeric)
        XCTAssertEqual(try cli.selectedGroup(first.id.uuidString, client: .codex), first)
        let second = try await f.controller.createGroup(client: .codex, name: "原来的另一组", seed: .empty)
        XCTAssertThrowsError(try cli.selectedGroup("原", client: .codex)) { error in
            XCTAssertTrue(error.localizedDescription.contains(first.name)); XCTAssertTrue(error.localizedDescription.contains(second.name))
        }
        let prefix = try await f.controller.createGroup(client: .codex, name: first.id.uuidString + " 开头", seed: .empty)
        XCTAssertEqual(try cli.selectedGroup(first.id.uuidString, client: .codex), prefix)
    }
}

extension CLICommandsTests {
    func testListTextAndJSONFollowPanelOrderAndTextIncludesNumberAndColor() async throws {
        let f = try AppModelFixture(), codex = try f.profile(.codex, "先创建"), claude = try f.profile(.claude, "后创建")
        try f.store.setColor(claude, to: 3); try f.store.setColor(codex, to: 5)
        let group = try await f.controller.createGroup(client: .codex, name: "团队", seed: .empty)
        _ = try await f.controller.changeGroup(codex, to: .group(group.id))
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        try await cli.run(["list"])
        let columns = lines.map { $0.components(separatedBy: "\t") }
        XCTAssertEqual(columns.count, 4)
        XCTAssertTrue(columns.allSatisfy { $0.count == 6 })
        guard columns.allSatisfy({ $0.count == 6 }) else { return }
        XCTAssertEqual(columns.map { $0[0] }, ["1", "2", "3", "4"])
        XCTAssertEqual(columns.map { $0[1] }, ["claude/default", "claude/后创建", "codex/default", "codex/先创建"])
        XCTAssertEqual(columns.map { $0[2] }, ["橙", "紫", "橙", "青"])
        XCTAssertEqual(columns.map { $0[3] }, Array(repeating: "未运行", count: 4))
        XCTAssertEqual(columns.last?[4], "团队")
        let ids = columns.map { $0[5] }
        for (number, id) in ids.enumerated() { XCTAssertEqual(try cli.profile(String(number + 1)).id.uuidString, id) }
        XCTAssertEqual(Profile.panelOrder(f.model.profiles, groups: f.model.groups).map(\.id.uuidString), ids)
        try await cli.run(["list", "--json"])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines.last!.utf8)) as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ids)
        XCTAssertEqual(rows.compactMap { $0["color"] as? Int }, [0, 3, 0, 5])
    }
    func testMoveUsesListNumbersAndRejectsOtherClientsWithTheirAvailableRange() async throws {
        let f = try AppModelFixture(), a = try f.profile(.claude, "甲"), b = try f.profile(.codex, "乙"), c = try f.profile(.codex, "丙")
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in }, accountLaunchers: f.launchers)
        try await cli.run(["move", c.id.uuidString, "3"])
        XCTAssertEqual(try f.store.load().filter { $0.client == .codex }.map(\.id), [c.id, Profile.system(.codex).id, b.id])
        for number in ["0", "2", "6"] {
            do { try await cli.run(["move", c.id.uuidString, number]); XCTFail("只能移到 Codex 段") }
            catch { XCTAssertTrue(error.localizedDescription.contains("3 到 5")) }
        }
        try await cli.run(["move", "3", "5"])
        XCTAssertEqual(try cli.profile("5").id, c.id)
        XCTAssertEqual(try cli.profile("2").id, a.id)
        do { try await cli.run(["move", a.id.uuidString, "3"]); XCTFail("不能跨客户端") }
        catch { XCTAssertTrue(error.localizedDescription.contains("1 到 2")) }
    }
    func testCommandAliasesExecuteTheCorrespondingAccountAndControlCommands() async throws {
        let f = try AppModelFixture(), claude = try f.profile(), codex = try f.profile(.codex)
        let bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.files.paths.systemCalls)), lock = try f.store.acquireManagerLock()
        var requests: [ManagerControlRequest] = [], lines: [String] = []
        let stop = bus.observeRequests(root: f.files.paths.support) { request in requests.append(request); return ManagerControlReply(request: request, result: "已受理") }
        defer { stop(); withExtendedLifetime(lock) {} }
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, notifications: bus, accountLaunchers: f.launchers)
        try await cli.run(["ls"])
        let listed = lines; lines = []
        try await cli.run(["list"]); XCTAssertEqual(lines, listed)
        try await cli.run(["new", "codex", "新配置"])
        XCTAssertTrue(try f.store.load().contains { $0.client == .codex && $0.name == "新配置" })
        let process = f.running(claude); f.workspace.removeOnTerminate = true
        try await cli.run(["close", claude.id.uuidString])
        XCTAssertTrue(f.workspace.terminations.contains(process.identity))
        try await cli.run(["signin", codex.id.uuidString])
        try await cli.run(["dup", codex.id.uuidString, "复制"])
        let copy = try XCTUnwrap(f.store.load().first { $0.name == "复制" })
        try await cli.run(["rm", copy.id.uuidString])
        XCTAssertFalse(try f.store.load().contains { $0.id == copy.id })
        XCTAssertTrue(f.files.fm.fileExists(atPath: f.store.managedRoot(for: copy).path))
        try await cli.run(["mv", codex.id.uuidString, "3"])
        XCTAssertEqual(try cli.profile("3").id, codex.id)
        try await cli.run(["upgrade"])
        XCTAssertEqual(requests.map(\.command), [.login, .update])
        XCTAssertEqual(requests.first?.arguments, [codex.id.uuidString])
    }
    func testHelpPrintsUsageAndAliasLineWithZeroExitCode() throws {
        let f = try Fixture(), process = Process(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("multirun")
        process.arguments = ["help"]
        process.environment = ["MULTIRUN_HOME": f.root.path, "HOME": f.paths.userHome.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = stdout; process.standardError = stderr
        try process.run()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, errors)
        XCTAssertTrue(output.contains("multirun list [--json]")); XCTAssertTrue(output.contains("multirun help"))
        let last = try XCTUnwrap(output.split(separator: "\n").last)
        for alias in ["ls", "new", "close", "signin", "dup", "rm", "mv", "upgrade"] { XCTAssertTrue(last.contains(alias), alias) }
        XCTAssertFalse(output.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("multirun ls") })
    }
}

extension CLICommandsTests {
    func testUpdateCheckWithoutPublicKeyFailsWithoutPrintingOrWritingUpdateRecords() async throws {
        let f = try AppModelFixture(), target = try f.files.app("Manager", bundle: "dev.multirun.app")
        var output: [String] = []
        let before = try tree(f.files.paths.support)
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { output.append($0) },
                              target: target, accountLaunchers: f.launchers)
        do { try await cli.run(["update", "--check"]); XCTFail("没有公钥无法检查，必须返回命令失败") }
        catch { XCTAssertTrue(error.localizedDescription.contains("公钥")); XCTAssertTrue(error.localizedDescription.contains("下载页")) }
        XCTAssertTrue(output.isEmpty); XCTAssertEqual(try tree(f.files.paths.support), before)
    }
}

extension CLICommandsTests {
    func testRemoveAndDeleteRefusePrefixesSoRepeatingThemCannotHitASimilarProfile() async throws {
        let f = try AppModelFixture(), work = try f.profile(.codex, "工作"), copy = try f.profile(.codex, "工作 副本")
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in }, accountLaunchers: f.launchers)
        try await cli.run(["delete", "工作", "--yes"])
        XCTAssertFalse(try f.store.load().contains { $0.id == work.id })
        for args in [["delete", "工作", "--yes"], ["remove", "工作"], ["delete", "codex/工", "--yes"]] {
            do { try await cli.run(args); XCTFail("名称开头不能用于移除和删除") }
            catch {
                XCTAssertTrue(error.localizedDescription.contains("完整名称"), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains("codex/工作 副本"), error.localizedDescription)
            }
        }
        for command in ["delete", "remove"] {
            do { try await cli.run([command, String(copy.id.uuidString.prefix(13))]); XCTFail("ID 开头不能用于移除和删除") }
            catch { XCTAssertTrue(error.localizedDescription.contains("完整 ID"), error.localizedDescription) }
        }
        XCTAssertTrue(try f.store.load().contains { $0.id == copy.id })
        try await cli.run(["delete", copy.id.uuidString.lowercased(), "--yes"])
        XCTAssertFalse(try f.store.load().contains { $0.id == copy.id })
    }

    func testGroupDeleteTakesOnlyCompleteNamesAndAcceptsTheListedForm() async throws {
        let f = try AppModelFixture()
        let team = try await f.controller.createGroup(client: .codex, name: "团队", seed: .empty)
        let other = try await f.controller.createGroup(client: .codex, name: "团队 副本", seed: .empty)
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in }, accountLaunchers: f.launchers)
        try await cli.run(["group", "delete", "codex", "codex/团队", "--yes"])
        XCTAssertEqual(try f.store.loadGroups(), [other])
        for selector in ["团队", "codex/团", String(other.id.uuidString.prefix(13)), team.id.uuidString] {
            do { try await cli.run(["group", "delete", "codex", selector, "--yes"]); XCTFail("只接受完整名称和完整 ID") }
            catch { XCTAssertTrue(error.localizedDescription.contains("完整名称"), error.localizedDescription) }
        }
        XCTAssertEqual(try f.store.loadGroups(), [other])
        try await cli.run(["group", "delete", "codex", other.id.uuidString, "--yes"])
        XCTAssertTrue(try f.store.loadGroups().isEmpty)
    }

    func testDeleteConfirmationNamesTheClient() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        var prompts: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in },
                              confirm: { prompts.append($0); return false }, accountLaunchers: f.launchers)
        do { try await cli.run(["delete", p.id.uuidString]); XCTFail("未确认不能删除") } catch {}
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(prompts.first?.contains("codex/工作") == true, prompts.joined())
    }

    func testChangingCommandsReportTheProfileTheyActuallySelected() async throws {
        let f = try AppModelFixture(), _ = try f.profile(.codex, "来源"), p = try f.profile(.codex, "工作台")
        _ = try await f.controller.createGroup(client: .codex, name: "团队", seed: .empty)
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        func run(_ args: [String], reports expected: [String]) async throws {
            lines = []
            try await cli.run(args)
            for text in expected { XCTAssertTrue(lines.joined(separator: "\n").contains(text), "\(args)：\(lines)") }
        }
        try await run(["rename", "工作", "研发"], reports: ["codex/工作台", "研发"])
        try await run(["color", "研", "teal"], reports: ["codex/研发", "青"])
        XCTAssertEqual(try f.store.load().first { $0.id == p.id }?.color, 5)
        try await run(["color", "研", "orange"], reports: ["橙"])
        try await run(["color", "研", "cyan"], reports: ["青"])
        try await run(["move", "研", "up"], reports: ["codex/研发", "序号是 3"])
        try await run(["group", "set", "研", "codex/团队"], reports: ["codex/研发", "团队"])
        try await run(["group", "set", "研", "default"], reports: ["codex/研发", "默认账号"])
        try await run(["group", "set", "研", "none"], reports: ["codex/研发", "未分组"])
        _ = f.running(p); f.workspace.removeOnTerminate = true
        try await run(["quit", "研"], reports: ["已退出 codex/研发"])
        try await run(["quit", "研"], reports: ["codex/研发 没有在运行"])
        try await run(["remove", "研发"], reports: ["移除 codex/研发", "数据还留着。要找回，在应用里点 ⋯ → 从其他工具导入。"])
        try await run(["delete", "来源", "--yes"], reports: ["删除 codex/来源"])
    }

    func testQuitSucceedsWhenFilesStayBusyButFailsWhileTheClientKeepsRunning() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        _ = f.running(p)
        f.openFiles.users = [OpenFileProcess(pid: 77, name: "git")]
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        do { try await cli.run(["quit", p.id.uuidString]); XCTFail("主进程没退出要算失败") }
        catch { XCTAssertTrue(error.localizedDescription.contains("客户端仍在运行")) }
        XCTAssertTrue(lines.isEmpty)
        f.workspace.removeOnTerminate = true
        let start = f.clock.value
        try await cli.run(["quit", p.id.uuidString])
        XCTAssertEqual(lines, ["已退出 codex/工作。"])
        XCTAssertGreaterThanOrEqual(f.clock.value.timeIntervalSince(start), 10)
        XCTAssertLessThan(f.clock.value.timeIntervalSince(start), 11)
    }
}

extension CLICommandsTests {
    func testCopyingCommandsNameTheSourceTheyActuallySelected() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex, "工作台")
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        try await cli.run(["duplicate", "工作", "副本"])
        let copy = try XCTUnwrap(f.store.load().first { $0.name == "副本" })
        XCTAssertEqual(Array(lines.prefix(2)), ["codex/副本\t\(copy.id.uuidString)", "来源：codex/工作台"])
        for (name, selector, source) in [("团队", p.id.uuidString, "codex/工作台"), ("默认组", "default", "codex/default")] {
            lines = []
            try await cli.run(["group", "create", "codex", name, "--from", selector])
            let group = try XCTUnwrap(f.store.loadGroups().first { $0.name == name })
            XCTAssertEqual(lines, ["codex/\(name)\t\(group.id.uuidString)", "来源：\(source)"])
        }
    }

    func testGroupDeleteNamesTheClientInThePromptAndReportsWhatWasDeleted() async throws {
        let f = try AppModelFixture()
        _ = try await f.controller.createGroup(client: .codex, name: "团队", seed: .empty)
        var lines: [String] = [], prompts: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) },
                              confirm: { prompts.append($0); return true }, accountLaunchers: f.launchers)
        try await cli.run(["group", "delete", "codex", "团队"])
        XCTAssertTrue(prompts.first?.contains("“codex/团队”") == true, prompts.joined())
        XCTAssertEqual(lines, ["已删除分组 codex/团队。"])
    }

    func testQuitAllListsOnlyProfilesThatWereRunning() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        try await cli.run(["quit", "--all"])
        XCTAssertEqual(lines, ["没有正在运行的分身。"])
        _ = f.running(p)
        lines = []
        do { try await cli.run(["quit", "--all"]); XCTFail("主进程没退出要算失败") } catch {}
        XCTAssertTrue(lines.isEmpty, lines.joined())
        f.workspace.removeOnTerminate = true
        try await cli.run(["quit", "--all"])
        XCTAssertEqual(lines, ["已退出 claude/工作。"])
    }

    func testDeleteWithoutConfirmationRefusesNumbersButAcceptsNumericNames() async throws {
        let f = try AppModelFixture(), first = try f.profile(.claude, "甲"), second = try f.profile(.claude, "乙"), numbered = try f.profile(.codex, "9")
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in },
                              confirm: { _ in true }, accountLaunchers: f.launchers)
        for number in ["2", "99"] {
            do { try await cli.run(["delete", number, "--yes"]); XCTFail("带 --yes 不能用序号") }
            catch {
                XCTAssertTrue(error.localizedDescription.contains("删除后序号会变"), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains("名称或完整 ID"), error.localizedDescription)
            }
        }
        XCTAssertTrue(try f.store.load().contains { $0.id == first.id })
        _ = try f.profile(.codex, "备用配置")
        for selector in ["备用", "不存在"] {
            do { try await cli.run(["delete", selector, "--yes"]); XCTFail("没有写完整名称") }
            catch {
                XCTAssertTrue(error.localizedDescription.contains("要写完整名称或完整 ID"), error.localizedDescription)
                XCTAssertFalse(error.localizedDescription.contains("序号"), error.localizedDescription)
            }
        }
        try await cli.run(["delete", "9", "--yes"])
        XCTAssertFalse(try f.store.load().contains { $0.id == numbered.id })
        try await cli.run(["delete", "2"])
        XCTAssertFalse(try f.store.load().contains { $0.id == first.id })
        XCTAssertTrue(try f.store.load().contains { $0.id == second.id })
    }
}
