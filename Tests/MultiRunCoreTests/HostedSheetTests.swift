import AppKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

// 把界面放进从不显示的窗口，按旁白读到的内容核对，按键直接发给窗口。
@MainActor
private final class Hosted {
    struct Element { let role: String, label: String, value: String, enabled: Bool }
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 580, height: 700), styleMask: .titled, backing: .buffered, defer: false)
    private let host: NSView

    init(_ view: some View) {
        host = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.contentView = host
        pump()
    }
    func pump() {
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded()
    }
    // 旁白的节点是 SwiftUI 内部类型，只能按选择器问。
    var elements: [Element] {
        var result: [Element] = []
        func walk(_ object: Any, depth: Int) {
            guard depth < 14, let node = object as? NSObject else { return }
            func get(_ name: String, _ argument: String? = nil) -> Any? {
                let selector = NSSelectorFromString(name)
                guard node.responds(to: selector) else { return nil }
                return (argument.map { node.perform(selector, with: $0) } ?? node.perform(selector))?.takeUnretainedValue()
            }
            let enabled = node.responds(to: NSSelectorFromString("isAccessibilityEnabled")) && node.value(forKey: "accessibilityEnabled") as? Bool == true
            result.append(Element(role: get("accessibilityRole") as? String ?? "", label: get("accessibilityLabel") as? String ?? "",
                                  value: get("accessibilityValue").map { "\($0)" } ?? "", enabled: enabled))
            var children = get("accessibilityChildren") as? [Any] ?? []
            // 列表的段标题只在旧接口里给出子节点。
            if children.isEmpty { children = get("accessibilityAttributeValue:", "AXChildren") as? [Any] ?? [] }
            if children.isEmpty { children = get("accessibilityAttributeValue:", "AXChildrenInNavigationOrder") as? [Any] ?? [] }
            for child in children { walk(child, depth: depth + 1) }
        }
        walk(host, depth: 0)
        return result
    }
    var texts: [String] { elements.filter { $0.role == "AXStaticText" }.map(\.value) }
    func button(_ label: String) -> Element? { elements.first { $0.role == "AXButton" && $0.label == label } }

    func nameField() throws -> NSTextField {
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        return try XCTUnwrap(fields(host).first { $0.isEditable })
    }
    func editor(typing text: String?) throws -> NSTextView {
        let field = try nameField()
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        if let text { editor.selectAll(nil); editor.insertText(text, replacementRange: editor.selectedRange()); pump() }
        return editor
    }
    // 回车走到默认按钮。
    func pressDefaultButton() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
    }
}

// 和窗口的 .sheet 一样：弹窗开着时换内容，视图的位置不变。
private struct SheetHost: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let sheet = model.sheet { WindowSheetContent(model: model, sheet: sheet) }
    }
}

