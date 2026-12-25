import AppKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class AccountMenuTests: XCTestCase {
    private func menu(_ f: AppModelFixture, _ profile: Profile) -> NSMenu {
        AccountMenu(profile: f.model.profiles.first { $0.id == profile.id }!, model: f.model).make()
    }
    private func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
    private func item(_ menu: NSMenu, _ title: String) throws -> ActionMenuItem { try XCTUnwrap(menu.items.first { $0.title == title } as? ActionMenuItem) }

    func testMenuHoldsOnlyTheActionsThatApply() throws {
        let f = try AppModelFixture(), p = try f.profile(.claude, "甲")
        XCTAssertEqual(titles(menu(f, p)), ["打开", "登录…", "在终端打开 Claude Code", "-", "分身设置…", "复制分身…", "-", "删除分身…"])
        XCTAssertEqual(titles(menu(f, .system(.claude))), ["打开", "登录…", "在终端打开 Claude Code", "-", "设置…", "复制为分身…"])
        let codex = try f.store.importProfile(client: .codex, name: "导入", data: f.files.directory("external/data"), home: f.files.directory("external/home"))
        let bare = try f.store.importProfile(client: .claude, name: "只有数据", data: f.files.directory("external/claude"))
        f.model.refresh()
        XCTAssertEqual(titles(menu(f, codex)), ["打开", "登录…", "在终端打开 Codex", "-", "分身设置…", "复制分身…", "-", "从列表移除"])
        XCTAssertEqual(titles(menu(f, bare)), ["打开", "登录…", "-", "分身设置…", "复制分身…", "-", "从列表移除"])
        XCTAssertTrue(menu(f, p).items.allSatisfy { $0.submenu == nil })

        _ = f.running(p); f.model.refresh()
        XCTAssertEqual(Array(titles(menu(f, p)).prefix(2)), ["切换到窗口", "退出"])
        XCTAssertTrue(try item(menu(f, p), "退出").isEnabled)
        f.controller.states[p.id] = .stopping
        XCTAssertFalse(try item(menu(f, p), "退出").isEnabled)
    }

    func testSettingsItemOpensTheSheetAndImportedRemovalAsksNothing() async throws {
        let f = try AppModelFixture()
        let imported = try f.store.importProfile(client: .codex, name: "导入", data: f.files.directory("external/data"), home: f.files.directory("external/home"))
        f.model.refresh()
        let dialogs = try XCTUnwrap(f.model.dialogs as? RecordingDialogs)
        var asked = 0
        dialogs.inspect = { _ in asked += 1 }
        try item(menu(f, imported), "分身设置…").fire()
        XCTAssertEqual(f.model.page, .accounts(.codex))
        XCTAssertEqual(f.model.sheet, .profileSettings(imported.id))
        f.model.sheet = nil
        try item(menu(f, imported), "从列表移除").fire()
        for _ in 0..<2000 {
            if !(try f.store.load().contains { $0.id == imported.id }) { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertFalse(try f.store.load().contains { $0.id == imported.id })
        XCTAssertEqual(asked, 0)
        XCTAssertTrue(f.files.fm.fileExists(atPath: imported.importedData!))
    }

    func testMenusAreBuiltWhenOpenedNotWhenTheListRefreshes() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture(), _ = try f.profile(.claude, "甲"), second = try f.profile(.claude, "乙")

        let list = NSHostingView(rootView: AccountPage(model: f.model, client: .claude))
        let panel = NSHostingView(rootView: PanelView(model: f.model, close: {}))
        var windows: [NSWindow] = []
        for (view, size) in [(list as NSView, NSSize(width: 580, height: 540)), (panel, NSSize(width: 300, height: 700))] {
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = view
            windows.append(window)
        }
        func render() {
            f.model.refresh(); f.model.objectWillChange.send()
            for window in windows { window.contentView!.layoutSubtreeIfNeeded() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        func areas(_ view: NSView) -> [MenuAreaView] { (view as? MenuAreaView).map { [$0] } ?? view.subviews.flatMap(areas) }
        render(); render()
        // 每一行都画出来了，菜单却还没有建。
        XCTAssertEqual(areas(list).count, 3)
        XCTAssertGreaterThanOrEqual(areas(panel).count, 3)
        let rows = areas(list).sorted { $0.convert(NSPoint.zero, to: list).y < $1.convert(NSPoint.zero, to: list).y }
        // 画完之后才改状态，不再重画：打开时建的菜单能看到新状态。
        _ = f.running(second); try f.controller.refresh()
        XCTAssertTrue(rows.contains { titles($0.makeMenu()).first == "切换到窗口" })
        let row = rows[1]

        // 右键落到盖在行上的视图，普通点击照常交给下面的控件。
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: list.superview)
        func hit(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> NSView? {
            let event = NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            for area in areas(list) { area.currentEvent = { event } }
            return list.hitTest(point)
        }
        XCTAssertTrue(hit(.rightMouseDown) is MenuAreaView)
        XCTAssertTrue(hit(.leftMouseDown, .control) is MenuAreaView)
        XCTAssertFalse(hit(.leftMouseDown) is MenuAreaView)
        XCTAssertNil(windows.first { $0.isVisible })
    }
}
