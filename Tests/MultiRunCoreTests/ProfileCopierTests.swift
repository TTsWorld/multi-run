import Darwin
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class ProfileCopierTests: XCTestCase {
    func testCodexAllowlistExcludesAuthenticationAndStateAndRewritesConfig() throws {
        let f = try Fixture(), home = try f.directory("source/home"), data = try f.directory("source/data"), root = try f.directory("profiles")
        let items = ProfileCopier.codexItems.union(["auth.json", "state_5.sqlite", "state_5.sqlite-wal", "logs", "ipc", "unknown"])
        for item in items { try Data(item.utf8).write(to: home.appendingPathComponent(item)) }
        try Data("session = \"\(home.path)/sessions/session.jsonl\"\n".utf8).write(to: home.appendingPathComponent("config.toml"))
        try Data("cookie".utf8).write(to: data.appendingPathComponent("Cookies"))
        let copier = ProfileCopier(openFiles: AccountsNoOpenFiles())
        let target = try copier.copy(ProfileCopySource(client: .codex, data: data, home: home), to: root, folderName: "codex-new") { partial in
            XCTAssertTrue(partial.lastPathComponent.hasPrefix(".partial-"))
            XCTAssertFalse(f.fm.fileExists(atPath: root.appendingPathComponent("codex-new").path))
            try Data("归属证明".utf8).write(to: partial.appendingPathComponent("owner.json"))
        }
        XCTAssertEqual(Set(try f.fm.contentsOfDirectory(atPath: target.appendingPathComponent("home").path)), ProfileCopier.codexItems)
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: target.appendingPathComponent("data").path), [])
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("home/config.toml"), encoding: .utf8), "session = \"\(target.path)/home/sessions/session.jsonl\"\n")
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: root.path), ["codex-new"])
    }

    func testClaudeDefaultAndGroupedCopies() throws {
        let f = try Fixture(), home = try f.directory("source/home"), data = try f.directory("source/data"), root = try f.directory("profiles")
        try Data("登录状态".utf8).write(to: data.appendingPathComponent("Cookies"))
        try Data("\(home.path)/plugins/cache".utf8).write(to: home.appendingPathComponent("settings.json"))
        let json = f.root.appendingPathComponent("default.json")
        try Data("\(home.path)/projects/project".utf8).write(to: json)
        let copier = ProfileCopier(openFiles: AccountsNoOpenFiles())
        let source = ProfileCopySource(client: .claude, data: data, home: home, defaultClaudeJSON: json)
        let copy = try copier.copy(source, to: root, folderName: "claude-new") { _ in }
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("data/Cookies"), encoding: .utf8), "登录状态")
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("home/.claude.json"), encoding: .utf8), copy.path + "/home/projects/project")
        let grouped = try copier.copy(ProfileCopySource(client: .claude, data: data, home: home, grouped: true), to: root, folderName: "grouped") { _ in }
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: grouped.appendingPathComponent("home").path), [])
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("settings.json"), encoding: .utf8), home.path + "/plugins/cache")
    }

    func testFailuresCleanPartialAndLeaveSourceUnchanged() throws {
        let f = try Fixture(), home = try f.directory("source"), root = try f.directory("profiles")
        try Data("内容".utf8).write(to: home.appendingPathComponent("settings.json"))
        let before = try tree(home), source = ProfileCopySource(client: .claude, data: nil, home: home)
        let copiers = [ProfileCopier(tree: CloneTree(clone: { _, _ in throw MultiRunError("磁盘满") }), openFiles: AccountsNoOpenFiles()),
                       ProfileCopier(openFiles: AccountsNoOpenFiles(), move: { _, _ in throw MultiRunError("改名失败") })]
        for copier in copiers {
            XCTAssertThrowsError(try copier.copy(source, to: root, folderName: "new") { _ in })
            XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: root.path), [])
            XCTAssertEqual(try tree(home), before)
        }
        let copier = ProfileCopier(openFiles: AccountsNoOpenFiles())
        XCTAssertThrowsError(try copier.copy(source, to: root, folderName: "new") { _ in throw MultiRunError("归属失败") })
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: root.path), [])
        XCTAssertThrowsError(try copier.copy(source, to: root, folderName: "../escape") { _ in })
    }

    func testBusyDirectoriesAndCleanupOnlyUnusedUUIDPartials() throws {
        let f = try Fixture(), home = try f.directory("source"), root = try f.directory("profiles")
        let busy = try f.directory("profiles/.partial-\(UUID().uuidString)"), unused = try f.directory("profiles/.partial-\(UUID().uuidString)")
        let invalid = try f.directory("profiles/.partial-user"), normal = try f.directory("profiles/normal")
        let symlink = root.appendingPathComponent(".partial-\(UUID().uuidString)")
        try f.fm.createSymbolicLink(atPath: symlink.path, withDestinationPath: home.path)
        let copier = ProfileCopier(openFiles: AccountsNoOpenFiles(users: { url in
            url.path == home.path || url.path == busy.path ? [OpenFileProcess(pid: 42, name: "终端")] : []
        }))
        XCTAssertThrowsError(try copier.copy(ProfileCopySource(client: .claude, data: home, home: nil), to: root, folderName: "new") { _ in })
        XCTAssertEqual(try copier.cleanupPartials(in: root).map(\.path), [unused.path])
        for url in [busy, invalid, normal, symlink] { XCTAssertTrue(try FileSafety.exists(url)) }
    }

    func testReferencesOwnAndGroupLinksFollowNewCopyRules() throws {
        let f = try Fixture(), home = try f.directory("source/home"), own = try f.directory("source/own"), root = try f.directory("profiles"), group = try f.directory("group")
        let instructions = try f.directory("source/home/custom").appendingPathComponent("instructions.md")
        try Data("合成指令".utf8).write(to: instructions)
        for name in ["auth.json", "state.sqlite", "memories"] { try Data("不应复制".utf8).write(to: home.appendingPathComponent(name)) }
        let plugin = try f.directory("source/home/plugins/data"), pluginSettings = home.appendingPathComponent("plugins/settings.json")
        try Data("合成插件缓存".utf8).write(to: plugin.appendingPathComponent("cache"))
        try Data("插件设置".utf8).write(to: pluginSettings)
        let config = "model_instructions_file='\(instructions.path)'\nsecret='\(home.path)/auth.json'\nstate='\(home.path)/state.sqlite'\n"
        let repository = try f.directory("repository"), realConfig = repository.appendingPathComponent("config.toml")
        try Data(config.utf8).write(to: realConfig)
        try f.fm.createSymbolicLink(atPath: home.appendingPathComponent("config.toml").path, withDestinationPath: realConfig.path)
        try Data("自有指令".utf8).write(to: own.appendingPathComponent("AGENTS.md"))
        try Data("共享指令".utf8).write(to: group.appendingPathComponent("AGENTS.md"))
        try f.fm.createSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path, withDestinationPath: group.appendingPathComponent("AGENTS.md").path)
        let skill = try f.directory("group/skills/shared"), skills = try f.directory("source/home/skills")
        try f.fm.createSymbolicLink(atPath: skills.appendingPathComponent("shared").path, withDestinationPath: skill.path)
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .codex, data: nil, home: home, grouped: true, own: own, groupHomes: [group]), to: root, folderName: "copy") { _ in }
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("home/custom/instructions.md"), encoding: .utf8), "合成指令")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("own/AGENTS.md"), encoding: .utf8), "自有指令")
        for path in ["home/AGENTS.md", "home/skills/shared", "home/auth.json", "home/state.sqlite", "home/plugins/data"] { XCTAssertFalse(try FileSafety.exists(target.appendingPathComponent(path)), path) }
        XCTAssertTrue(try FileSafety.exists(target.appendingPathComponent("home/plugins/settings.json")))
        XCTAssertTrue(try String(contentsOf: target.appendingPathComponent("home/config.toml"), encoding: .utf8).contains(target.path + "/home/custom/instructions.md"))
        XCTAssertEqual(try String(contentsOf: realConfig, encoding: .utf8), config)
    }

    func testSingleDockInstanceAcceptsLaterLaunchersAndRetainsPreviousOwnership() throws {
        let f = try Fixture(), file = f.root.appendingPathComponent("calls.jsonl")
        let previous = f.root.appendingPathComponent("Previous.app"), added = f.root.appendingPathComponent("Added.app"), foreign = f.root.appendingPathComponent("Foreign.app")
        let system = RecordingDockSystem(recorder: SystemCallRecorder(file: file), entries: [DockTiles.entry(for: foreign), DockTiles.entry(for: previous)])
        let dock = DockTiles(ownedApplications: [previous], system: system)
        XCTAssertThrowsError(try dock.add(added))
        dock.includeOwnedApplications([added, added])
        dock.includeOwnedApplications([])
        XCTAssertFalse(try FileSafety.exists(file))
        XCTAssertNoThrow(try dock.add(previous))
        try dock.add(added); try dock.add(added)
        XCTAssertThrowsError(try dock.add(foreign))
        XCTAssertEqual(system.entries!.compactMap(DockTiles.path(of:)), [foreign.path, previous.path, added.path])
        try dock.update(removed: [added])
        XCTAssertEqual(system.entries!.compactMap(DockTiles.path(of:)), [foreign.path, previous.path])
    }

    func testNeverGroupedProfileKeepsHandmadeDefaultLinkWithoutCreatingOwn() throws {
        let f = try Fixture(), home = try f.directory("account/home"), defaults = try f.directory("default"), own = f.root.appendingPathComponent("account/own")
        try Data("默认指令".utf8).write(to: defaults.appendingPathComponent("AGENTS.md"))
        try f.fm.createSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path, withDestinationPath: defaults.appendingPathComponent("AGENTS.md").path)
        let before = try tree(home), links = SharedLinks()
        XCTAssertEqual(try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: []), [])
        XCTAssertFalse(try FileSafety.exists(own))
        XCTAssertEqual(try tree(home), before)
        try Data("用户自有文件".utf8).write(to: home.appendingPathComponent("skills"))
        XCTAssertNoThrow(try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: []))
        XCTAssertFalse(try FileSafety.exists(own))
    }

    func testLeavingGroupRemovesEmptyOwnButRetainsReplacementBackups() throws {
        for replaced in [false, true] {
            let f = try Fixture(), home = try f.directory("account/home"), group = try f.directory("group"), defaults = try f.directory("default"), own = f.root.appendingPathComponent("account/own")
            let config = home.appendingPathComponent("AGENTS.md")
            try Data("自己的指令".utf8).write(to: config)
            _ = try f.directory("account/home/skills/original")
            _ = try f.directory("group/skills/shared")
            let links = SharedLinks()
            _ = try links.reconcile(home: home, own: own, sharedHome: group, defaultHome: defaults, knownGroupHomes: [group])
            var backup: URL?
            if replaced {
                try f.fm.removeItem(at: config)
                try Data("客户端的改动".utf8).write(to: config)
                backup = try XCTUnwrap(links.reconcile(home: home, own: own, sharedHome: group, defaultHome: defaults, knownGroupHomes: [group]).first?.savedAt)
            }
            _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [group])
            XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "自己的指令")
            XCTAssertTrue(try FileSafety.exists(home.appendingPathComponent("skills/original")))
            XCTAssertFalse(try FileSafety.exists(own.appendingPathComponent("skills")))
            XCTAssertEqual(try FileSafety.exists(own), replaced)
            if let backup {
                XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "客户端的改动")
                XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: own.path), [backup.lastPathComponent])
            } else {
                _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [group])
                XCTAssertFalse(try FileSafety.exists(own))
            }
        }
    }

    func testUserSkillLinkThroughLinkedDefaultSkillsIsNotOwnedOrAlreadyCorrect() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = try f.directory("account/own"), defaults = try f.directory("default")
        let repository = try f.directory("dotfiles/skills"), skill = try f.directory("dotfiles/skills/pdf"), local = try f.directory("account/home/skills")
        try Data("保留备份".utf8).write(to: own.appendingPathComponent("replaced-backup"))
        try f.fm.createSymbolicLink(atPath: defaults.appendingPathComponent("skills").path, withDestinationPath: repository.path)
        let userLink = local.appendingPathComponent("pdf")
        try f.fm.createSymbolicLink(atPath: userLink.path, withDestinationPath: skill.path)
        let links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: userLink.path), skill.path)
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: own.appendingPathComponent("skills/pdf").path), skill.path)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: userLink.path), defaults.appendingPathComponent("skills/pdf").path)
    }

    func testProfileCopyRetainsUserLinkThroughLinkedGroupSkills() throws {
        let f = try Fixture(), home = try f.directory("source/home"), group = try f.directory("group"), root = try f.directory("profiles")
        let repository = try f.directory("dotfiles/skills"), skill = try f.directory("dotfiles/skills/pdf"), local = try f.directory("source/home/skills")
        try f.fm.createSymbolicLink(atPath: group.appendingPathComponent("skills").path, withDestinationPath: repository.path)
        try f.fm.createSymbolicLink(atPath: local.appendingPathComponent("pdf").path, withDestinationPath: skill.path)
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .codex, data: nil, home: home, grouped: true, groupHomes: [group]), to: root, folderName: "copy") { _ in }
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("home/skills/pdf").path), skill.path)
    }

    func testKnownDirectoryOriginalAndRealSpellingsAcceptLexicalDotSegments() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), group = try f.directory("group-real"), defaults = try f.directory("default")
        let alias = f.root.appendingPathComponent("group-alias"), skills = try f.directory("account/home/skills")
        try f.fm.createSymbolicLink(atPath: alias.path, withDestinationPath: group.path)
        try Data("共享指令".utf8).write(to: group.appendingPathComponent("AGENTS.md"))
        _ = try f.directory("group-real/skills/pdf")
        let configTarget = "../../group-alias/./AGENTS.md", skillTarget = "../../../group-real/skills/../skills/pdf"
        try f.fm.createSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path, withDestinationPath: configTarget)
        try f.fm.createSymbolicLink(atPath: skills.appendingPathComponent("pdf").path, withDestinationPath: skillTarget)
        _ = try SharedLinks().reconcile(home: home, own: own, sharedHome: alias, defaultHome: defaults, knownGroupHomes: [alias])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path), configTarget)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: skills.appendingPathComponent("pdf").path), skillTarget)
        XCTAssertFalse(try FileSafety.exists(own.appendingPathComponent("AGENTS.md")))
        XCTAssertFalse(try FileSafety.exists(own.appendingPathComponent("skills/pdf")))
    }

    func testCopierChecksOnlyDirectoriesContainingCopiedDatabases() throws {
        let f = try Fixture(), data = try f.directory("source/data"), home = try f.directory("source/home"), root = try f.directory("copies")
        try Data("model = 'synthetic'\n".utf8).write(to: home.appendingPathComponent("config.toml"))
        let users = [OpenFileProcess(pid: 61, name: "合成终端")]
        var inspected: [URL] = []
        let inspector = AccountsNoOpenFiles(users: { directory in inspected.append(directory); return FileSafety.samePath(directory, home) ? users : [] })
        let copier = ProfileCopier(openFiles: inspector)
        _ = try copier.copy(ProfileCopySource(client: .claude, data: data, home: home), to: root, folderName: "claude", prepare: { _ in })
        XCTAssertEqual(inspected.map(\.path), [data.path])
        inspected = []
        _ = try copier.copy(ProfileCopySource(client: .codex, data: data, home: home), to: root, folderName: "codex", prepare: { _ in })
        XCTAssertTrue(inspected.isEmpty)
        XCTAssertThrowsError(try copier.copy(ProfileCopySource(client: .codex, data: data, home: home), to: root, folderName: "history", withHistory: true, prepare: { _ in })) {
            XCTAssertTrue($0.localizedDescription.contains("合成终端（61）"))
        }
    }

    func testProfileCopyDoesNotExcludeUserLinkSharingFinalTargetWithGroup() throws {
        let f = try Fixture(), home = try f.directory("source/home"), group = try f.directory("group"), root = try f.directory("profiles")
        let repository = f.root.appendingPathComponent("instructions")
        try Data("指令".utf8).write(to: repository)
        for base in [home, group] { try f.fm.createSymbolicLink(atPath: base.appendingPathComponent("AGENTS.md").path, withDestinationPath: repository.path) }
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .codex, data: nil, home: home, grouped: true, groupHomes: [group]), to: root, folderName: "copy") { _ in }
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("home/AGENTS.md"), encoding: .utf8), "指令")
    }

    func testCleanupCannotRemoveCopyBetweenFileOperations() throws {
        let f = try Fixture(), home = try f.directory("source"), root = try f.directory("profiles")
        try Data("设置".utf8).write(to: home.appendingPathComponent("settings.json"))
        let cleaner = ProfileCopier(openFiles: AccountsNoOpenFiles())
        let tree = CloneTree(clone: { source, destination in
            XCTAssertEqual(try cleaner.cleanupPartials(in: root), [])
            try f.fm.copyItem(at: source, to: destination)
            return true
        })
        let target = try ProfileCopier(tree: tree, openFiles: AccountsNoOpenFiles()).copy(.init(client: .claude, data: nil, home: home), to: root, folderName: "copy") { _ in }
        XCTAssertEqual(Set(try f.fm.contentsOfDirectory(atPath: target.path)), ["data", "home"])
    }

    func testCleanupSkipsHeldLockContinuesAfterErrorsAndRemovesReadOnlyDirectories() throws {
        let f = try Fixture(), root = try f.directory("profiles")
        let active = try f.directory("profiles/.partial-\(UUID().uuidString)"), failed = try f.directory("profiles/.partial-\(UUID().uuidString)"), stale = try f.directory("profiles/.partial-\(UUID().uuidString)")
        let lock = try FileLock(url: active.appendingPathComponent(".copy.lock"))
        defer { withExtendedLifetime(lock) {} }
        let readOnly = stale.appendingPathComponent("read-only")
        try f.fm.createDirectory(at: readOnly, withIntermediateDirectories: false)
        try Data("残留".utf8).write(to: readOnly.appendingPathComponent("file"))
        XCTAssertEqual(chmod(readOnly.path, 0o555), 0)
        defer { _ = chmod(readOnly.path, 0o700) }
        let cleaner = ProfileCopier(openFiles: AccountsNoOpenFiles(users: { url in
            if url.path == failed.path { throw MultiRunError("合成检查失败") }; return []
        }))
        XCTAssertNoThrow(try cleaner.cleanupPartials(in: root))
        XCTAssertTrue(try FileSafety.exists(active)); XCTAssertTrue(try FileSafety.exists(failed))
        XCTAssertFalse(try FileSafety.exists(stale))
    }

    func testFailedCopyCleansReadOnlySourceDirectoriesAndRemovesLockBeforeRename() throws {
        let f = try Fixture(), home = try f.directory("source/home"), nested = try f.directory("source/home/read-only"), root = try f.directory("profiles")
        try Data("只读内容".utf8).write(to: nested.appendingPathComponent("file"))
        XCTAssertEqual(chmod(nested.path, 0o555), 0)
        defer { _ = chmod(nested.path, 0o700) }
        let source = ProfileCopySource(client: .claude, data: nil, home: home)
        let copier = ProfileCopier(openFiles: AccountsNoOpenFiles(), move: { partial, destination in
            XCTAssertFalse(try FileSafety.exists(partial.appendingPathComponent(".copy.lock")))
            try f.fm.moveItem(at: partial, to: destination)
        })
        XCTAssertThrowsError(try copier.copy(source, to: root, folderName: "failed") { _ in throw MultiRunError("合成提交失败") })
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: root.path), [])
        let target = try copier.copy(source, to: root, folderName: "success") { _ in }
        defer { _ = chmod(target.appendingPathComponent("home/read-only").path, 0o700) }
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("home/read-only/file"), encoding: .utf8), "只读内容")
        XCTAssertEqual(FileSafety.info(nested)!.st_mode & 0o777, 0o555)
    }

    func testNestedSkillAssetsAreCopiedButCredentialsViaReferencesAreNot() throws {
        let f = try Fixture(), home = try f.directory("source/home"), root = try f.directory("profiles")
        let skill = try f.directory("source/home/skills/pdf"), plugin = try f.directory("source/home/plugins/tool"), prompt = try f.directory("source/home/prompts/template")
        for directory in [skill, plugin, prompt] {
            for name in ["example.db", "template.sqlite", "credentials", "auth.json", ".credentials.json"] { try Data(name.utf8).write(to: directory.appendingPathComponent(name)) }
        }
        let secrets = try f.directory("private/mcp-oauth")
        try Data("不应复制".utf8).write(to: secrets.appendingPathComponent("token"))
        try f.fm.createSymbolicLink(atPath: home.appendingPathComponent("reference").path, withDestinationPath: secrets.path)
        try Data("model_instructions_file='\(home.path)/reference/token'\n".utf8).write(to: home.appendingPathComponent("config.toml"))
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .codex, data: nil, home: home), to: root, folderName: "copy") { _ in }
        for prefix in ["skills/pdf", "plugins/tool", "prompts/template"] {
            for name in ["example.db", "template.sqlite", "credentials"] { XCTAssertTrue(try FileSafety.exists(target.appendingPathComponent("home/\(prefix)/\(name)"))) }
            for name in ["auth.json", ".credentials.json"] { XCTAssertFalse(try FileSafety.exists(target.appendingPathComponent("home/\(prefix)/\(name)"))) }
        }
        XCTAssertFalse(try FileSafety.exists(target.appendingPathComponent("home/reference/token")))
    }

    func testReferencedFilesAreFoundAnywhereInConfigAndOtherStringsDoNotFailTheCopy() throws {
        let f = try Fixture(), home = try f.directory("source/home"), root = try f.directory("profiles")
        let found = ["basic", "literal", "multi", "multi-literal", "inline", "nested", "array-table", "relative"]
        let files = try f.directory("source/home/files")
        for name in found + ["commented"] { try Data(name.utf8).write(to: files.appendingPathComponent(name)) }
        let base = files.path
        let config = #"""
        a = "\#(base)/basic"
        b = '\#(base)/literal'
        c = """
        \#(base)/multi"""
        d = '''\#(base)/multi-literal'''
        e = { path = "\#(base)/inline" }
        f = [["\#(base)/nested"]]
        g = 'files/relative'
        # h = "\#(base)/commented"
        long = """
        \#(String(repeating: "一段很长的说明 ", count: 200))
        """
        child = "config.toml/next"
        broken = "没有闭合
        [[servers]]
        args = ["\#(base)/array-table"]
        """#
        try Data(config.utf8).write(to: home.appendingPathComponent("config.toml"))
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .codex, data: nil, home: home), to: root, folderName: "copy") { _ in }
        XCTAssertEqual(Set(try f.fm.contentsOfDirectory(atPath: target.appendingPathComponent("home/files").path)), Set(found))
    }

    func testClaudeCredentialsAreExcluded() throws {
        let f = try Fixture(), home = try f.directory("source/home"), root = try f.directory("profiles")
        for name in [".credentials.json", ".credentials.json.lock", "settings.json"] { try Data(name.utf8).write(to: home.appendingPathComponent(name)) }
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .claude, data: nil, home: home), to: root, folderName: "copy") { _ in }
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: target.appendingPathComponent("home").path), ["settings.json"])
    }

    func testCompressedHistoryIsCopiedByteForByteEvenWhenDamaged() throws {
        let f = try Fixture(), home = try f.directory("source/home"), sessions = try f.directory("source/home/sessions"), root = try f.directory("profiles")
        for name in ["partial.jsonl.zst", "corrupt.jsonl.zst"] { try Data("损坏的压缩内容 \(name)".utf8).write(to: sessions.appendingPathComponent(name)) }
        let target = try ProfileCopier(openFiles: AccountsNoOpenFiles()).copy(.init(client: .codex, data: nil, home: home), to: root, folderName: "copy", withHistory: true) { _ in }
        XCTAssertEqual(try tree(target.appendingPathComponent("home/sessions")), try tree(sessions))
    }
}
