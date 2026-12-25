import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore

@MainActor
final class ImportScannerTests: XCTestCase {
    func testIsolationReadsOnlySyntheticPreferencesAndSyntheticZshrc() throws {
        let f = try Fixture(), store = f.store
        let data = try f.directory("legacy/data")
        let preferences = try f.directory("user/Library/Preferences").appendingPathComponent("me.somalabs.multiclaude.plist")
        let bytes = try JSONSerialization.data(withJSONObject: [["name": "来自临时偏好设置", "dir": data.path]])
        try PropertyListSerialization.data(fromPropertyList: ["profiles": bytes], format: .xml, options: 0).write(to: preferences)
        let before = try tree(f.root)
        let candidates = ImportScanner(paths: f.paths).scan(existing: [], store: store)
        XCTAssertEqual(candidates.map(\.name), ["来自临时偏好设置"])
        XCTAssertEqual(try tree(f.root), before)
        try f.fm.removeItem(at: preferences)
        XCTAssertTrue(ImportScanner(paths: f.paths).scan(existing: [], store: store).isEmpty)
    }

    func testAliasLexerExpandsHomeQuotesAndTwoFormsOfDirectoryWithoutExecutingCommands() throws {
        let f = try Fixture(), store = f.store
        let a = try f.directory("user/数据 空格"), b = try f.directory("user/codex/data"), home = try f.directory("user/codex/home")
        let source = """
        alias open-claude-工作='open -n -a Claude --args --user-data-dir="$HOME/数据 空格"'
        alias codex-old='open -n -a ChatGPT --env CODEX_HOME=~/codex/home --args --user-data-dir ~/codex/data'
        alias ignored='open -a Codex --args --user-data-dir ~/codex/data'
        alias malicious='open -a Claude --args --user-data-dir=$(touch /should-not-exist)'
        alias not-open='print never-executed'
        """
        try Data(source.utf8).write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
        let before = try tree(f.root)
        let scanned = ImportScanner(paths: f.paths).scan(existing: [], store: store)
        XCTAssertEqual(scanned.count, 2)
        XCTAssertEqual(scanned.first { $0.client == .claude }?.data.path, a.path)
        XCTAssertEqual(scanned.first { $0.client == .codex }?.data.path, b.path)
        XCTAssertEqual(scanned.first { $0.client == .codex }?.home?.path, home.path)
        XCTAssertEqual(try tree(f.root), before)
    }

