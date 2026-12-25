import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class MainMenuTests: XCTestCase {
    private func describe(_ item: NSMenuItem) -> String {
        if item.isSeparatorItem { return "-" }
        guard !item.keyEquivalent.isEmpty else { return item.title }
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let modifiers = symbols.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1).joined()
        return "\(item.title) \(modifiers)\(item.keyEquivalent.uppercased())"
    }

    func testMenuTitlesAndShortcuts() throws {
        let menu = MainMenu(model: try AppModelFixture().model).menu
        XCTAssertEqual(menu.items.map { $0.submenu!.title }, ["Multi-run", "文件", "编辑", "显示", "窗口", "帮助"])
        XCTAssertEqual(menu.items.map { $0.submenu!.items.map(describe) }, [
            ["关于 Multi-run", "检查更新…", "-", "设置… ⌘,", "-", "服务", "-", "隐藏 Multi-run ⌘H", "隐藏其他 ⌥⌘H", "全部显示", "-", "退出 Multi-run ⌘Q"],
            ["新建分身… ⌘N", "从其他工具导入…", "-", "关闭 ⌘W"],
            ["撤销 ⌘Z", "重做 ⇧⌘Z", "-", "剪切 ⌘X", "拷贝 ⌘C", "粘贴 ⌘V", "删除", "全选 ⌘A"],
            ["隐藏边栏 ⌃⌘S", "进入全屏幕 ⌃⌘F"],
            ["最小化 ⌘M", "缩放", "-", "Multi-run", "-", "前置全部窗口"],
            ["Multi-run 帮助"]
        ])
        // 编辑菜单走响应链，输入框才能收到。
        XCTAssertTrue(menu.items[2].submenu!.items.allSatisfy { $0.target == nil })
    }

    func testMenuItemsSelectPagesAndSheets() throws {
        let f = try AppModelFixture(), main = MainMenu(model: f.model)
        var shown = 0
        f.model.onShowWindow = { shown += 1 }
        func choose(_ title: String) throws {
            let item = try XCTUnwrap(main.menu.items.flatMap { $0.submenu!.items }.first { $0.title == title })
            XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        }
        try choose("设置…")
        XCTAssertEqual(f.model.page, .settings)
        try choose("关于 Multi-run")
        XCTAssertEqual(f.model.page, .about)
        try choose("新建分身…")
        XCTAssertEqual(f.model.sheet, .newProfile(.claude))
        f.model.sheet = nil; f.model.page = .accounts(.codex); f.model.page = .settings
        try choose("新建分身…")
        XCTAssertEqual(f.model.sheet, .newProfile(.codex))
        XCTAssertEqual(f.model.page, .settings)
        try choose("从其他工具导入…")
        XCTAssertEqual(f.model.sheet, .imports)
        XCTAssertEqual(shown, 5)

        let view = main.menu.items[3].submenu!.items[0]
        XCTAssertTrue(main.validateMenuItem(view)); XCTAssertEqual(view.title, "隐藏边栏")
        try choose("隐藏边栏")
        XCTAssertFalse(f.model.sidebarVisible)
        XCTAssertTrue(main.validateMenuItem(view)); XCTAssertEqual(view.title, "显示边栏")
        try choose("显示边栏")
        XCTAssertTrue(f.model.sidebarVisible)
    }

    func testNewProfileIsDisabledWithoutTheClient() throws {
        let f = try ControllerFixture()
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }))
        let main = MainMenu(model: model)
        XCTAssertFalse(main.validateMenuItem(main.menu.items[1].submenu!.items[0]))
        main.newProfile()
        XCTAssertNil(model.sheet)
    }
}
