import Darwin
import XCTest
@testable import MultiRunCore

final class SharedLinksTests: XCTestCase {
    func testJoinSwitchLeaveAndIdempotencePreserveOriginalFilesAndPrivateState() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own")
        let a = try f.directory("a"), b = try f.directory("b"), defaultHome = try f.directory("default")
        for name in SharedLinks.items + ["auth.json", "sessions", "memories", "config.toml", "plugins"] { try Data(("自己的-" + name).utf8).write(to: home.appendingPathComponent(name)) }
        try f.fm.createDirectory(at: home.appendingPathComponent("skills"), withIntermediateDirectories: false)
        let before = try tree(home), links = SharedLinks()
        func reconcile(_ shared: URL?) throws -> [SharedLinkNotice] {
            try links.reconcile(home: home, own: own, sharedHome: shared, defaultHome: defaultHome, knownGroupHomes: [a, b])
        }
        XCTAssertEqual(try reconcile(a), [])
        let joined = try tree(home)
        XCTAssertEqual(try reconcile(a), [])
        XCTAssertEqual(try tree(home), joined)
        for name in SharedLinks.items {
            XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent(name).path), a.appendingPathComponent(name).path)
            XCTAssertEqual(try String(contentsOf: own.appendingPathComponent(name), encoding: .utf8), "自己的-" + name)
        }
        XCTAssertEqual(try reconcile(b), [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path), b.appendingPathComponent("AGENTS.md").path)
        XCTAssertEqual(try reconcile(nil), [])
        XCTAssertEqual(try tree(home), before)
    }

    func testClientReplacementsAreSavedUniquelyAndReported() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own")
        let shared = try f.directory("group"), defaults = try f.directory("default")
        let config = home.appendingPathComponent("AGENTS.md")
        try Data("原文件".utf8).write(to: config)
        let links = SharedLinks(now: { Date(timeIntervalSince1970: 1_600_000_000) })
        func check() throws -> [SharedLinkNotice] { try links.reconcile(home: home, own: own, sharedHome: shared, defaultHome: defaults, knownGroupHomes: [shared]) }
        _ = try check()
        var saved: [URL] = []
        for number in 1...2 {
            try f.fm.removeItem(at: config)
            try Data("改动\(number)".utf8).write(to: config)
            let notices = try check()
            XCTAssertEqual(notices.count, 1)
            let notice = try XCTUnwrap(notices.first)
            XCTAssertTrue(notice.message.contains("没有进入分组"))
            XCTAssertEqual(try String(contentsOf: notice.savedAt, encoding: .utf8), "改动\(number)")
            saved.append(notice.savedAt)
        }
        XCTAssertNotEqual(saved[0], saved[1])
        XCTAssertEqual(try String(contentsOf: own.appendingPathComponent("AGENTS.md"), encoding: .utf8), "原文件")
    }

    func testDefaultAccountOnlyLinksExistingItemsAndRestoresWhenItemDisappears() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), defaults = try f.directory("default")
        try Data("默认设置".utf8).write(to: defaults.appendingPathComponent("AGENTS.md"))
        try Data("原设置".utf8).write(to: home.appendingPathComponent("AGENTS.md"))
        try Data("原提示".utf8).write(to: home.appendingPathComponent("AGENTS.override.md"))
        let links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path), defaults.appendingPathComponent("AGENTS.md").path)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("AGENTS.override.md"), encoding: .utf8), "原提示")
        try f.fm.removeItem(at: defaults.appendingPathComponent("AGENTS.md"))
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("AGENTS.md"), encoding: .utf8), "原设置")
    }

    func testUserLinkIsSavedAndRestoredWithoutChangingDestination() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own")
        let shared = try f.directory("group"), defaults = try f.directory("default"), external = f.root.appendingPathComponent("external")
        try Data("用户自己的文件".utf8).write(to: external)
        let current = home.appendingPathComponent("AGENTS.md")
        try f.fm.createSymbolicLink(atPath: current.path, withDestinationPath: external.path)
        let links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: shared, defaultHome: defaults, knownGroupHomes: [shared])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: own.appendingPathComponent("AGENTS.md").path), external.path)
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [shared])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: current.path), external.path)
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "用户自己的文件")
    }

    func testSkillsKeepSystemPrivateMoveNewSkillsAndHandleSwitchAndConflicts() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own")
        let group = try f.directory("group"), second = try f.directory("second"), defaults = try f.directory("default")
        let original = try f.directory("account/home/skills/original"), system = try f.directory("account/home/skills/.system")
        let shared = try f.directory("group/skills/shared"), secondSkill = try f.directory("second/skills/second")
        try Data("独立系统技能".utf8).write(to: system.appendingPathComponent("version"))
        try Data("分组技能".utf8).write(to: shared.appendingPathComponent("SKILL.md"))
        let links = SharedLinks()
        func check(_ target: URL?) throws -> [SharedLinkNotice] { try links.reconcile(home: home, own: own, sharedHome: target, defaultHome: defaults, knownGroupHomes: [group, second]) }
        XCTAssertEqual(try check(group), [])
        XCTAssertFalse(try FileSafety.exists(original))
        XCTAssertTrue(try FileSafety.exists(own.appendingPathComponent("skills/original")))
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills/shared").path), shared.path)
        let added = try f.directory("account/home/skills/added")
        try Data("新安装".utf8).write(to: added.appendingPathComponent("SKILL.md"))
        XCTAssertEqual(try check(group), [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: added.path), group.appendingPathComponent("skills/added").path)
        try f.fm.removeItem(at: home.appendingPathComponent("skills/shared"))
        let collision = try f.directory("account/home/skills/shared")
        try Data("本配置改动".utf8).write(to: collision.appendingPathComponent("SKILL.md"))
        XCTAssertEqual(try check(group).count, 1)
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("SKILL.md"), encoding: .utf8), "分组技能")
        try f.fm.removeItem(at: group.appendingPathComponent("skills/added"))
        _ = try check(group)
        XCTAssertFalse(try FileSafety.exists(added))
        _ = try check(second)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills/second").path), secondSkill.path)
        _ = try check(nil)
        XCTAssertTrue(try FileSafety.exists(original))
        XCTAssertFalse(try FileSafety.exists(home.appendingPathComponent("skills/second")))
        XCTAssertEqual(try String(contentsOf: system.appendingPathComponent("version"), encoding: .utf8), "独立系统技能")
    }

    func testDefaultSkillsAreReadOnlyAndJoinCanResumeAfterInterruption() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), defaults = try f.directory("default")
        _ = try f.directory("account/home/skills/a"); _ = try f.directory("account/home/skills/b")
        _ = try f.directory("default/skills/shared")
        let before = try tree(defaults)
        var moves = 0
        let interrupted = SharedLinks(move: { source, destination in
            moves += 1
            if moves == 2 { throw MultiRunError("测试中断") }
            try f.fm.moveItem(at: source, to: destination)
        })
        XCTAssertThrowsError(try interrupted.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: []))
        let links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        for name in ["a", "b"] { XCTAssertTrue(try FileSafety.exists(own.appendingPathComponent("skills/" + name))) }
        _ = try f.directory("account/home/skills/new-local")
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try tree(defaults), before)
        XCTAssertTrue(try FileSafety.exists(home.appendingPathComponent("skills/new-local")))
        XCTAssertFalse(try FileSafety.exists(defaults.appendingPathComponent("skills/new-local")))
    }

    func testUserLinksWithSameFinalTargetAreNeitherRemovedNorMistakenForCorrectLinks() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), defaults = try f.directory("default")
        let skill = try f.directory("repository/skills/pdf"), instructions = f.root.appendingPathComponent("repository/AGENTS.md")
        try Data("用户指令".utf8).write(to: instructions)
        for base in [home, defaults] {
            try f.fm.createDirectory(at: base.appendingPathComponent("skills"), withIntermediateDirectories: false)
            try f.fm.createSymbolicLink(atPath: base.appendingPathComponent("skills/pdf").path, withDestinationPath: skill.path)
            try f.fm.createSymbolicLink(atPath: base.appendingPathComponent("AGENTS.md").path, withDestinationPath: instructions.path)
        }
        let links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills/pdf").path), skill.path)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path), instructions.path)
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("AGENTS.md").path), defaults.appendingPathComponent("AGENTS.md").path)
        XCTAssertTrue(try FileSafety.exists(own.appendingPathComponent("AGENTS.md")))
    }

    func testLinkedSkillsRootIsUntouchedWithoutGroupAndSavedWholeWhenJoining() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), defaults = try f.directory("default"), group = try f.directory("group")
        let repository = try f.directory("repository/skills"), skill = try f.directory("repository/skills/pdf")
        try f.fm.createSymbolicLink(atPath: home.appendingPathComponent("skills").path, withDestinationPath: repository.path)
        let links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [group])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills").path), repository.path)
        _ = try f.directory("group-target/shared")
        try f.fm.createSymbolicLink(atPath: group.appendingPathComponent("skills").path, withDestinationPath: f.root.appendingPathComponent("group-target").path)
        _ = try links.reconcile(home: home, own: own, sharedHome: group, defaultHome: defaults, knownGroupHomes: [group])
        XCTAssertEqual(FileSafety.info(home.appendingPathComponent("skills"))!.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: own.appendingPathComponent("skills").path), repository.path)
        XCTAssertTrue(try FileSafety.exists(skill))
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills/shared").path), group.appendingPathComponent("skills/shared").path)
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, knownGroupHomes: [group])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills").path), repository.path)
    }

    func testInvalidRemoteSkillsFailsBeforeMovingAnySettings() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), group = try f.directory("group"), defaults = try f.directory("default")
        try Data("自有指令".utf8).write(to: home.appendingPathComponent("AGENTS.md"))
        try Data("不是目录".utf8).write(to: group.appendingPathComponent("skills"))
        let before = try tree(home)
        XCTAssertThrowsError(try SharedLinks().reconcile(home: home, own: own, sharedHome: group, defaultHome: defaults, knownGroupHomes: [group]))
        XCTAssertEqual(try tree(home), before)
    }

    func testDefaultSkillsRootLinkIsReadWithoutChangingRepository() throws {
        let f = try Fixture(), home = try f.directory("account/home"), own = f.root.appendingPathComponent("account/own"), defaults = try f.directory("default")
        let repository = try f.directory("repository/skills"), skill = try f.directory("repository/skills/pdf")
        try Data("共享技能".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        try f.fm.createSymbolicLink(atPath: defaults.appendingPathComponent("skills").path, withDestinationPath: repository.path)
        let before = try tree(repository), links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: home.appendingPathComponent("skills/pdf").path), defaults.appendingPathComponent("skills/pdf").path)
        _ = try f.directory("account/home/skills/new-local")
        _ = try links.reconcile(home: home, own: own, sharedHome: nil, defaultHome: defaults, defaultAccount: true, knownGroupHomes: [])
        XCTAssertEqual(try tree(repository), before)
    }

    func testExternalRelativeLinksKeepDestinationAfterCopyAndSkillMove() throws {
        let f = try Fixture(), home = try f.directory("account/home"), skills = try f.directory("account/home/skills"), external = try f.directory("repository/pdf"), group = try f.directory("group"), defaults = try f.directory("default")
        try Data("技能".utf8).write(to: external.appendingPathComponent("SKILL.md"))
        let link = skills.appendingPathComponent("pdf")
        try f.fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../../../repository/pdf")
        let target = f.root.appendingPathComponent("copy")
        try CloneTree().copy(from: home, to: target)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("skills/pdf").path), external.path)
        let own = f.root.appendingPathComponent("account/own"), links = SharedLinks()
        _ = try links.reconcile(home: home, own: own, sharedHome: group, defaultHome: defaults, knownGroupHomes: [group])
        let newcomer = skills.appendingPathComponent("new")
        try f.fm.createSymbolicLink(atPath: newcomer.path, withDestinationPath: "../../../repository/pdf")
        _ = try links.reconcile(home: home, own: own, sharedHome: group, defaultHome: defaults, knownGroupHomes: [group])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: group.appendingPathComponent("skills/new").path), external.path)
        XCTAssertEqual(try String(contentsOf: group.appendingPathComponent("skills/new/SKILL.md"), encoding: .utf8), "技能")
    }

}
