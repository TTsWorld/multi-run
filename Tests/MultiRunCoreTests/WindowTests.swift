import AppKit
import Combine
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class WindowTests: XCTestCase {
    func testEveryWayOfLaunchingDecidesWhetherTheWindowShows() {
        func window(_ arguments: [String], quiet: Bool = false, login: Bool = false, link: Bool = false) -> LaunchWindow {
            LaunchWindow.initial(arguments: LaunchArguments(arguments)!, quiet: quiet, loginItem: login, openedByLink: link)
        }
        XCTAssertEqual(window([]), .front)
        XCTAssertEqual(window([], login: true), .hidden)
        XCTAssertEqual(window([], link: true), .hidden)
        XCTAssertEqual(window([], quiet: true), .hidden)
        XCTAssertEqual(window(["--update-restart"]), .hidden)
        XCTAssertEqual(window(["--update-restart", "--show-window"]), .behind)
        XCTAssertEqual(window(["--update-restart", "--show-window"], quiet: true), .hidden)
        XCTAssertEqual(LaunchArguments(["--update-restart", "--show-window"]), LaunchArguments(updateRestart: true, showWindow: true))
        XCTAssertNil(LaunchArguments(["--show-window"]))
        XCTAssertNil(LaunchArguments(["--snapshot", "a.png", "light"]))
    }

    func testLoginItemLaunchIsReadFromTheOpenApplicationEvent() {
        func event(_ id: UInt32, data: UInt32?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let data { event.setParam(NSAppleEventDescriptor(enumCode: data), forKeyword: AEKeyword(keyAEPropData)) }
            return event
        }
        XCTAssertTrue(LaunchWindow.isLoginItem(event(kAEOpenApplication, data: keyAELaunchedAsLogInItem)))
        XCTAssertFalse(LaunchWindow.isLoginItem(event(kAEOpenApplication, data: nil)))
        XCTAssertFalse(LaunchWindow.isLoginItem(event(kAEReopenApplication, data: keyAELaunchedAsLogInItem)))
        XCTAssertFalse(LaunchWindow.isLoginItem(nil))
    }

    func testNoticesOpenTheWindowOnlyWhenNothingShowsThemAndNeverStealFocus() {
        for (panel, window, active, expected) in [(true, false, false, NoticePresentation.none), (false, true, false, .none), (false, true, true, .none),
                                                  (false, false, true, .activate), (false, false, false, .orderFront)] {
            XCTAssertEqual(NoticePresentation.required(panelOpen: panel, windowOnScreen: window, appActive: active), expected)
        }
    }

    func testBackgroundNoticesDoNotRequestTheWindowAndShowLinkDoes() throws {
        let f = try AppModelFixture()
        var notices = 0, shown = 0
        f.model.onNotice = { notices += 1 }; f.model.onShowWindow = { shown += 1 }
        f.model.report("后台刷新发现的问题", userInitiated: false)
        XCTAssertEqual(f.model.notices, ["后台刷新发现的问题"])
        XCTAssertEqual(notices, 0)
        f.model.report("用户操作失败")
        XCTAssertEqual(notices, 1)
        f.model.handle(URL(string: "multirun://show")!)
        XCTAssertEqual(shown, 1); XCTAssertEqual(notices, 1)
    }

    func testWindowIsConfiguredToBeClosedAndReopenedByTheAppAndItsTitleFollowsThePage() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        let controller = WindowController(model: f.model, remembersFrame: false)
        let window = controller.window
        XCTAssertFalse(window.isVisible); XCTAssertFalse(controller.isOpen); XCTAssertFalse(controller.isOnScreen)
        XCTAssertFalse(window.isRestorable); XCTAssertFalse(window.isReleasedWhenClosed)
        XCTAssertEqual(window.frame.size, WindowController.defaultSize)
        XCTAssertEqual(window.contentMinSize, NSSize(width: 680, height: 440))
        XCTAssertEqual(window.frameAutosaveName, "")
        XCTAssertEqual(window.title, "Claude"); XCTAssertEqual(window.subtitle, "都没有运行")
        _ = f.running(p); try f.controller.refresh()
        for _ in 0..<200 where window.subtitle != "1 个运行中" { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(window.subtitle, "1 个运行中")
        f.model.page = .settings
        for _ in 0..<200 where window.title != "设置" { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(window.title, "设置"); XCTAssertEqual(window.subtitle, "")
        XCTAssertEqual(WindowController.titles(page: .about, running: 3).title, "关于")
        XCTAssertEqual(WindowController.titles(page: .accounts(.codex), running: 2).subtitle, "2 个运行中")
        // 不让 SwiftUI 有机会把弹窗真正呈现出来。
        f.model.sheet = .imports
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertNil(f.model.sheet)
    }

    func testTitleBarAndSidebarStayPutOnEveryPage() async throws {
        let f = try AppModelFixture()
        _ = try f.profile()
        let window = WindowController(model: f.model, remembersFrame: false).window
        // 账号页的列表也是表格，按样式认侧栏。
        func table(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.effectiveStyle == .sourceList { return table }
            return view.subviews.lazy.compactMap(table).first
        }
        func layout() throws -> [CGFloat] {
            let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
            let button = close.convert(close.bounds, to: nil)
            let sidebar = try XCTUnwrap(table(window.contentView!))
            return [window.frame.height - window.contentLayoutRect.height, button.minX, window.frame.height - button.maxY,
                    window.frame.height - sidebar.convert(sidebar.rect(ofRow: 0), to: nil).maxY]
        }
        for visible in [true, false] {
            f.model.sidebarVisible = visible
            for page in [Page.accounts(.claude), .accounts(.codex), .settings, .about] {
                f.model.page = page
                // 工具栏由 SwiftUI 异步换上。
                for _ in 0..<15 { try await Task.sleep(nanoseconds: 20_000_000) }
                // 52 是带工具栏的标题栏；侧栏第一行紧贴在它下面，多出来的留白会在第一次弹窗时消失。
                XCTAssertEqual(try layout(), [52, 19, 19, 52], "\(visible) \(page)")
                XCTAssertFalse(window.toolbar?.items.isEmpty ?? true, "\(visible) \(page)")
            }
        }
        XCTAssertFalse(window.isVisible)
    }

    func testShowPutsTheWindowInFrontEvenWhenActivationIsRefused() async throws {
        // 禁止激活的进程等同于系统拒绝激活；窗口全透明，屏幕上看不到。
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        let controller = WindowController(model: f.model, remembersFrame: false)
        controller.window.alphaValue = 0; controller.window.ignoresMouseEvents = true
        defer { controller.hide() }
        controller.show()
        // 只数和它重叠的窗口：别的显示器上的窗口（比如全屏应用的工具栏）排在前面也盖不到它。
        func position() -> Int? {
            let windows = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [])
                .filter { $0[kCGWindowLayer as String] as? Int == 0 }
            func ours(_ window: [String: Any]) -> Bool { window[kCGWindowNumber as String] as? Int == controller.window.windowNumber }
            func bounds(_ window: [String: Any]) -> CGRect {
                (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            }
            guard let own = windows.first(where: ours) else { return nil }
            return windows.filter { bounds($0).intersects(bounds(own)) }.firstIndex(where: ours)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while position() != 0 && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(position(), 0)
        XCTAssertFalse(NSApp.isActive)
    }

    func testSheetsAllowQuittingAndImportClosesOnEscapeAndReturn() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        // 弹窗内容直接放进不显示的窗口。
        func host(_ view: some View) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 500, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            XCTAssertTrue(window.preventsApplicationTerminationWhenModal)
            window.contentView = NSHostingView(rootView: view)
            window.contentView!.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertFalse(window.isVisible)
            return window
        }
        XCTAssertFalse(host(NewProfileSheet(model: f.model, client: .claude, color: 1)).preventsApplicationTerminationWhenModal)
        let settings = ProfileSettingsSheet(model: f.model, form: f.model.settingsForm(for: .system(.claude)))
        XCTAssertFalse(host(settings).preventsApplicationTerminationWhenModal)
        let window = host(ImportSheet(model: f.model))
        XCTAssertFalse(window.preventsApplicationTerminationWhenModal)
        for (characters, code) in [("\u{1b}", UInt16(53)), ("\r", 36)] {
            f.model.sheet = .imports
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            XCTAssertTrue(window.performKeyEquivalent(with: event), "按键 \(code) 没有人处理")
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNil(f.model.sheet, "按键 \(code) 没有关掉弹窗")
        }
    }

    func testGroupExplanationDiffersByClient() {
        XCTAssertEqual(InfoButton.group(.claude).text, """
        共用：CLAUDE.md、记忆、skills、插件和设置，Claude Code 的会话历史，终端里 Claude Code 的登录。
        仍然分开：桌面端的登录和聊天。
        退出分组就恢复自己原来的。
        """)
        XCTAssertEqual(InfoButton.group(.codex).text, """
        共用：AGENTS.md、规则、prompts，自己装的技能。
        仍然分开：登录、会话、记忆、config.toml、插件。
        退出分组就恢复自己原来的。
        """)
    }

    func testOnlyRealGroupsGetAnInfoButton() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        let first = try f.profile(.claude, "甲")
        _ = try f.profile(.claude, "乙")
        let host = NSHostingView(rootView: AccountPage(model: f.model, client: .claude))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 580, height: 540), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        // 行尾的"更多"按钮之外，页面里的 AppKit 按钮只有分组说明。
        func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        func infoButtons() -> [NSButton] {
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)); host.layoutSubtreeIfNeeded()
            return buttons(host).filter { $0.toolTip?.hasSuffix("的更多操作") != true }
        }
        XCTAssertEqual(infoButtons().count, 0)
        try f.store.setGroup(first, to: .defaultAccount); f.model.refresh()
        XCTAssertEqual(f.model.profileRuns(.claude).map(\.title), [nil, "默认账号"])
        XCTAssertEqual(infoButtons().count, 1)
        XCTAssertFalse(window.isVisible)
    }

    func testIdleRefreshPublishesNothing() throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.model.refresh(); f.model.refresh()
        var changes = 0
        let observation = f.model.objectWillChange.sink { changes += 1 }
        for _ in 0..<3 { try f.controller.refresh() }
        XCTAssertEqual(changes, 0)
        withExtendedLifetime(observation) {}
    }

    func testRowStatusAndButtonsFollowTheInstanceState() {
        for (state, copying, text, actions) in [(InstanceState.stopped, false, "未运行", RowStatus.Actions.open),
                                                (.running, false, "运行中", .quitAndSwitch), (.starting, false, "正在启动", .progress),
                                                (.stopping, false, "正在退出", .progress), (.running, true, "正在复制", .progress), (.stopped, true, "正在复制", .progress)] {
            let status = RowStatus(state: state, copying: copying, isDefault: false)
            XCTAssertEqual(status.text, text); XCTAssertEqual(status.actions, actions)
            XCTAssertEqual(status.running, state == .running && !copying)
            XCTAssertEqual(RowStatus(state: state, copying: copying, isDefault: true).text, text + " · 平时使用的账号")
        }
    }

    func testNewProfileFormRefusesEmptyNamesAndKeepsDuplicateErrorsInTheSheet() throws {
        let f = try AppModelFixture()
        _ = try f.profile(.claude, "工作")
        var shown = 0
        f.model.onNotice = { shown += 1 }
        var form = NewProfileForm(color: f.model.nextColor(.claude))
        XCTAssertEqual(form.color, 2)
        func submit() -> Bool { form.submit { try f.model.createProfile(.claude, name: $0, color: $1) } }
        form.name = "  "
        XCTAssertFalse(form.canCreate); XCTAssertFalse(submit()); XCTAssertNil(form.error)
        form.name = "工作"
        XCTAssertFalse(submit())
        XCTAssertTrue(form.error?.contains("同名") == true)
        XCTAssertTrue(f.model.notices.isEmpty); XCTAssertEqual(shown, 0)
        form.name = "个人"
        XCTAssertNil(form.error)
        form.color = 6
        XCTAssertTrue(submit())
        XCTAssertEqual(f.model.profiles.first { $0.name == "个人" }?.color, 6)
        XCTAssertThrowsError(try f.model.createProfile(.claude, name: "越界", color: 8))
        XCTAssertFalse(try f.store.load().contains { $0.name == "越界" })
    }

    func testImportKeepsImportedRowsAndReportsFailuresInTheSheet() throws {
        let f = try AppModelFixture()
        let first = try f.files.directory("user/Library/Application Support/Claude-咨询")
        let second = try f.files.directory("user/Library/Application Support/Claude-归档")
        f.model.showImports()
        XCTAssertEqual(f.model.sheet, .imports)
        XCTAssertEqual(f.model.candidates.map(\.name).sorted(), ["咨询", "归档"])
        let candidate = try XCTUnwrap(f.model.candidates.first { $0.name == "咨询" })
        f.model.importCandidate(candidate)
        f.model.importCandidate(candidate)
        XCTAssertEqual(f.model.importedCandidates, [candidate.id])
        XCTAssertEqual(f.model.candidates.count, 2); XCTAssertNil(f.model.importError)
        XCTAssertEqual(try f.store.load().filter { $0.origin == .imported }.map(\.name), ["咨询"])
        try f.files.fm.removeItem(at: second)
        f.model.importCandidate(try XCTUnwrap(f.model.candidates.first { $0.name == "归档" }))
        XCTAssertTrue(f.model.importError?.contains("不存在") == true)
        XCTAssertTrue(f.model.notices.isEmpty)
        f.model.showImports()
        XCTAssertTrue(f.model.candidates.isEmpty); XCTAssertTrue(f.model.importedCandidates.isEmpty); XCTAssertNil(f.model.importError)
        XCTAssertTrue(f.files.fm.fileExists(atPath: first.path))
    }

    func testConfirmationsAttachToTheMainWindowOnlyWhenStartedOutsideThePanel() throws {
        let f = try AppModelFixture(), p = try f.profile()
        let dialogs = try XCTUnwrap(f.model.dialogs as? RecordingDialogs)
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        f.model.onClosePanel = { f.model.setPanelOpen(false) }
        defer { f.model.onClosePanel = nil }
        f.model.confirmDelete(p)
        f.model.visibleWindow = { window }
        f.model.confirmDelete(p)
        f.model.setPanelOpen(true)
        f.model.confirmDelete(p)
        XCTAssertEqual(dialogs.windows, [nil, window, nil])

        var routes: [String] = []
        let system = SystemDialogs(sheet: { _, parent in routes.append(parent === window ? "sheet" : "?"); return .alertFirstButtonReturn },
                                   standalone: { _ in routes.append("standalone"); return .cancel })
        XCTAssertEqual(system.runModal(NSAlert(), on: window), .alertFirstButtonReturn)
        XCTAssertEqual(system.runModal(NSAlert(), on: nil), .cancel)
        XCTAssertEqual(routes, ["sheet", "standalone"])
    }
}
