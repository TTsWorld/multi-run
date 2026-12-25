import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

// 顺序、换位置、一次写入几项、启动器开关的存取。
@MainActor
final class ProfileOrderTests: XCTestCase {
    private func stored(_ f: AppModelFixture) throws -> [String] {
        try f.store.load().filter { $0.client == .claude }.map(\.name)
    }
    private func listed(_ f: AppModelFixture) throws -> [String] {
        try f.store.listed().filter { $0.client == .claude }.map(\.name)
    }
    // 两个分组先建 B 再建 A；默认账号组和两个自建组、没分组的交错着存。
    private func mixed() async throws -> (AppModelFixture, [String: Profile]) {
        let f = try AppModelFixture()
        let later = try await f.controller.createGroup(client: .claude, name: "B组", seed: .empty)
        let earlier = try await f.controller.createGroup(client: .claude, name: "A组", seed: .empty)
        var made: [String: Profile] = [:]
        for (name, group) in [("甲", GroupReference.group(earlier.id)), ("乙", nil), ("丙", .group(later.id)), ("丁", .defaultAccount),
                              ("戊", .group(later.id)), ("己", nil), ("庚", .group(later.id))] as [(String, GroupReference?)] {
            let profile = try f.store.create(client: .claude, name: name)
            if let group { try f.store.setGroup(profile, to: group) }
            made[name] = profile
        }
        f.model.refresh()
        return (f, made)
    }

    func testWindowPanelAndCommandLineShareOneOrder() async throws {
        let (f, _) = try await mixed()
        // 没分组、默认账号、自建分组按创建先后，同组按存的先后。
        XCTAssertEqual(try listed(f), ["默认", "乙", "己", "丁", "丙", "戊", "庚", "甲"])
        XCTAssertEqual(f.model.profiles.filter { $0.client == .claude }.map(\.name), try listed(f))
        XCTAssertEqual(f.model.profileRuns(.claude).map(\.title), [nil, "默认账号", "B组", "A组"])
        XCTAssertEqual(f.model.profileRuns(.claude).flatMap(\.profiles).map(\.name), try listed(f))
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        try await cli.run(["list"])
        let rows = lines.map { $0.split(separator: "\t").map(String.init) }.filter { $0[1].hasPrefix("claude/") }
        XCTAssertEqual(rows.map { $0[1] }, ["claude/default", "claude/乙", "claude/己", "claude/丁", "claude/丙", "claude/戊", "claude/庚", "claude/甲"])
        for row in rows { XCTAssertEqual(try cli.profile(row[0]).id.uuidString, row[5]) }
        XCTAssertEqual(try cli.targets(["--all", "claude"]).map(\.name), try listed(f))
    }

    func testEmptyGroupsShowOnlyInTheWindow() async throws {
        let (f, made) = try await mixed()
        _ = try await f.controller.createGroup(client: .claude, name: "空组", seed: .empty)
        f.model.refresh()
        XCTAssertEqual(f.model.profileRuns(.claude).map(\.title), [nil, "默认账号", "B组", "A组"])
        XCTAssertEqual(f.model.profileRuns(.claude, includingEmpty: true).map(\.title), [nil, "默认账号", "B组", "A组", "空组"])
        // 默认账号组没人时不占段。
        try f.store.setGroup(made["丁"]!, to: nil); f.model.refresh()
        XCTAssertEqual(f.model.profileRuns(.claude, includingEmpty: true).map(\.title), [nil, "B组", "A组", "空组"])
    }

    func testMovingSwapsOnlyTheSlotsOfTheSameGroup() async throws {
        let (f, made) = try await mixed()
        XCTAssertEqual(try stored(f), ["默认", "甲", "乙", "丙", "丁", "戊", "己", "庚"])
        try f.store.move(made["庚"]!, to: .before(made["丙"]!.id))
        // 只有 B 组占的第 4、6、8 个位置换了人。
        XCTAssertEqual(try stored(f), ["默认", "甲", "乙", "庚", "丁", "丙", "己", "戊"])
        try f.store.move(made["庚"]!, to: .before(nil))
        XCTAssertEqual(try stored(f), ["默认", "甲", "乙", "丙", "丁", "戊", "己", "庚"])
        try f.store.move(made["丙"]!, to: .up)
        XCTAssertEqual(try stored(f), ["默认", "甲", "乙", "丙", "丁", "戊", "己", "庚"])
        try f.store.move(made["丙"]!, to: .down)
        XCTAssertEqual(try listed(f), ["默认", "乙", "己", "丁", "戊", "丙", "庚", "甲"])
        try f.store.move(made["庚"]!, to: .down)
        XCTAssertEqual(try listed(f).suffix(2), ["庚", "甲"])
    }