    func testCodexImportRejectsDefaultUsedAndAliasedHomeAtScanAndCommit() throws {
        let f = try Fixture(), store = f.store
        let used = try store.create(client: .codex, name: "已使用")
        let usedHome = try XCTUnwrap(store.directories(for: used).home)
        let defaultHome = try f.directory("user/.codex")
        let uniqueHome = try f.directory("external-home")
        let alias = f.root.appendingPathComponent("aliased-home")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: usedHome)
        let homes = [defaultHome, usedHome, alias, uniqueHome]
        var rows: [[String: Any]] = []
        for (i, home) in homes.enumerated() {
            rows.append(["name": "候选\(i)", "status": "active", "paths": ["userDataDir": try f.directory("external-\(i)").path, "codexHome": home.path]])
        }
        let catalog = try f.directory("user/Library/Application Support/codex-profile-manager").appendingPathComponent("profiles.json")
        try JSONSerialization.data(withJSONObject: rows).write(to: catalog)
        let scanned = ImportScanner(paths: f.paths).scan(existing: try store.load(), store: store)
        XCTAssertEqual(scanned.map { $0.home?.path }, [uniqueHome.path])
        for home in homes.prefix(3) {
            XCTAssertThrowsError(try store.importProfile(client: .codex, name: "拒绝", data: f.directory(UUID().uuidString), home: home))
        }
        _ = try store.importProfile(client: .codex, name: "通过", data: f.directory("valid-data"), home: uniqueHome)
        XCTAssertTrue(ImportScanner(paths: f.paths).scan(existing: try store.load(), store: store).isEmpty)
    }

    func testRecoveryCandidatesAreManagedAndPreserveTheirID() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        try store.removeLocked(p, isRunning: { _ in false })
        let candidates = ImportScanner(paths: f.paths).scan(existing: try store.load(), store: store)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.recoveredProfile?.id, p.id)
        XCTAssertEqual(candidates.first?.recoveredProfile?.origin, .managed)
    }

    func testIsolatedPreferencesCannotFollowLinkOutsideItsRoot() throws {
        let f = try Fixture(), outside = try Fixture()
        let data = try f.directory("data")
        let bytes = try JSONSerialization.data(withJSONObject: [["dir": data.path, "name": "不应读到"]])
        let target = outside.root.appendingPathComponent("preferences.plist")
        try PropertyListSerialization.data(fromPropertyList: ["profiles": bytes], format: .xml, options: 0).write(to: target)
        let directory = try f.directory("user/Library/Preferences")
        try f.fm.createSymbolicLink(at: directory.appendingPathComponent("me.somalabs.multiclaude.plist"), withDestinationURL: target)
        XCTAssertTrue(ImportScanner(paths: f.paths).scan(existing: [], store: f.store).isEmpty)
    }

    func testImportNamesAreNumberedAndMissingClaudeHomeIsKept() throws {
        let f = try Fixture(), store = f.store
        _ = try store.create(client: .claude, name: "工作")
        let first = try store.importProfile(client: .claude, name: "工作", data: f.directory("external-1"))
        let second = try store.importProfile(client: .claude, name: "默认", data: f.directory("external-2"))
        XCTAssertEqual(first.name, "工作 2")
        XCTAssertEqual(second.name, "默认 2")
        let data = try f.directory("legacy")
        let bytes = try JSONSerialization.data(withJSONObject: [["name": "工作", "dir": data.path, "group": "New Team"]])
        let candidates = ImportScanner(paths: MultiRunPaths(home: f.root), multiClaudeProfiles: { bytes }).scan(existing: try store.load(), store: store)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.name, "工作 3")
        XCTAssertEqual(candidates.first?.home?.lastPathComponent, ".claude-new-team")
    }

    func testAllThreeImportSourcesGroupsAndDuplicateFilteringAreReadOnly() throws {
        let f = try Fixture(), store = f.store
        let noGroup = try f.directory("legacy/no-group")
        let grouped = try f.directory("legacy/grouped")
        let personal = try f.directory("legacy/personal")
        _ = try f.directory(".claude-work-team")
        _ = try f.directory(".claude")
        let discovered = try f.directory("Library/Application Support/Claude-旧账号")
        _ = try f.directory("Library/Application Support/Claude-3p")
        let symlink = f.root.appendingPathComponent("Library/Application Support/Claude-符号链接")
        try f.fm.createSymbolicLink(at: symlink, withDestinationURL: discovered)
        let codexData = try f.directory("codex-data"), codexHome = try f.directory("codex-home")
        let manager = try f.directory("Library/Application Support/codex-profile-manager")
        let codex: [String: Any] = ["profiles": [
            ["name": "Codex 导入", "status": "active", "paths": ["userDataDir": codexData.path, "codexHome": codexHome.path]],
            ["name": "停用", "status": "inactive", "paths": ["userDataDir": noGroup.path, "codexHome": codexHome.path]],
            ["name": "不存在", "status": "active", "paths": ["userDataDir": "/not-present", "codexHome": codexHome.path]]
        ]]
        try JSONSerialization.data(withJSONObject: codex).write(to: manager.appendingPathComponent("profiles.json"))
        let multiClaude: [[String: Any]] = [
            ["name": "无组", "dir": noGroup.path], ["name": "分组", "dir": grouped.path, "group": "Work Team"],
            ["name": "个人", "dir": personal.path, "group": "Personal"], ["name": "默认", "dir": ""],
            ["name": "丢失", "dir": "/no-such-directory"]
        ]
        let bytes = try JSONSerialization.data(withJSONObject: multiClaude)
        let before = try tree(f.root)
        let scanner = ImportScanner(paths: MultiRunPaths(home: f.root), multiClaudeProfiles: { bytes })
        let candidates = scanner.scan(existing: [], store: store)
        XCTAssertEqual(candidates.count, 5)
        XCTAssertEqual(candidates.filter { $0.client == .codex }.count, 1)
        XCTAssertNil(candidates.first { $0.name == "无组" }?.home)
        XCTAssertTrue(FileSafety.samePath(try XCTUnwrap(candidates.first { $0.name == "分组" }?.home), f.root.appendingPathComponent(".claude-work-team")))
        XCTAssertTrue(FileSafety.samePath(try XCTUnwrap(candidates.first { $0.name == "个人" }?.home), f.root.appendingPathComponent(".claude")))
        XCTAssertNil(candidates.first { $0.data.path == discovered.path }?.home)
        XCTAssertEqual(try tree(f.root), before)
        let existing = try store.importProfile(client: .claude, name: "已有", data: noGroup)
        XCTAssertEqual(scanner.scan(existing: [existing], store: store).count, 4)
        let alias = f.root.appendingPathComponent("no-group-alias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: noGroup)
        let duplicateBytes = try JSONSerialization.data(withJSONObject: [["dir": noGroup.path], ["dir": alias.path]])
        XCTAssertEqual(ImportScanner(paths: MultiRunPaths(home: f.root), multiClaudeProfiles: { duplicateBytes }).scan(existing: [], store: store).filter { FileSafety.samePath($0.data, noGroup) }.count, 1)
    }

    func testEachCandidateSaysWhichSourceFoundItFirst() throws {
        let f = try Fixture(), store = f.store
        let support = "user/Library/Application Support/"
        let shared = try f.directory(support + "Claude-共有"), listed = try f.directory(support + "Claude-工作")
        let legacy = try f.directory("user/legacy"), aliased = try f.directory("user/aliased")
        let data = try f.directory("user/codex-data"), home = try f.directory("user/codex-home")
        try JSONSerialization.data(withJSONObject: [["name": "助手", "status": "active", "paths": ["userDataDir": data.path, "codexHome": home.path]]])
            .write(to: try f.directory(support + "codex-profile-manager").appendingPathComponent("profiles.json"))
        try Data("""
        alias open-claude-重复='open -n -a Claude --args --user-data-dir="\(listed.path)"'
        alias open-claude-别名='open -n -a Claude --args --user-data-dir="\(aliased.path)"'
        """.utf8).write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
        let removed = try store.create(client: .claude, name: "移除过")
        try store.removeLocked(removed, isRunning: { _ in false })
        let bytes = try JSONSerialization.data(withJSONObject: [["name": "一", "dir": shared.path], ["name": "二", "dir": legacy.path]])
        let found = ImportScanner(paths: f.paths, multiClaudeProfiles: { bytes }).scan(existing: try store.load(), store: store)
        let sources = Dictionary(uniqueKeysWithValues: found.map { ($0.data.lastPathComponent, $0.source.label) })
        XCTAssertEqual(sources, ["Claude-共有": "来自 MultiClaude", "legacy": "来自 MultiClaude", "Claude-工作": "来自目录 Claude-工作",
                                 "aliased": "来自终端别名", "codex-data": "来自 Codex 多开助手", "data": "之前从列表移除的"])
    }

    func testBrokenSourcesAreIndependentAndScanIsExplicit() throws {
        let f = try Fixture(), store = f.store
        let discovered = try f.directory("Library/Application Support/Claude-可导入")
        let manager = try f.directory("Library/Application Support/codex-profile-manager")
        try Data("损坏 JSON".utf8).write(to: manager.appendingPathComponent("profiles.json"))
        var reads = 0
        let scanner = ImportScanner(paths: MultiRunPaths(home: f.root), multiClaudeProfiles: { reads += 1; return Data("bad".utf8) })
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(scanner.scan(existing: [], store: store).map(\.data.path), [discovered.path])
        XCTAssertEqual(reads, 1)
        let missingSupport = try f.directory("fresh-home")
        let data = try f.directory("valid-multiclaude")
        let bytes = try JSONSerialization.data(withJSONObject: [["name": "有效", "dir": data.path]])
        let valid = ImportScanner(paths: MultiRunPaths(home: missingSupport), multiClaudeProfiles: { bytes }).scan(existing: [], store: store)
        XCTAssertEqual(valid.map(\.data.path), [data.path])
    }

    func testGroupSlugMatchesMultiClaudeAndNilHomeRemainsNil() {
        XCTAssertEqual(ImportScanner.groupSlug("  Wórk / Team  "), "work-team")
        XCTAssertEqual(ImportScanner.groupSlug("Personal"), "personal")
        XCTAssertEqual(ImportScanner.groupSlug("中文"), "group")
        XCTAssertEqual(ImportScanner.groupSlug("Łódź & Ștefan"), "lodz-stefan")
        XCTAssertEqual(ImportScanner.groupSlug("Şule"), "sule")
    }

    func testLocatorUsesApplicationsThenUserApplicationsThenRegistrationExcludingSupportCopies() throws {
        let f = try Fixture()
        let systemRoot = try f.directory("system-apps"), home = try f.directory("user")
        let systemApp = try f.app("system-apps/Claude")
        let userApp = try f.app("user/Applications/Claude")
        let registered = try f.app("registered/Claude")
        let locator = ClientLocator(home: home, applications: systemRoot, registered: { _ in registered })
        XCTAssertEqual(locator.find(.claude)?.url.path, systemApp.path)
        try f.fm.removeItem(at: systemApp)
        locator.refresh()
        XCTAssertEqual(locator.find(.claude)?.url.path, userApp.path)
        try f.fm.removeItem(at: userApp)
        locator.refresh()
        XCTAssertEqual(locator.find(.claude)?.url.path, registered.path)
        let clone = try f.app("user/Library/Application Support/MultiClaude/Runtimes.noindex/Copy")
        XCTAssertNil(ClientLocator(home: home, applications: systemRoot, registered: { _ in clone }).find(.claude))
        let alias = f.root.appendingPathComponent("SupportAlias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("Library/Application Support"))
        let aliasCopy = alias.appendingPathComponent("MultiClaude/Runtimes.noindex/Copy.app")
        XCTAssertNil(ClientLocator(home: home, applications: systemRoot, registered: { _ in aliasCopy }).find(.claude))
    }

    func testLocatorOverrideReadsBundleIDAndDoesNotFallBackIfInvalid() throws {
        let f = try Fixture()
        let fake = try f.app("Fake", bundle: "test.custom-client")
        let options = DevelopmentOptions(environment: ["MULTIRUN_CODEX_APP": fake.path])
        XCTAssertEqual(ClientLocator(options: options, home: f.root, applications: f.root, registered: { _ in nil }).find(.codex)?.bundleIdentifier, "test.custom-client")
        let missing = DevelopmentOptions(environment: ["MULTIRUN_CLAUDE_APP": f.root.appendingPathComponent("Missing.app").path])
        XCTAssertNil(ClientLocator(options: missing, home: f.root, applications: f.root, registered: { _ in fake }).find(.claude))
    }
}
