import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore

@MainActor
final class ImportScannerTests: XCTestCase {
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
        var aliases: [String] = []
        for (i, home) in homes.enumerated() {
            let data = try f.directory("external-\(i)")
            aliases.append("alias codex-\(i)='open -a Codex --env CODEX_HOME=\(home.path) --args --user-data-dir=\(data.path)'")
        }
        try Data(aliases.joined(separator: "\n").utf8).write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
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

    func testImportNamesAreNumberedAndMissingClaudeHomeIsKept() throws {
        let f = try Fixture(), store = f.store
        _ = try store.create(client: .claude, name: "工作")
        let first = try store.importProfile(client: .claude, name: "工作", data: f.directory("external-1"))
        let second = try store.importProfile(client: .claude, name: "默认", data: f.directory("external-2"))
        XCTAssertEqual(first.name, "工作 2")
        XCTAssertEqual(second.name, "默认 2")
        let data = try f.directory("legacy")
        let home = f.root.appendingPathComponent(".claude-new-team")
        _ = try f.directory("user")
        try Data("alias open-claude-工作='open -a Claude --env CLAUDE_CONFIG_DIR=\(home.path) --args --user-data-dir=\(data.path)'".utf8)
            .write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
        let candidates = ImportScanner(paths: f.paths).scan(existing: try store.load(), store: store)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.name, "工作 3")
        XCTAssertEqual(candidates.first?.home?.lastPathComponent, ".claude-new-team")
    }

    func testDirectoryAndAliasDuplicateFilteringAreReadOnly() throws {
        let f = try Fixture(), store = f.store
        let discovered = try f.directory("user/Library/Application Support/Claude-旧账号")
        _ = try f.directory("user/Library/Application Support/Claude-3p")
        let symlink = f.paths.userHome.appendingPathComponent("Library/Application Support/Claude-符号链接")
        try f.fm.createSymbolicLink(at: symlink, withDestinationURL: discovered)
        let noGroup = try f.directory("legacy/no-group")
        let alias = f.root.appendingPathComponent("no-group-alias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: noGroup)
        try Data("""
        alias open-claude-无组='open -a Claude --args --user-data-dir="\(noGroup.path)"'
        alias open-claude-重复='open -a Claude --args --user-data-dir="\(alias.path)"'
        """.utf8).write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
        let before = try tree(f.root)
        let scanner = ImportScanner(paths: f.paths)
        let candidates = scanner.scan(existing: [], store: store)
        XCTAssertEqual(candidates.count, 2)
        XCTAssertNil(candidates.first { $0.name == "无组" }?.home)
        XCTAssertNil(candidates.first { $0.data.path == discovered.path }?.home)
        XCTAssertEqual(try tree(f.root), before)
        let existing = try store.importProfile(client: .claude, name: "已有", data: noGroup)
        XCTAssertEqual(scanner.scan(existing: [existing], store: store).count, 1)
        XCTAssertEqual(candidates.filter { FileSafety.samePath($0.data, noGroup) }.count, 1)
    }

    func testEachCandidateSaysWhichSourceFoundItFirst() throws {
        let f = try Fixture(), store = f.store
        let support = "user/Library/Application Support/"
        _ = try f.directory(support + "Claude-共有")
        let listed = try f.directory(support + "Claude-工作")
        let aliased = try f.directory("user/aliased")
        try Data("""
        alias open-claude-重复='open -n -a Claude --args --user-data-dir="\(listed.path)"'
        alias open-claude-别名='open -n -a Claude --args --user-data-dir="\(aliased.path)"'
        """.utf8).write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
        let removed = try store.create(client: .claude, name: "移除过")
        try store.removeLocked(removed, isRunning: { _ in false })
        let found = ImportScanner(paths: f.paths).scan(existing: try store.load(), store: store)
        let sources = Dictionary(uniqueKeysWithValues: found.map { ($0.data.lastPathComponent, $0.source.label) })
        XCTAssertEqual(sources, ["Claude-共有": "来自目录 Claude-共有", "Claude-工作": "来自目录 Claude-工作",
                                 "aliased": "来自终端别名", "data": "之前从列表移除的"])
    }

    func testMissingSourcesAreIndependentAndScanIsExplicit() throws {
        let f = try Fixture(), store = f.store
        let scanner = ImportScanner(paths: f.paths)
        XCTAssertTrue(scanner.scan(existing: [], store: store).isEmpty)
        let data = try f.directory("valid-external")
        _ = try f.directory("user")
        try Data("alias open-claude-有效='open -a Claude --args --user-data-dir=\(data.path)'".utf8)
            .write(to: f.paths.userHome.appendingPathComponent(".zshrc"))
        XCTAssertEqual(scanner.scan(existing: [], store: store).map(\.data.path), [data.path])
        try f.fm.removeItem(at: f.paths.userHome.appendingPathComponent(".zshrc"))
        let discovered = try f.directory("user/Library/Application Support/Claude-可导入")
        XCTAssertEqual(scanner.scan(existing: [], store: store).map(\.data.path), [discovered.path])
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
        let clone = try f.app("user/Library/Application Support/Other/Runtimes.noindex/Copy")
        XCTAssertNil(ClientLocator(home: home, applications: systemRoot, registered: { _ in clone }).find(.claude))
        let alias = f.root.appendingPathComponent("SupportAlias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("Library/Application Support"))
        let aliasCopy = alias.appendingPathComponent("Other/Runtimes.noindex/Copy.app")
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
