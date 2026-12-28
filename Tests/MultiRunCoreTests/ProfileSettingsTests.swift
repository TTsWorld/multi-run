import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

// 分身设置弹窗：表单规则、保存的几步、启动器和程序坞、删除确认框。
@MainActor
final class ProfileSettingsTests: XCTestCase {
    private func dialogs(_ f: AppModelFixture) throws -> RecordingDialogs { try XCTUnwrap(f.model.dialogs as? RecordingDialogs) }
    private func current(_ f: AppModelFixture, _ profile: Profile) throws -> Profile { try XCTUnwrap(f.store.load().first { $0.id == profile.id }) }
    private func finish(_ f: AppModelFixture) async throws {
        for _ in 0..<2000 where f.model.accountOperations > 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(f.model.accountOperations, 0)
    }

    func testRewritingTheSameTextKeepsTheError() throws {
        var new = NewProfileForm(color: 0)
        new.name = "工作"
        XCTAssertFalse(new.submit { _, _ in throw MultiRunError("重名") })
        new.name = "工作"
        XCTAssertEqual(new.error, "重名")
        new.name = "工作 2"
        XCTAssertNil(new.error)

        let f = try AppModelFixture(), p = try f.profile()
        var form = f.model.settingsForm(for: p)
        form.values.name = "个人"; form.error = "重名"
        let same = form.values
        form.values.name = "个人"; form.values = same; form.groupName = ""; form.seed = .empty
        XCTAssertEqual(form.error, "重名")
        form.values.name = "别的"
        XCTAssertNil(form.error)
        form.error = "分组名"; form.groupName = "新"
        XCTAssertNil(form.error)
    }

    func testOnlyRealChangesCanBeSavedAndOnlyThoseAreWritten() throws {
        let f = try AppModelFixture(), p = try f.profile()
        var form = f.model.settingsForm(for: p)
        XCTAssertFalse(form.canSave)
        XCTAssertEqual(form.changes(launcherDefault: false), ProfileChanges())
        form.values.name = "  "
        XCTAssertFalse(form.canSave)
        form.values.name = p.name
        form.values.color = 4
        XCTAssertTrue(form.canSave)
        XCTAssertEqual(form.changes(launcherDefault: false), ProfileChanges(color: 4))
        // 和总开关一样时存 nil。
        form.values = form.original; form.values.launcher = true
        XCTAssertEqual(form.changes(launcherDefault: false), ProfileChanges(launcher: .some(true)))
        XCTAssertEqual(form.changes(launcherDefault: true), ProfileChanges(launcher: .some(nil)))
    }

    func testDockAndLauncherSwitchesFollowEachOther() throws {
        let f = try AppModelFixture(), p = try f.profile()
        var form = f.model.settingsForm(for: p)
        form.values.docked = true
        XCTAssertTrue(form.values.launcher)
        form.values.launcher = false
        XCTAssertFalse(form.values.docked)
        form.values.launcher = true
        XCTAssertFalse(form.values.docked)
    }

    func testRowsThatDoNotApplyAreLeftOut() throws {
        let f = try AppModelFixture(), claude = try f.profile(), codex = try f.profile(.codex)
        let importedCodex = try f.store.importProfile(client: .codex, name: "导入", data: f.files.directory("external/data"), home: f.files.directory("external/home"))
        let bare = try f.store.importProfile(client: .claude, name: "只有数据", data: f.files.directory("external/claude"))
        f.model.refresh()
        func flags(_ p: Profile) -> [Bool] {
            let form = f.model.settingsForm(for: p)
            return [form.canGroup, form.canCopyCurrentSettings, f.model.canOpenTerminal(p)]
        }
        XCTAssertEqual(flags(claude), [true, true, true])
        XCTAssertEqual(flags(codex), [true, true, true])
        XCTAssertEqual(flags(.system(.claude)), [false, true, true])
        XCTAssertEqual(flags(importedCodex), [false, true, true])
        XCTAssertEqual(flags(bare), [true, false, false])
    }

