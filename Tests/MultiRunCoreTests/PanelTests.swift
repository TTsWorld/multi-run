import AppKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

private final class TestApplication: NSRunningApplication, @unchecked Sendable {
    private let identifier: String
    init(_ identifier: String) { self.identifier = identifier; super.init() }
    override var bundleIdentifier: String? { identifier }
    override var isTerminated: Bool { false }
}

@MainActor
private final class ObservedWorkspace: NSObject, RunningApplicationsSource {
    private var apps: [NSRunningApplication] = []
    @objc dynamic var runningApplications: [NSRunningApplication] { apps }
    func observeApplications(_ changed: @escaping () -> Void) -> NSKeyValueObservation {
        observe(\.runningApplications, options: [.initial]) { _, _ in changed() }
    }
    func insert(_ app: NSRunningApplication) {
        let indexes = IndexSet(integer: apps.count)
        willChange(.insertion, valuesAt: indexes, forKey: "runningApplications")
        apps.append(app)
        didChange(.insertion, valuesAt: indexes, forKey: "runningApplications")
    }
    func remove(at index: Int) {
        let indexes = IndexSet(integer: index)
        willChange(.removal, valuesAt: indexes, forKey: "runningApplications")
        apps.remove(at: index)
        didChange(.removal, valuesAt: indexes, forKey: "runningApplications")
    }
}

@MainActor
final class PanelTests: XCTestCase {
    func testCollapseStatePersistsAndActualPanelHeightShrinks() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try ControllerFixture()
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }))
        model.refresh()
        var height: CGFloat = 0
        let host = NSHostingView(rootView: PanelView(model: model, close: {}, onHeightChange: { height = $0 }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 700)
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let expanded = height
        model.toggleSection(.claude)
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertGreaterThan(expanded, height)
        XCTAssertTrue(try SettingsStore.read(paths: f.files.paths).collapsedSections.contains(.claude))
        XCTAssertFalse(window.isVisible)
        withExtendedLifetime(window) {}
    }

    func testMultiClaudeObserverReadsFullListForInsertionAndRemovalChanges() async {
        let workspace = ObservedWorkspace()
        var values: [Bool] = []
        let observation = AppDelegate.observeMultiClaude(in: workspace) { values.append($0) }
        for _ in 0..<20 { await Task.yield() }
        workspace.insert(TestApplication("me.somalabs.multiclaude"))
        for _ in 0..<20 { await Task.yield() }
        workspace.insert(TestApplication("test.other"))
        for _ in 0..<20 { await Task.yield() }
        workspace.remove(at: 0)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(values, [false, true, true, false])
        observation.invalidate()
    }

    func testOffscreenPanelReportsPositiveHeightAndGrowsWithProfiles() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try ControllerFixture()
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }))
        model.refresh()
        var height: CGFloat = 0
        let view = PanelView(model: model, close: {}, onHeightChange: { height = $0 })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 700)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertGreaterThan(height, 0)
        let initial = height
        _ = try f.files.store.create(client: .claude, name: "新增")
        model.refresh()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertGreaterThan(height, initial)
        XCTAssertFalse(window.isVisible)
        withExtendedLifetime(window) {}
    }

    func testUnclaimedEscapeReachesKeyPanelFallback() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let panel = KeyPanel(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 400),
                             styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        var cancelled = 0
        panel.onCancel = { cancelled += 1 }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        panel.keyDown(with: event)
        XCTAssertEqual(cancelled, 1)
        XCTAssertFalse(panel.isVisible)
    }

    func testPanelClosesWhenTheDesktopWindowTakesTheKeyboard() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        let desktop = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        desktop.isReleasedWhenClosed = false
        var key: NSWindow?
        let controller = PanelController(model: f.model, keyWindow: { key })
        let panel = controller.makePanelIfNeeded()
        func resign(to window: NSWindow?) async {
            key = window
            f.model.setPanelOpen(true)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
            // 面板的检查排在 0.1 秒后，更晚的任务一定在它之后执行。
            await withCheckedContinuation { done in DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { done.resume() } }
        }
        await resign(to: panel)
        XCTAssertTrue(f.model.panelOpen)
        await resign(to: desktop)
        XCTAssertFalse(f.model.panelOpen)
        await resign(to: nil)
        XCTAssertFalse(f.model.panelOpen)
        XCTAssertFalse(panel.isVisible)
    }

    func testPlacementRejectsUnreadyStatusWindowAndAnchorsToReportedScreenRect() throws {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 951.5)
        XCTAssertNil(PanelController.statusPlacement(buttonRect: NSRect(x: 0, y: -11, width: 16, height: 22),
                                                    windowFrame: NSRect(x: 0, y: 0, width: 16, height: 0), screenFrame: screen, visibleFrame: visible))
        let ready = try XCTUnwrap(PanelController.statusPlacement(buttonRect: NSRect(x: 919, y: 951.5, width: 33, height: 29),
                                                                 windowFrame: NSRect(x: 919, y: 951.5, width: 33, height: 29), screenFrame: screen, visibleFrame: visible))
        XCTAssertEqual(ready.anchor, NSPoint(x: 907, y: 945.5))
        XCTAssertEqual(ready.maximumHeight, 939.5)
        let fallback = PanelController.placement(buttonRect: nil, visibleFrame: visible)
        XCTAssertEqual(fallback.anchor, NSPoint(x: 1206, y: 945.5))
        XCTAssertGreaterThan(fallback.maximumHeight, 0)
    }

    // 读旁白实际取名字的地方：弹出菜单取图片的描述，按钮取按钮单元的标签。
    func testIconOnlyMenusReadTheirOwnNames() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        _ = try f.profile(.claude, "甲")
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func render(_ view: some View) -> [NSView] {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 580, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertFalse(window.isVisible)
            return views(host)
        }
        let popups = render(PanelView(model: f.model, close: {})).compactMap { $0 as? NSPopUpButton }
        XCTAssertEqual(popups.map { ($0.cell as? NSButtonCell)?.image?.accessibilityDescription }, ["Claude 操作", "Codex 操作"])
        let rows = render(AccountPage(model: f.model, client: .claude)).compactMap { $0 as? NSButton }
        XCTAssertEqual(rows.compactMap { $0.cell?.accessibilityLabel() }.filter { !$0.isEmpty }, ["默认 的更多操作", "甲 的更多操作"])
    }

    func testNoticesAddHeightAndGiveItBackWhenDismissed() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        var height: CGFloat = 0
        let host = NSHostingView(rootView: PanelView(model: f.model, close: {}, onHeightChange: { height = $0 }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 700)
        func settle() { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        settle()
        let quiet = height
        XCTAssertGreaterThan(quiet, 0)
        f.model.report("合成提示", userInitiated: false); settle()
        XCTAssertGreaterThan(height, quiet)
        f.model.dismissNotice("合成提示"); settle()
        XCTAssertEqual(height, quiet)
        XCTAssertFalse(window.isVisible)
    }

    func testOffscreenPanelLimitsListHeightToAvailableScreenSpace() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try ControllerFixture()
        for index in 0..<10 { _ = try f.files.store.create(client: .claude, name: "配置 \(index)") }
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }))
        model.refresh()
        model.report("超过屏幕时提示仍然固定在上面", userInitiated: false)
        var height: CGFloat = 0
        let host = NSHostingView(rootView: PanelView(model: model, close: {}, maximumHeight: 300, onHeightChange: { height = $0 }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertGreaterThan(height, 0)
        XCTAssertLessThanOrEqual(height, 300)
        XCTAssertFalse(window.isVisible)
        withExtendedLifetime(window) {}
    }
}
