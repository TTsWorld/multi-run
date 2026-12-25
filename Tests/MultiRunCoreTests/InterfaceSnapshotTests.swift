import AppKit
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

// 用演示数据打开真实的窗口和面板，供人逐张查看。设了 MULTIRUN_SNAPSHOTS=<目录> 才执行。
// 下面的子类把同样的场景用英文再截一遍。
@available(macOS 14.4, *)
@MainActor
class InterfaceSnapshotTests: XCTestCase {
    var filePrefix: String { "" }
    private static var long: String {
        L("给客户做演示用的这个账号名字特别特别长一直写到放不下为止 Enterprise Sandbox", "A profile for client demos whose name keeps going until it no longer fits Enterprise Sandbox")
    }

    // 账号图标读本机装的官方客户端，只读图标和版本号；进程、程序坞、登录项全是假的。
    @MainActor private final class Demo {
        let files: Fixture
        let store: ProfileStore
        let workspace = FakeWorkspace()
        let locator: ClientLocator
        let controller: InstanceController
        let model: AppModel
        private var nextPID: pid_t = 4000

        init(installed: Bool = true, dialogs: (any DialogSystem)? = nil) throws {
            files = try Fixture(); store = files.store
            locator = ClientLocator(home: files.paths.userHome,
                                    applications: installed ? URL(fileURLWithPath: "/Applications") : try files.directory("no-applications"),
                                    registered: { _ in nil })
            let workspace = self.workspace, clock = TestClock()
            controller = InstanceController(store: store, runtimes: RuntimeActions().store(root: files.paths.runtimes), locator: locator,
                                            accounts: AccountOperations(store: store, openFiles: IntegrationOpenFiles()),
                                            claudeCodeSessions: ClaudeCodeSessions(processes: { [] }, environment: { _ in nil }), workspace: workspace,
                                            readArguments: { workspace.arguments[$0] }, now: { clock.value }, pause: { await clock.pause() })
            let recorder = SystemCallRecorder(file: files.paths.systemCalls)
            let launchers = AccountLaunchers(store: store, locator: locator,
                                             launchers: LauncherStore(root: files.paths.launchers, system: RecordingLauncherSystem(recorder: recorder)),
                                             dock: DockTiles(ownedApplications: [], system: RecordingDockSystem(recorder: recorder), schedule: { _, _ in }),
                                             makeIcon: { _, _ in Data() })
            model = AppModel(store: store, controller: controller, relay: nil, locator: locator, accountLaunchers: launchers,
                             dialogs: dialogs ?? RecordingDialogs(recorder: recorder))
            model.updatePrompt = RecordingUpdatePresentation(recorder: recorder)
            model.refresh()
        }

        @discardableResult
        func add(_ client: ClientKind, _ name: String, group: GroupReference? = nil, running: Bool = false) throws -> Profile {
            var profile = try store.create(client: client, name: name)
            if let group { try store.setGroup(profile, to: group); profile.group = group }
            model.refresh()
            if running { run(profile) }
            return profile
        }
        func run(_ profile: Profile) {
            guard let app = locator.find(profile.client) else { return }
            nextPID += 1
            _ = workspace.add(pid: nextPID, app: app.url,
                              args: ["fake"] + (store.directories(for: profile).data.map { ["--user-data-dir=" + $0.path] } ?? []),
                              bundle: app.bundleIdentifier)
            model.refresh()
        }
        static func usual() throws -> Demo {
            let demo = try Demo()
            try demo.add(.claude, L("工作", "Work"), running: true)
            try demo.add(.claude, L("个人", "Personal"))
            let team = try demo.store.withLoadedCatalog { _ in ProfileGroup(client: .claude, name: L("客户项目", "Client Projects")) }
            try demo.store.save(ProfileStore.Catalog(profiles: demo.store.load(), groups: [team]))
            try demo.add(.claude, L("客户 A", "Client A"), group: .group(team.id))
            try demo.add(.claude, L("客户 B", "Client B"), group: .group(team.id), running: true)
            demo.run(.system(.codex))
            try demo.add(.codex, L("工作", "Work"), running: true)
            try demo.add(.codex, L("个人", "Personal"))
            return demo
        }
    }

