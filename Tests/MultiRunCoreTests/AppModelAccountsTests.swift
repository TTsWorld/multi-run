import Darwin
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class AppModelAccountsTests: XCTestCase {
    func testIsolatedRemovalUsesInjectedInspectorAndNamesTheProgram() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        let before = try tree(f.store.managedRoot(for: p))
        f.openFiles.users = [OpenFileProcess(pid: 314, name: "合成终端")]
        await f.model.remove(p)
        XCTAssertTrue(f.files.paths.isIsolated)
        XCTAssertTrue(f.model.notices.contains { $0.contains("合成终端（314）") })
        XCTAssertEqual(try tree(f.store.managedRoot(for: p)), before)
        XCTAssertTrue(f.openFiles.reads.contains { $0.path == f.store.managedRoot(for: p).path })
    }
    func testGroupSeedsOwnershipLinksRemovalAndRecoveryUseRealDataFlow() async throws {
        let f = try AppModelFixture(), source = try f.profile(.codex)
        let home = f.store.ownDirectories(for: source).home!
        try Data("用户规则".utf8).write(to: home.appendingPathComponent("AGENTS.md"))
        try Data("不能共享".utf8).write(to: home.appendingPathComponent("auth.json"))
        try Data("model = 'own'\n".utf8).write(to: home.appendingPathComponent("config.toml"))
        let group = try await f.model.createGroup(.codex, name: "团队", seed: .profile(source))
        let shared = f.store.groupHome(client: .codex, id: group.id)
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("AGENTS.md"), encoding: .utf8), "用户规则")
        XCTAssertFalse(f.files.fm.fileExists(atPath: shared.appendingPathComponent("config.toml").path))
        XCTAssertFalse(f.files.fm.fileExists(atPath: shared.appendingPathComponent("auth.json").path))
        for name in ["rules", "prompts", "skills"] { XCTAssertTrue(f.files.fm.fileExists(atPath: shared.appendingPathComponent(name).path)) }
        XCTAssertEqual(try f.files.fm.attributesOfItem(atPath: shared.deletingLastPathComponent().appendingPathComponent("owner.json").path)[.posixPermissions] as? Int, 0o600)
        _ = try await f.controller.changeGroup(source, to: .group(group.id))
        XCTAssertTrue(try f.files.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path).hasSuffix("/AGENTS.md"))
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("config.toml"), encoding: .utf8), "model = 'own'\n")
        do { try await f.model.deleteGroup(group); XCTFail("有成员的分组不能删除") } catch {}
        f.model.refresh()
        XCTAssertTrue(f.model.profileRuns(.codex).contains { $0.title == "团队" })
        await f.model.remove(try XCTUnwrap(f.store.load().first { $0.id == source.id }))
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("AGENTS.md"), encoding: .utf8), "用户规则")
        XCTAssertEqual(FileSafety.info(home.appendingPathComponent("AGENTS.md"))!.st_mode & S_IFMT, S_IFREG)
        try await f.model.deleteGroup(group)
        XCTAssertFalse(f.files.fm.fileExists(atPath: shared.path))
        let recovered = try f.store.recover(source)
        XCTAssertNil(recovered.group); XCTAssertEqual(recovered.id, source.id)
    }
    func testEmptyAndDefaultSeedsAndDuplicateGroupNames() async throws {
        let f = try AppModelFixture()
        let root = try f.files.directory("user/.claude")
        try Data("{\"synthetic_key\":true}".utf8).write(to: root.appendingPathComponent("settings.json"))
        _ = try f.files.directory("user/.claude/projects")
        let seeded = try await f.model.createGroup(.claude, name: "默认设置副本", seed: .defaultAccount)
        let shared = f.store.groupHome(client: .claude, id: seeded.id)
        XCTAssertTrue(f.files.fm.fileExists(atPath: shared.appendingPathComponent("settings.json").path))
        XCTAssertFalse(f.files.fm.fileExists(atPath: shared.appendingPathComponent("projects").path))
        _ = try await f.model.createGroup(.codex, name: "空白", seed: .empty)
        do { _ = try await f.model.createGroup(.codex, name: "空白", seed: .empty); XCTFail("重名必须失败") } catch {}
        do { _ = try await f.model.createGroup(.claude, name: "默认账号", seed: .empty); XCTFail("保留名称必须失败") } catch {}
    }
    func testClaudeGroupSeedsPointAtTheirOwnCopiedFolders() async throws {
        let f = try AppModelFixture(), source = try f.profile()
        let seeds: [(String, GroupSeed, URL)] = [
            ("默认账号的设置", .defaultAccount, try f.files.directory("user/.claude")),
            ("分身的设置", .profile(source), f.store.ownDirectories(for: source).home!)
        ]
        for (name, seed, origin) in seeds {
            func settings(_ plugins: String) -> String {
                "{\"a\":\"\(plugins)/plugins/x\",\"b\":\"\(origin.path)/hooks/x.sh\",\"c\":\"\(origin.path)/plugins-old/x\"}"
            }
            func files(_ home: String) -> [String: String] {
                ["plugins/known_marketplaces.json": "{\"installLocation\":\"\(home)/plugins/marketplaces/m\"}",
                 "plugins/installed_plugins.json": "{\"installPath\":\"\(home)/plugins/cache/p\"}",
                 "settings.json": settings(home)]
            }
            try f.files.fm.createDirectory(at: origin.appendingPathComponent("plugins"), withIntermediateDirectories: true)
            for (file, text) in files(origin.path) { try Data(text.utf8).write(to: origin.appendingPathComponent(file)) }
            let group = try await f.model.createGroup(.claude, name: name, seed: seed)
            let shared = f.store.groupHome(client: .claude, id: group.id)
            for (file, text) in files(shared.path) {
                XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent(file), encoding: .utf8), text, "\(name) \(file)")
            }
            for (file, text) in files(origin.path) {
                XCTAssertEqual(try Data(contentsOf: origin.appendingPathComponent(file)), Data(text.utf8), "\(name) \(file)")
            }
        }
    }
    func testGroupingRunningProfileIsRejectedAndCodexStartupReconcilesLinks() async throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        let group = try await f.model.createGroup(.codex, name: "团队", seed: .empty)
        _ = try await f.controller.changeGroup(p, to: .group(group.id))
        let current = try XCTUnwrap(f.store.load().first { $0.id == p.id })
        let file = f.store.ownDirectories(for: p).home!.appendingPathComponent("AGENTS.md")
        try f.files.fm.removeItem(at: file)
        _ = try await f.controller.open(current)
        XCTAssertEqual(FileSafety.info(file)!.st_mode & S_IFMT, S_IFLNK)
        do { _ = try await f.controller.changeGroup(current, to: nil); XCTFail("运行时不能改分组") } catch {}
        XCTAssertEqual(try f.store.load().first { $0.id == p.id }?.group, .group(group.id))
    }
    func testDockedLauncherFollowsRenameAndTerminationUsesOneInstance() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.toggleDock(p)
        let dock = f.launchers.dock
        let old = try XCTUnwrap(f.launchers.applications[p.id])
        XCTAssertTrue(try dock.paths().contains(old.standardizedFileURL.path))
        XCTAssertEqual(f.model.edit(try XCTUnwrap(f.model.profiles.first { $0.id == p.id })) { $0.values.launcherName = "专用窗口" }, .saved)
        let renamed = try XCTUnwrap(f.launchers.applications[p.id])
        XCTAssertNotEqual(old.path, renamed.path)
        XCTAssertTrue(dock === f.launchers.dock)
        XCTAssertTrue(dock.hasPendingRestore)
        try f.launchers.prepareForTermination()
        XCTAssertFalse(dock.hasPendingRestore)
        XCTAssertTrue(try dock.paths().contains(renamed.standardizedFileURL.path))
        XCTAssertTrue(f.files.fm.fileExists(atPath: f.store.managedRoot(for: p).path))
    }

    func testGroupSettingsSeedAllowsRunningAndOpenSourceButRequiresOwnership() async throws {
        let f = try AppModelFixture(), source = try f.profile()
        let home = try f.files.directory("user/.claude")
        try Data("{\"key\":true}".utf8).write(to: home.appendingPathComponent("settings.json"))
        f.openFiles.users = [OpenFileProcess(pid: 808, name: "合成终端")]
        _ = f.running(.system(.claude))
        _ = try await f.model.createGroup(.claude, name: "允许复制设置", seed: .defaultAccount)
        try Data("{}".utf8).write(to: f.store.managedRoot(for: source).appendingPathComponent("owner.json"))
        do { _ = try await f.model.createGroup(.claude, name: "归属错误", seed: .profile(source)); XCTFail("应校验来源归属") }
        catch { XCTAssertTrue(error.localizedDescription.contains("归属")) }
        XCTAssertEqual(try f.store.loadGroups().count, 1)
    }

    func testGroupRecordChangesFromAnotherStoreReachTheModelOnRefresh() async throws {
        let f = try AppModelFixture()
        let other = f.files.store, operations = AccountOperations(store: f.files.store, openFiles: AccountsNoOpenFiles())
        let group = try operations.createGroup(client: .claude, name: "命令行新建", seed: .empty)
        XCTAssertEqual(try other.loadGroups().map(\.id), [group.id])
        f.model.refresh()
        XCTAssertEqual(f.model.groups.map(\.id), [group.id])
    }
}