    func testFoldersAreTheOnesTheClientActuallyUses() async throws {
        let f = try AppModelFixture(), p = try f.profile(), codex = try f.profile(.codex), shared = try f.profile(.claude, "共用"), usual = try f.profile(.claude, "默认组")
        let group = try await f.controller.createGroup(client: .claude, name: "团队", seed: .empty)
        try f.store.setGroup(shared, to: .group(group.id)); try f.store.setGroup(usual, to: .defaultAccount)
        let imported = try f.store.importProfile(client: .codex, name: "导入", data: f.files.directory("external/data"), home: f.files.directory("external/home"))
        let bare = try f.store.importProfile(client: .claude, name: "只有数据", data: f.files.directory("external/claude"))
        f.model.refresh()
        let paths = f.store.paths
        func folders(_ profile: Profile) throws -> [String] {
            let found = f.model.clientDirectories(try current(f, profile))
            return [found.home.path, found.data.path]
        }
        for client in ClientKind.allCases {
            let system = paths.defaultDirectories(for: client)
            XCTAssertEqual(try folders(.system(client)), [system.home!.path, system.data!.path])
        }
        for profile in [p, codex] {
            let root = f.store.managedRoot(for: profile)
            XCTAssertEqual(try folders(profile), [root.appendingPathComponent("home").path, root.appendingPathComponent("data").path])
        }
        XCTAssertEqual(try folders(shared), [f.store.groupHome(client: .claude, id: group.id).path, f.store.managedRoot(for: shared).appendingPathComponent("data").path])
        XCTAssertEqual(try folders(usual)[0], paths.defaultDirectories(for: .claude).home!.path)
        XCTAssertEqual(try folders(imported), [imported.importedHome!, imported.importedData!])
        // 没有设置目录的导入分身不传 CLAUDE_CONFIG_DIR，客户端用默认的。
        XCTAssertEqual(try folders(bare), [paths.defaultDirectories(for: .claude).home!.path, bare.importedData!])

        let home = paths.userHome
        XCTAssertEqual(ProfileSettingsSheet.abbreviated(paths.defaultDirectories(for: .codex).home!, home: home), "~/.codex")
        XCTAssertEqual(ProfileSettingsSheet.abbreviated(URL(fileURLWithPath: home.path + "x/a"), home: home), home.path + "x/a")
    }

    func testHiddenFoldersAreOpenedAndOthersRevealed() throws {
        let f = try AppModelFixture(), folders = f.model.clientDirectories(.system(.codex))
        f.model.showFolder(folders.home)
        f.model.showFolder(folders.data)
        XCTAssertEqual(try recordedEffects(f.files.root).filter { $0.name.hasPrefix("workspace.") },
                       [RecordedEffect(name: "workspace.open", arguments: [folders.home.path]), RecordedEffect(name: "workspace.reveal", arguments: [folders.data.path])])
    }

    func testStatusText() {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        func status(_ state: InstanceState, _ pids: [pid_t] = [], _ last: Date? = nil) -> String { ProfileSettingsSheet.status(state, pids: pids, lastLaunched: last) }
        XCTAssertEqual(status(.running, [123], time), "运行中 · pid 123")
        XCTAssertEqual(status(.running, [123, 456]), "运行中 · pid 123、456")
        XCTAssertEqual(status(.starting), "正在启动")
        XCTAssertEqual(status(.stopping, [123]), "正在退出")
        XCTAssertEqual(status(.stopped), "未运行")
        XCTAssertTrue(status(.stopped, [], time).hasPrefix("上次打开：2027年"), status(.stopped, [], time))
    }