    func testMovingAcrossGroupsOrOutOfRangeChangesNothing() async throws {
        let (f, made) = try await mixed()
        let before = try Data(contentsOf: f.store.paths.catalog)
        XCTAssertThrowsError(try f.store.move(made["丙"]!, to: .before(made["乙"]!.id))) { XCTAssertTrue($0.localizedDescription.contains("同一组")) }
        // B 组在整个列表里的序号是 5 到 7。
        for number in [4, 8, 0] {
            XCTAssertThrowsError(try f.store.move(made["丙"]!, to: .position(number))) { XCTAssertTrue($0.localizedDescription.contains("5 到 7"), $0.localizedDescription) }
        }
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { _ in }, accountLaunchers: f.launchers)
        do { try await cli.run(["move", "丙", "1"]); XCTFail("不能移到别的组") } catch {}
        try await cli.run(["move", "丙", "7"])
        XCTAssertEqual(try listed(f), ["默认", "乙", "己", "丁", "戊", "庚", "丙", "甲"])
    }

    func testRowActionsAndDraggingStayInsideTheSection() async throws {
        let (f, made) = try await mixed()
        func current(_ name: String) throws -> Profile { try XCTUnwrap(f.model.profiles.first { $0.id == made[name]!.id }) }
        XCTAssertFalse(f.model.canMove(try current("丙"), up: true)); XCTAssertTrue(f.model.canMove(try current("丙"), up: false))
        XCTAssertFalse(f.model.canMove(try current("丁"), up: true)); XCTAssertFalse(f.model.canMove(try current("丁"), up: false))
        let section = try XCTUnwrap(f.model.profileRuns(.claude).first { $0.title == "B组" }).profiles
        // 放回原位不写盘。
        let before = try Data(contentsOf: f.store.paths.catalog)
        f.model.move(in: section, from: [1], to: 1); f.model.move(in: section, from: [1], to: 2)
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        f.model.move(in: section, from: [0], to: 3)
        XCTAssertEqual(f.model.profileRuns(.claude).first { $0.title == "B组" }?.profiles.map(\.name), ["戊", "庚", "丙"])
    }

    func testSeveralFieldsAreWrittenTogetherOrNotAtAll() throws {
        let f = try AppModelFixture(), p = try f.profile(.claude, "工作"), other = try f.profile(.claude, "个人")
        let before = try Data(contentsOf: f.store.paths.catalog)
        for changes in [ProfileChanges(name: "个人", color: 5), ProfileChanges(color: 9, opensAtLaunch: true),
                        ProfileChanges(name: "新名", launcherName: .some("ChatGPT"))] {
            XCTAssertThrowsError(try f.store.apply(changes, to: p))
            XCTAssertThrowsError(try f.store.validate(changes, to: p))
            XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        }
        XCTAssertNoThrow(try f.store.validate(ProfileChanges(name: "新名"), to: p))
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        // 弹窗开着时命令行改了名字，只写颜色不会把旧名字盖回去。
        try f.store.rename(p, to: "命令行改的")
        try f.store.apply(ProfileChanges(color: 6, opensAtLaunch: true, launcher: .some(true), launcherName: .some("  我的窗口 ")), to: p)
        let saved = try XCTUnwrap(f.store.load().first { $0.id == p.id })
        XCTAssertEqual(saved.name, "命令行改的"); XCTAssertEqual(saved.color, 6); XCTAssertTrue(saved.opensAtLaunch)
        XCTAssertEqual(saved.launcher, true); XCTAssertEqual(saved.launcherName, "我的窗口")
        try f.store.apply(ProfileChanges(launcher: .some(nil), launcherName: .some(" ")), to: p)
        let reset = try XCTUnwrap(f.store.load().first { $0.id == p.id })
        XCTAssertNil(reset.launcher); XCTAssertNil(reset.launcherName)
        XCTAssertEqual(try f.store.load().first { $0.id == other.id }, other)
    }

    func testOtherChangesNeverWriteTheDisplayedDefaultName() throws {
        let f = try AppModelFixture()
        try speaking(.english) {
            try f.store.apply(ProfileChanges(color: 3), to: .system(.claude))
            XCTAssertEqual(try f.store.load().first { $0.id == Profile.system(.claude).id }?.name, "Default")
        }
        let text = try String(contentsOf: f.store.paths.catalog, encoding: .utf8)
        XCTAssertTrue(text.contains("默认")); XCTAssertFalse(text.contains("Default"))
    }

    func testListsWrittenBeforeTheLauncherChoiceStillLoad() throws {
        let f = try AppModelFixture(), p = try f.profile()
        XCTAssertFalse(try String(contentsOf: f.store.paths.catalog, encoding: .utf8).contains("\"launcher\""))
        XCTAssertNil(try f.store.load().first { $0.id == p.id }?.launcher)
        try f.store.apply(ProfileChanges(launcher: .some(false)), to: p)
        XCTAssertEqual(try f.store.load().first { $0.id == p.id }?.launcher, false)
    }
}