    private var output = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["MULTIRUN_SNAPSHOTS"] else {
            throw XCTSkip("设置 MULTIRUN_SNAPSHOTS=<目录> 后生成界面截图")
        }
        output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.accessory)
    }
    override func tearDown() async throws { NSApplication.shared.appearance = nil }

    func testAccountPages() async throws {
        let demo = try Demo.usual()
        try await captureWindow(demo, "claude")
        demo.model.page = .accounts(.codex)
        try await captureWindow(demo, "codex")
        demo.model.page = .accounts(.claude)
        demo.model.sidebarVisible = false
        try await captureWindow(demo, "sidebar-hidden")
        let states = try Demo.usual()
        for (profile, state) in zip(states.model.profiles.dropFirst(), [InstanceState.starting, .stopping]) {
            states.controller.states[profile.id] = state
        }
        states.model.copyingProfiles = [states.model.profiles[3].id]
        try await captureWindow(states, "busy", refresh: false)
    }

    func testEmptyAndMissingClient() async throws {
        let first = try Demo()
        try await captureWindow(first, "only-default")
        try await capturePanel(first, "panel-default")
        try await captureWindow(first, "only-default-min", size: WindowController.minimumSize)
        let missing = try Demo(installed: false)
        try await captureWindow(missing, "no-client")
    }

    func testNoticesIncludingSignIn() async throws {
        let demo = try Demo.usual()
        try await demo.model.signIn.start(demo.model.profiles[1])
        await demo.model.remove(try XCTUnwrap(demo.model.profiles.first { $0.client == .claude && $0.name == L("个人", "Personal") }))
        try await captureWindow(demo, "notices", refresh: false)
        try await capturePanel(demo, "panel-notices")
        demo.model.signIn.finish()
    }

    func testManyProfilesWithLongNames() async throws {
        let demo = try Demo.usual()
        try demo.add(.claude, Self.long, running: true)
        for index in 1...14 { try demo.add(.claude, L("项目 \(index)", "Project \(index)")) }
        try await captureWindow(demo, "many")
        try await capturePanel(demo, "panel-many")
        let narrow = try Demo()
        try narrow.add(.claude, Self.long, running: true)
        try narrow.add(.claude, Self.long + " 2")
        try await captureWindow(narrow, "minimum", size: WindowController.minimumSize)
        try await capturePanel(narrow, "panel-long")
    }

    func testSettingsAndAbout() async throws {
        let demo = try Demo.usual()
        demo.model.page = .settings
        try await captureWindow(demo, "settings")
        try await captureWindow(demo, "settings-full", size: NSSize(width: 780, height: 900))
        try await captureWindow(demo, "settings-min", size: WindowController.minimumSize)
        demo.model.updateResult = .downloadPage(L("应用所在目录不可写，请打开下载页，下载后手动替换 Multi-run。",
                                                  "The folder containing the app isn’t writable. Open the download page, download the new version, and replace Multi-run manually."))
        try await captureWindow(demo, "settings-update", size: NSSize(width: 680, height: 900))
        demo.model.page = .about
        try setApplicationIcon(demo)
        try await captureWindow(demo, "about")
        try await captureWindow(demo, "about-min", size: WindowController.minimumSize)
    }

    func testNewProfileSheet() async throws {
        let demo = try Demo.usual()
        try await captureSheet(demo, "new", red: false, present: { demo.model.sheet = .newProfile(.claude) })
        try await captureSheet(demo, "new-error", red: true, present: { demo.model.sheet = .newProfile(.claude) }) { sheet in
            try Self.submit(L("工作", "Work"), in: sheet)
        }
    }

    func testProfileSettingsSheet() async throws {
        let demo = try Demo.usual()
        demo.model.settingsChanged { $0.launcherApps = true }
        let profiles = demo.model.profiles
        let work = try XCTUnwrap(profiles.first { $0.client == .claude && $0.origin != .system })
        let codex = try XCTUnwrap(profiles.first { $0.client == .codex && $0.origin != .system })
        let size = NSSize(width: 780, height: 820)
        func present(_ profile: Profile) -> () -> Void { { demo.model.sheet = .profileSettings(profile.id) } }
        try await captureSheet(demo, "profile", size: size, red: false, present: present(work))
        try await captureSheet(demo, "profile-default", size: size, present: present(.system(.claude)))
        try await captureSheet(demo, "profile-codex", size: size, present: present(codex))
        // 选择框在测试里点不开，把选好"新建分组…"的表单直接交给弹窗。
        var form = demo.model.settingsForm(for: work)
        form.values.group = .new
        form.groupName = L("客户项目二期", "Client Projects, Phase 2")
        try await captureAttached(demo, "profile-new-group", size: size, ProfileSettingsSheet(model: demo.model, form: form))
        try await captureSheet(demo, "profile-error", size: size, red: true, present: present(work)) { sheet in
            try Self.submit(L("个人", "Personal"), in: sheet)
        }
        try await captureSheet(demo, "profile-min", size: WindowController.minimumSize, present: present(work))
    }

    // 在第一个输入框里换上这段文字再回车。
    private static func submit(_ text: String, in sheet: NSWindow) throws {
        let field = try XCTUnwrap(find(NSTextField.self, in: sheet.contentView!) { $0.isEditable })
        XCTAssertTrue(sheet.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    func testEmptyGroup() async throws {
        let demo = try Demo.usual()
        let groups = try demo.store.loadGroups() + [ProfileGroup(client: .claude, name: L("归档", "Archive"))]
        try demo.store.save(ProfileStore.Catalog(profiles: demo.store.load(), groups: groups))
        demo.model.refresh()
        try await captureWindow(demo, "empty-group", size: NSSize(width: 780, height: 720))
    }

    // 导入弹窗里没有焦点控件，回车和 Esc 都要能关掉；开关弹窗前后侧栏不能移动。
    func testSheetKeysAndSidebarPosition() async throws {
        let demo = try Demo.usual()
        let controller = WindowController(model: demo.model, remembersFrame: false)
        show(controller.window)
        defer { controller.hide() }
        try await settle()
        func row() throws -> CGFloat {
            // 账号页的列表也是表格，按样式认侧栏。
            let table = try XCTUnwrap(Self.find(NSTableView.self, in: controller.window.contentView!) { $0.effectiveStyle == .sourceList })
            return controller.window.frame.height - table.convert(table.rect(ofRow: 0), to: nil).maxY
        }
        let before = try row()
        for (characters, code) in [("\u{1b}", UInt16(53)), ("\r", 36)] {
            demo.model.showImports()
            try await wait { controller.window.attachedSheet != nil }
            let sheet = try XCTUnwrap(controller.window.attachedSheet)
            try await settle()
            XCTAssertEqual(try row(), before)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
                                                       context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            XCTAssertTrue(sheet.performKeyEquivalent(with: event))
            try await wait { demo.model.sheet == nil && controller.window.attachedSheet == nil }
            XCTAssertEqual(try row(), before)
        }
    }

    func testImportSheet() async throws {
        let demo = try Demo.usual()
        let support = "user/Library/Application Support/"
        _ = try demo.files.directory(support + L("Claude-咨询", "Claude-Consulting"))
        _ = try demo.files.directory(support + L("Claude-一个目录名很长很长的旧配置 need-to-truncate-in-the-middle", "Claude-an-old-setup-with-a-very-long-folder-name-need-to-truncate-in-the-middle"))
        let data = try demo.files.directory("user/codex-profiles/research/data"), home = try demo.files.directory("user/codex-profiles/research/home")
        try Data("alias open-codex-\(L("研究", "Research"))='open -n -a ChatGPT --env CODEX_HOME=\(home.path) --args --user-data-dir=\(data.path)'\n".utf8)
            .write(to: demo.files.paths.userHome.appendingPathComponent(".zshrc"))
        let helper = try demo.files.directory("user/codex-helper/data"), helperHome = try demo.files.directory("user/codex-helper/home")
        try JSONSerialization.data(withJSONObject: [["name": L("实验", "Lab"), "status": "active", "paths": ["userDataDir": helper.path, "codexHome": helperHome.path]]])
            .write(to: try demo.files.directory(support + "codex-profile-manager").appendingPathComponent("profiles.json"))
        let legacy = try demo.files.directory("user/multiclaude/old")
        try PropertyListSerialization.data(fromPropertyList: ["profiles": JSONSerialization.data(withJSONObject: [["name": L("旧账号", "Old account"), "dir": legacy.path]])], format: .xml, options: 0)
            .write(to: try demo.files.directory("user/Library/Preferences").appendingPathComponent("me.somalabs.multiclaude.plist"))
        try demo.store.removeLocked(try demo.add(.claude, L("之前的项目", "Earlier project")), isRunning: { _ in false })
        demo.model.refresh()
        try await captureSheet(demo, "import", present: { demo.model.showImports() }) { _ in
            demo.model.importCandidate(try XCTUnwrap(demo.model.candidates.first))
        }
        // 行数少一些，几种来源都露得出来。
        let sources = try Demo.usual()
        let data2 = try sources.files.directory("user/codex-helper/data"), home2 = try sources.files.directory("user/codex-helper/home")
        try JSONSerialization.data(withJSONObject: [["name": L("实验", "Lab"), "status": "active", "paths": ["userDataDir": data2.path, "codexHome": home2.path]]])
            .write(to: try sources.files.directory(support + "codex-profile-manager").appendingPathComponent("profiles.json"))
        let data3 = try sources.files.directory("user/alias/data"), home3 = try sources.files.directory("user/alias/home")
        try Data("alias open-codex-\(L("研究", "Research"))='open -n -a ChatGPT --env CODEX_HOME=\(home3.path) --args --user-data-dir=\(data3.path)'\n".utf8)
            .write(to: sources.files.paths.userHome.appendingPathComponent(".zshrc"))
        try sources.store.removeLocked(try sources.add(.claude, L("之前的项目", "Earlier project")), isRunning: { _ in false })
        sources.model.refresh()
        try await captureSheet(sources, "import-sources", present: { sources.model.showImports() })
        let empty = try Demo.usual()
        try await captureSheet(empty, "import-empty", present: { empty.model.showImports() })
    }

    // 点分组名旁的图标，截气泡打开的样子。
    func testGroupPopover() async throws {
        for client in ClientKind.allCases {
            let demo = try Demo.usual()
            if client == .codex {
                try demo.store.setGroup(try XCTUnwrap(demo.model.profiles.first { $0.client == .codex && $0.origin != .system }), to: .defaultAccount)
                demo.model.refresh()
                demo.model.page = .accounts(.codex)
            }
            try await appearances { suffix in
                let controller = WindowController(model: demo.model, remembersFrame: false)
                show(controller.window)
                defer { controller.window.orderOut(nil) }
                try await settle()
                // 行尾的"更多"按钮之外，页面里的 AppKit 按钮只有分组说明。
                let button = try XCTUnwrap(Self.find(NSButton.self, in: controller.window.contentView!) { $0.toolTip?.contains(L("的更多操作", "More actions for")) != true && $0.frame.width < 30 && String(describing: type(of: $0)).contains("SwiftUI") })
                let before = Set(NSApp.windows.map(\.windowNumber))
                button.performClick(nil)
                var popover: NSWindow?
                try await wait { popover = NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible }; return popover != nil }
                // 说明有好几行；被段标题的单行限制截掉时气泡只有一行高。
                XCTAssertGreaterThan(popover!.frame.height, 90)
                // 单独截气泡会把父窗口缩进气泡的尺寸里，从父窗口截才是原样。
                try await save(controller.window, "group-popover-\(client.rawValue)-" + suffix)
                XCTAssertFalse(NSApp.isActive)
                popover?.close()
                try await settle()
            }
        }
    }

    // 确认框走真实的附着路径，只是不激活应用。
    private struct BackgroundDialogs: DialogSystem {
        func activate() {}
        func runModal(_ alert: NSAlert, on window: NSWindow?) -> NSApplication.ModalResponse { SystemDialogs().runModal(alert, on: window) }
    }

    func testConfirmationSheet() async throws {
        let demo = try Demo(dialogs: BackgroundDialogs())
        let profile = try demo.add(.claude, L("工作", "Work"))
        try await captureDialog(demo, "confirm") { demo.model.confirmDelete(profile) }
        XCTAssertTrue(demo.model.profiles.contains { $0.id == profile.id })
    }

    func testDialogsWithLongerText() async throws {
        let demo = try Demo(dialogs: BackgroundDialogs())
        let codex = try demo.add(.codex, L("工作", "Work"), running: true)
        try await captureDialog(demo, "duplicate") { demo.model.confirmDuplicate(codex) }
        demo.model.page = .settings
        try await captureDialog(demo, "reopen") { demo.model.confirmReopen() }
    }

    private func captureDialog(_ demo: Demo, _ scene: String, present: @escaping @MainActor () -> Void) async throws {
        try await appearances { suffix in
            let controller = WindowController(model: demo.model, remembersFrame: false)
            show(controller.window)
            defer { controller.hide() }
            demo.model.visibleWindow = { controller.window }
            try await settle()
            // 模态循环里还要能跑主队列上的任务，不能从 Swift 任务里直接调用。
            var returned = false
            RunLoop.main.perform { MainActor.assumeIsolated { present(); returned = true } }
            try await wait { controller.window.attachedSheet != nil }
            let sheet = try XCTUnwrap(controller.window.attachedSheet)
            try await save(controller.window, scene + "-" + suffix)
            XCTAssertFalse(NSApp.isActive)
            let dismiss = [L("取消", "Cancel"), L("以后", "Later")]
            try XCTUnwrap(Self.find(NSButton.self, in: sheet.contentView!) { dismiss.contains($0.title) }).performClick(nil)
            try await wait { returned && controller.window.attachedSheet == nil }
        }
    }

    func testPanel() async throws {
        try await capturePanel(try Demo.usual(), "panel")
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView, where matches: (T) -> Bool) -> T? {
        if let found = view as? T, matches(found) { return found }
        for child in view.subviews { if let found = find(type, in: child, where: matches) { return found } }
        return nil
    }

    private func setApplicationIcon(_ demo: Demo) throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let compiled = try demo.files.directory("icon")
        let result = try runFileTool("/usr/bin/xcrun", ["actool", project.appendingPathComponent("Resources/AppIcon.icon").path, "--compile", compiled.path,
                                                        "--app-icon", "AppIcon", "--platform", "macosx", "--minimum-deployment-target", "14.0",
                                                        "--output-partial-info-plist", compiled.appendingPathComponent("Info.plist").path],
                                     environment: ["DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer"])
        XCTAssertEqual(result.0, 0, result.1)
        NSApp.applicationIconImage = try XCTUnwrap(NSImage(contentsOf: compiled.appendingPathComponent("AppIcon.icns")))
    }

    private func appearances(_ body: (String) async throws -> Void) async throws {
        for (suffix, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: name)
            try await body(suffix)
        }
    }

    // 固定放在主显示器上：副屏熄屏或被全屏应用占着时，那里的窗口经常截不下来。
    private func show(_ window: NSWindow) {
        if let screen = NSScreen.screens.first?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: screen.midX - window.frame.width / 2, y: max(screen.minY, screen.midY - window.frame.height / 2)))
        }
        window.orderBack(nil)
    }

    private func captureWindow(_ demo: Demo, _ scene: String, size: NSSize? = nil, refresh: Bool = true) async throws {
        try await appearances { suffix in
            let controller = WindowController(model: demo.model, remembersFrame: false)
            if let size { controller.window.setContentSize(size) }
            show(controller.window)
            defer { controller.window.orderOut(nil) }
            if refresh { demo.model.refresh() }
            try await save(controller.window, scene + "-" + suffix)
            XCTAssertFalse(NSApp.isActive)
        }
    }

    // red 不为 nil 时核对弹窗里有没有红字：只截图看不出界面上漏了报错。
    private func captureSheet(_ demo: Demo, _ scene: String, size: NSSize? = nil, red: Bool? = nil, present: @escaping () -> Void,
                              prepare: ((NSWindow) throws -> Void)? = nil) async throws {
        try await appearances { suffix in
            let controller = WindowController(model: demo.model, remembersFrame: false)
            if let size { controller.window.setContentSize(size) }
            show(controller.window)
            defer { controller.hide() }
            try await settle()
            present()
            try await wait { controller.window.attachedSheet != nil }
            let sheet = try XCTUnwrap(controller.window.attachedSheet)
            try await settle()
            XCTAssertFalse(sheet.preventsApplicationTerminationWhenModal, "弹窗开着时也要能退出")
            if let prepare { try prepare(sheet) }
            try await save(controller.window, scene + "-window-" + suffix)
            // 单独截弹窗会连父窗口一起缩小，改为从父窗口的原尺寸截图里裁出来。
            let parent = controller.window.frame, frame = sheet.frame
            try await save(controller.window, scene + "-" + suffix,
                           cropping: CGRect(x: frame.minX - parent.minX, y: parent.maxY - frame.maxY, width: frame.width, height: frame.height))
            if let red { XCTAssertEqual(try redPixels(scene + "-" + suffix) > 100, red, scene + "-" + suffix) }
            demo.model.sheet = nil
            try await wait { controller.window.attachedSheet == nil }
        }
    }

    private func captureAttached(_ demo: Demo, _ scene: String, size: NSSize, _ view: some View) async throws {
        try await appearances { suffix in
            let controller = WindowController(model: demo.model, remembersFrame: false)
            controller.window.setContentSize(size)
            show(controller.window)
            defer { controller.hide() }
            try await settle()
            let sheet = NSWindow(contentViewController: NSHostingController(rootView: view))
            sheet.styleMask = [.titled, .fullSizeContentView]
            controller.window.beginSheet(sheet, completionHandler: nil)
            try await wait { controller.window.attachedSheet === sheet }
            try await settle()
            let parent = controller.window.frame, frame = sheet.frame
            try await save(controller.window, scene + "-" + suffix,
                           cropping: CGRect(x: frame.minX - parent.minX, y: parent.maxY - frame.maxY, width: frame.width, height: frame.height))
            controller.window.endSheet(sheet)
        }
    }

    private func redPixels(_ name: String) throws -> Int {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: output.appendingPathComponent(filePrefix + name + ".png"))))
        var count = 0, pixel = [Int](repeating: 0, count: 5)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                bitmap.getPixel(&pixel, atX: x, y: y)
                // 系统红；调色板里的橙和粉，绿或蓝的分量都高得多。
                if pixel[0] > 200 && pixel[1] < 90 && pixel[2] < 90 { count += 1 }
            }
        }
        return count
    }

    private func capturePanel(_ demo: Demo, _ scene: String) async throws {
        try await appearances { suffix in
            let controller = PanelController(model: demo.model)
            let panel = controller.makePanelIfNeeded()
            // 菜单层级的窗口排到最后也会盖住别的应用。
            panel.level = .normal
            defer { panel.orderOut(nil) }
            panel.orderBack(nil)
            try await settle()
            panel.setFrameOrigin(NSPoint(x: 80, y: 80))
            try await save(panel, scene + "-" + suffix)
        }
    }

    private func settle() async throws {
        for _ in 0..<10 { try await Task.sleep(nanoseconds: 30_000_000) }
    }
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition())
    }

    // 连续两张相同才算画完；有进度圈时画面一直在变，到时限就用最后一张。
    private func save(_ window: NSWindow, _ name: String, cropping: CGRect? = nil) async throws {
        try await settle()
        var previous: Data?
        for _ in 0..<12 {
            // ScreenCaptureKit 偶尔起不了流（InvalidTransition 或 -3811），等一下再截。
            if let data = try? await capture(window, cropping: cropping) {
                if data == previous { break }
                previous = data
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        try XCTUnwrap(previous).write(to: output.appendingPathComponent(filePrefix + name + ".png"))
    }
    private func capture(_ window: NSWindow, cropping: CGRect?) async throws -> Data {
        let content: SCShareableContent = try await withCheckedThrowingContinuation { continuation in
            SCShareableContent.getCurrentProcessShareableContent { content, error in
                if let content { continuation.resume(returning: content) }
                else { continuation.resume(throwing: error ?? MultiRunError("无法读取本进程的窗口")) }
            }
        }
        let target = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        configuration.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        configuration.showsCursor = false; configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let scale = CGFloat(filter.pointPixelScale)
        let result = try cropping.map { try XCTUnwrap(image.cropping(to: $0.applying(CGAffineTransform(scaleX: scale, y: scale)))) } ?? image
        return try XCTUnwrap(NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]))
    }
}

@available(macOS 14.4, *)
final class EnglishInterfaceSnapshotTests: InterfaceSnapshotTests {
    override var filePrefix: String { "en-" }
    override func setUp() async throws {
        try await super.setUp()
        AppLanguage.current = .english
    }
    override func tearDown() async throws {
        AppLanguage.current = .chinese
        try await super.tearDown()
    }
}