@MainActor
final class HostedSheetTests: XCTestCase {
    private func accessibility(_ on: Bool) {
        for name in ["AXEnhancedUserInterface", "AXManualAccessibility"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: name as NSString)
        }
    }
    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        accessibility(true)
    }
    override func tearDown() async throws { accessibility(false) }

    func testSwitchingProfilesWhileTheSheetIsOpenShowsTheNewOne() throws {
        let f = try AppModelFixture(), first = try f.profile(.claude, "甲"), second = try f.profile(.claude, "乙")
        f.model.sheet = .profileSettings(first.id)
        let hosted = Hosted(SheetHost(model: f.model))
        XCTAssertTrue(hosted.texts.contains("“甲”的设置"), "\(hosted.texts)")
        XCTAssertEqual(try hosted.nameField().stringValue, "甲")
        f.model.sheet = .profileSettings(second.id)
        hosted.pump()
        XCTAssertTrue(hosted.texts.contains("“乙”的设置"), "\(hosted.texts)")
        XCTAssertEqual(try hosted.nameField().stringValue, "乙")
        XCTAssertFalse(hosted.window.isVisible)
    }

    // 回车可能同时走到提交和默认按钮。窗口不显示时一个事件只走一条路，这里在同一轮里把两条都走一遍。
    func testOneReturnSavesOnlyOnce() throws {
        let f = try AppModelFixture(), p = try f.profile()
        _ = f.running(p); f.model.refresh()
        var form = f.model.settingsForm(for: p)
        form.values.group = .defaultAccount
        var asked = 0
        // 每保存一次，正在运行的分身换分组都要问一次；取消后弹窗还开着。
        try XCTUnwrap(f.model.dialogs as? RecordingDialogs).inspect = { _ in asked += 1 }
        let hosted = Hosted(ProfileSettingsSheet(model: f.model, form: form))
        let editor = try hosted.editor(typing: nil)
        try hosted.pressDefaultButton()
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        hosted.pump()
        XCTAssertEqual(asked, 1)
        // 处理完以后还能再保存。
        try hosted.pressDefaultButton()
        hosted.pump()
        XCTAssertEqual(asked, 2)
    }

    func testReturnWithATakenNameShowsTheReasonAndKeepsTheSheet() throws {
        let f = try AppModelFixture(), p = try f.profile(.claude, "工作"), _ = try f.profile(.claude, "个人")
        let before = try Data(contentsOf: f.store.paths.catalog)
        for submit in [true, false] {
            f.model.sheet = .profileSettings(p.id)
            let hosted = Hosted(SheetHost(model: f.model))
            XCTAssertFalse(hosted.texts.contains { $0.contains("同名分身") })
            let editor = try hosted.editor(typing: "个人")
            if submit { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) } else { try hosted.pressDefaultButton() }
            hosted.pump(); hosted.pump()
            XCTAssertTrue(hosted.texts.contains("Claude 已经有同名分身，请换一个名称。"), "\(submit) \(hosted.texts)")
            XCTAssertEqual(f.model.sheet, .profileSettings(p.id))
            XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
            f.model.sheet = nil
        }
    }

    func testFolderButtonsSayWhichFolderTheyShow() throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.sheet = .profileSettings(p.id)
        let hosted = Hosted(SheetHost(model: f.model))
        XCTAssertEqual(try XCTUnwrap(hosted.button("在访达中显示启动器")).enabled, false)
        XCTAssertEqual(try XCTUnwrap(hosted.button("在访达中显示数据目录")).enabled, true)
        XCTAssertEqual(try XCTUnwrap(hosted.button("在访达中显示家目录")).enabled, true)
        XCTAssertNil(hosted.button("在访达中显示"))

        // 默认的那一项在这个临时主目录里还没有任何目录。
        f.model.sheet = .profileSettings(Profile.system(.claude).id)
        let system = Hosted(SheetHost(model: f.model))
        XCTAssertEqual(try XCTUnwrap(system.button("在访达中显示数据目录")).enabled, false)
        XCTAssertEqual(try XCTUnwrap(system.button("在访达中显示家目录")).enabled, false)
    }

    func testDetailRowsAreInOrderAndFollowTheModel() throws {
        let f = try AppModelFixture(), p = try f.profile(), codex = try f.profile(.codex)
        try Data("model_provider = \"x\"\n[model_providers.x]\nname = \"中转\"\nenv_key = \"X_KEY\"\nwire_api = \"responses\"\n".utf8)
            .write(to: f.model.clientDirectories(codex).home.appendingPathComponent("config.toml"))
        f.model.sheet = .profileSettings(p.id)
        let hosted = Hosted(SheetHost(model: f.model))
        let titles = ["家目录", "数据目录", "服务商", "Base URL", "密钥变量", "状态"]
        // 官方服务不显示地址和密钥变量。
        XCTAssertEqual(hosted.texts.filter(titles.contains), ["家目录", "数据目录", "服务商", "状态"])
        for value in ["Anthropic 官方", "未运行"] {
            XCTAssertTrue(hosted.texts.contains(value), "\(value) \(hosted.texts)")
        }
        XCTAssertNotNil(hosted.button("服务商说明"))

        _ = f.running(p, pid: 4321)
        try f.controller.refresh()
        hosted.pump()
        XCTAssertTrue(hosted.texts.contains("运行中 · pid 4321"), "\(hosted.texts)")
        XCTAssertFalse(hosted.texts.contains("未运行"), "\(hosted.texts)")

        f.model.sheet = .profileSettings(codex.id)
        hosted.pump()
        XCTAssertEqual(hosted.texts.filter(titles.contains), titles)
        for value in ["中转", "X_KEY", "未设置", "未运行"] {
            XCTAssertTrue(hosted.texts.contains(value), "\(value) \(hosted.texts)")
        }
        XCTAssertNil(hosted.button("服务商说明"))
    }

    func testAShortScreenScrollsTheFormAndKeepsTheButtons() throws {
        let f = try AppModelFixture(), p = try f.profile()
        var form = f.model.settingsForm(for: p)
        form.values.group = .new
        func height(_ available: CGFloat) -> CGFloat {
            let host = NSHostingView(rootView: ProfileSettingsSheet(model: f.model, form: form, availableHeight: available))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 560, height: 1400), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSView(frame: window.contentLayoutRect)
            window.contentView!.addSubview(host)
            for _ in 0..<3 {
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return host.fittingSize.height
        }
        // 13 寸屏幕可用高度约 800，弹窗上面还有窗口工具栏。
        XCTAssertLessThanOrEqual(height(800), 800 - 52)
        XCTAssertLessThanOrEqual(height(600), 600 - 52)
        // 平时 13 寸屏幕放得下，不用滚动；更矮的才滚。
        XCTAssertEqual(height(800), height(2000), accuracy: 1)
        XCTAssertLessThan(height(600), height(2000))
    }

    func testSectionTitlesAreHeadingsForVoiceOver() async throws {
        let f = try AppModelFixture()
        let group = try await f.controller.createGroup(client: .claude, name: "团队名", seed: .empty)
        try f.store.setGroup(try f.profile(), to: .group(group.id)); f.model.refresh()
        let hosted = Hosted(AccountPage(model: f.model, client: .claude))
        XCTAssertTrue(hosted.elements.contains { $0.role == "AXHeading" && $0.label == "团队名" },
                      "\(hosted.elements.filter { !$0.label.isEmpty }.map { "\($0.role) \($0.label)" })")
    }
}