    func testInvalidInputChangesNothingAndReportsInTheSheet() async throws {
        let f = try AppModelFixture(), p = try f.profile(), _ = try f.profile(.claude, "个人")
        _ = try await f.controller.createGroup(client: .claude, name: "团队", seed: .empty)
        f.model.refresh()
        _ = f.running(p); f.model.refresh()
        var asked = 0
        try dialogs(f).inspect = { _ in asked += 1 }
        let before = try Data(contentsOf: f.store.paths.catalog)
        let cases: [(String, (inout ProfileSettingsForm) -> Void)] = [
            ("同名分身", { $0.values.name = "个人"; $0.values.color = 5 }),
            ("官方 App 同名", { $0.values.color = 5; $0.values.launcher = true; $0.values.launcherName = "Claude" }),
            ("分组名称", { $0.values.group = .new; $0.groupName = "  "; $0.values.color = 5 }),
            ("分组名称", { $0.values.group = .new; $0.groupName = "团队" }),
            ("分组名称", { $0.values.group = .new; $0.groupName = "Default account" }),
        ]
        for (reason, change) in cases {
            guard case .failed(let message) = f.model.edit(p, change) else { XCTFail(reason); continue }
            XCTAssertTrue(message.contains(reason), message)
        }
        XCTAssertEqual(asked, 0, "输入有问题时不该问要不要退出")
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.launchers.applications, [:])
    }

    func testCancellingTheQuitConfirmationChangesNothing() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.workspace.removeOnTerminate = true; f.model.refresh()
        var titles: [[String]] = []
        try dialogs(f).inspect = { titles.append($0.buttons.map(\.title)) }
        let before = try Data(contentsOf: f.store.paths.catalog)
        XCTAssertEqual(f.model.edit(p) { $0.values.name = "新名"; $0.values.group = .defaultAccount; $0.values.launcher = true }, .cancelled)
        XCTAssertEqual(titles, [["退出并更改", "取消"]])
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
        XCTAssertEqual(f.launchers.applications, [:])

        try dialogs(f).response = .alertFirstButtonReturn
        XCTAssertEqual(f.model.edit(p) { $0.values.name = "新名"; $0.values.group = .defaultAccount }, .saved)
        try await finish(f)
        XCTAssertEqual(try current(f, p).name, "新名")
        XCTAssertEqual(try current(f, p).group, .defaultAccount)
        XCTAssertEqual(f.workspace.terminations.count, 1); XCTAssertEqual(f.workspace.launches, 1)
    }

    func testANewGroupIsCreatedOnSaveAndAFailedJoinIsReported() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        XCTAssertEqual(f.model.edit(p) { $0.values.group = .new; $0.groupName = " 客户 "; $0.seed = .current }, .saved)
        try await finish(f)
        let group = try XCTUnwrap(f.store.loadGroups().first)
        XCTAssertEqual(group.name, "客户")
        XCTAssertEqual(try current(f, p).group, .group(group.id))

        let q = try f.profile(.claude, "个人")
        f.openFiles.users = [OpenFileProcess(pid: 77, name: "git")]
        XCTAssertEqual(f.model.edit(q) { $0.values.group = .new; $0.groupName = "另一组" }, .saved)
        try await finish(f)
        XCTAssertNil(try current(f, q).group)
        XCTAssertTrue(f.model.notices.contains { $0.contains("分组“另一组”已创建，但这个分身未能加入") }, "\(f.model.notices)")
    }

    func testOnlyTheChosenProfileGetsALauncherAndTurningItOffAlsoLeavesTheDock() throws {
        let f = try AppModelFixture(), p = try f.profile(), other = try f.profile(.claude, "个人")
        XCTAssertEqual(f.model.edit(p) { $0.values.docked = true }, .saved)
        XCTAssertFalse(f.model.settings.launcherApps)
        XCTAssertEqual(Set(f.launchers.applications.keys), [p.id])
        XCTAssertEqual(try current(f, p).launcher, true)
        XCTAssertNil(try current(f, other).launcher)
        let app = try XCTUnwrap(f.launchers.applications[p.id])
        func docked() -> Bool { (f.dockSystem.entries ?? []).contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true } }
        XCTAssertTrue(docked()); XCTAssertTrue(f.model.isDocked(try current(f, p)))
        // 只取下程序坞图标，启动器还在。
        XCTAssertEqual(f.model.edit(try current(f, p)) { $0.values.docked = false }, .saved)
        XCTAssertFalse(docked()); XCTAssertTrue(f.files.fm.fileExists(atPath: app.path))
        XCTAssertEqual(f.model.edit(try current(f, p)) { $0.values.docked = true }, .saved)
        XCTAssertTrue(docked())
        XCTAssertEqual(f.model.edit(try current(f, p)) { $0.values.launcher = false }, .saved)
        XCTAssertEqual(f.launchers.applications, [:])
        XCTAssertFalse(f.files.fm.fileExists(atPath: app.path))
        XCTAssertFalse(docked()); XCTAssertFalse(f.model.isDocked(try current(f, p)))
        // 关到和总开关一样，单独的选择不再记着。
        XCTAssertNil(try current(f, p).launcher)
    }

    func testTheMainSwitchResetsEveryChoiceButRereadingSettingsDoesNot() throws {
        let f = try AppModelFixture(), p = try f.profile(), other = try f.profile(.claude, "个人")
        XCTAssertEqual(f.model.edit(p) { $0.values.launcher = true }, .saved)
        XCTAssertEqual(Set(f.launchers.applications.keys), [p.id])
        // 别的进程改了设置文件，重新读到不算拨动。
        var changed = AppSettings(); changed.launcherApps = true
        try JSONEncoder().encode(changed).write(to: f.files.paths.settings)
        f.model.refresh()
        XCTAssertTrue(f.model.settings.launcherApps)
        XCTAssertEqual(try current(f, p).launcher, true)
        XCTAssertEqual(f.launchers.applications.count, try f.store.load().count)
        XCTAssertEqual(f.model.edit(try current(f, other)) { $0.values.launcher = false }, .saved)
        XCTAssertNil(f.launchers.applications[other.id])

        f.model.setLauncherApps(false)
        XCTAssertTrue(try f.store.load().allSatisfy { $0.launcher == nil })
        XCTAssertEqual(f.launchers.applications, [:])
        f.model.setLauncherApps(true)
        XCTAssertEqual(f.launchers.applications.count, try f.store.load().count)
    }

    private func isDocked(_ f: AppModelFixture, _ app: URL) -> Bool {
        (f.dockSystem.entries ?? []).contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true }
    }

    func testTurningTheMainSwitchOnKeepsALauncherThatIsAlreadyInTheDock() throws {
        let f = try AppModelFixture(), p = try f.profile()
        XCTAssertEqual(f.model.edit(p) { $0.values.docked = true }, .saved)
        let app = try XCTUnwrap(f.launchers.applications[p.id])
        XCTAssertTrue(isDocked(f, app))
        f.model.setLauncherApps(true)
        XCTAssertEqual(f.launchers.applications[p.id], app)
        XCTAssertTrue(f.files.fm.fileExists(atPath: app.path))
        XCTAssertTrue(isDocked(f, app))
        XCTAssertTrue(f.model.isDocked(try current(f, p)))
        XCTAssertNil(try current(f, p).launcher)
        XCTAssertEqual(f.launchers.applications.count, try f.store.load().count)
        f.model.setLauncherApps(false)
        XCTAssertEqual(f.launchers.applications, [:])
        XCTAssertFalse(f.files.fm.fileExists(atPath: app.path))
        XCTAssertFalse(isDocked(f, app))
    }

    func testAMainSwitchThatCannotBeSavedLeavesEveryChoiceInPlace() throws {
        let f = try AppModelFixture(), p = try f.profile()
        var failing = false
        let settings = SettingsStore(paths: f.files.paths, write: { data, url in
            if failing { throw MultiRunError("合成写入失败") }
            try FileSafety.atomicWrite(data, to: url)
        })
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, settingsStore: settings,
                             accountLaunchers: f.launchers, dialogs: RecordingDialogs(recorder: SystemCallRecorder(file: f.files.paths.systemCalls)))
        model.refresh()
        XCTAssertEqual(model.edit(p) { $0.values.docked = true }, .saved)
        let app = try XCTUnwrap(f.launchers.applications[p.id])
        failing = true
        model.setLauncherApps(true)
        XCTAssertFalse(model.settings.launcherApps)
        XCTAssertEqual(try current(f, p).launcher, true)
        XCTAssertEqual(f.launchers.applications, [p.id: app])
        XCTAssertTrue(isDocked(f, app))
        XCTAssertTrue(model.notices.contains { $0.contains("合成写入失败") }, "\(model.notices)")
    }

    func testOpeningFromThePanelShowsTheWindowAndTheSheetBeforeClosingThePanel() throws {
        let f = try AppModelFixture(), p = try f.profile(.codex)
        f.model.page = .about
        var steps: [String] = []
        // 模型存着这个闭包，闭包又拿着 f，用完要解开。
        defer { f.model.onShowWindow = nil }
        f.model.onShowWindow = { steps.append("window \(f.model.page == .accounts(.codex)) \(f.model.sheet == nil)") }
        f.model.editSettings(p) { steps.append("close \(f.model.sheet == nil)") }
        XCTAssertEqual(steps, ["window true true", "close false"])
        XCTAssertEqual(f.model.sheet, .profileSettings(p.id))
    }

    func testConfirmationsAttachToTheSheetOnTopOfTheWindow() throws {
        final class Stacked: NSWindow {
            var above: NSWindow?
            override var attachedSheet: NSWindow? { above }
        }
        func window() -> Stacked {
            let window = Stacked(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let f = try AppModelFixture(), p = try f.profile(), dialogs = try dialogs(f)
        let main = window(), sheet = window(), top = window()
        main.above = sheet; sheet.above = top
        f.model.visibleWindow = { main }
        f.model.confirmDelete(p)
        sheet.above = nil
        f.model.confirmDelete(p)
        XCTAssertEqual(dialogs.windows, [top, sheet])
    }

    func testDeletingOffersTrashOrKeepingDataAndReturnPicksNeither() async throws {
        let answers: [NSApplication.ModalResponse] = [.alertFirstButtonReturn, .alertSecondButtonReturn, .alertThirdButtonReturn]
        for answer in answers {
            let f = try AppModelFixture(), p = try f.profile(), dialogs = try dialogs(f)
            let folder = f.store.managedRoot(for: p)
            dialogs.response = answer
            dialogs.inspect = { alert in
                XCTAssertEqual(alert.buttons.map(\.title), ["移到废纸篓", "只从列表移除，保留数据", "取消"])
                XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["", "", "\u{1b}"])
                XCTAssertTrue(alert.buttons[0].hasDestructiveAction)
            }
            f.model.confirmDelete(p)
            try await finish(f)
            let listed = try f.store.load().contains { $0.id == p.id }
            XCTAssertEqual(listed, answer == .alertThirdButtonReturn)
            // 移到废纸篓后原目录不在；保留数据和取消都还在。
            XCTAssertEqual(f.files.fm.fileExists(atPath: folder.path), answer != .alertFirstButtonReturn)
        }
    }
}
