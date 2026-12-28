import AppKit
import SwiftUI
import MultiRunCore

// SwiftUI 的 Menu 和 contextMenu 不能保证打开时才计算内容，这里交给 AppKit 按需建菜单。
struct MoreButton: NSViewRepresentable {
    let label: String
    let menu: () -> NSMenu

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSButton {
        let image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))!
        let button = NSButton(image: image, target: context.coordinator, action: #selector(Coordinator.show(_:)))
        button.isBordered = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.menu = menu
        button.toolTip = label
        // 旁白读的是按钮单元；只设在按钮上的标签会被图标自带的描述盖掉。
        button.cell?.setAccessibilityLabel(label)
    }
    final class Coordinator: NSObject {
        var menu: () -> NSMenu = { NSMenu() }
        @MainActor @objc func show(_ button: NSButton) {
            menu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }
    }
}

// 盖在一行上面，只截右键和按住 Control 的点击，其余事件照常落到下面的控件。
final class MenuAreaView: NSView {
    var makeMenu: () -> NSMenu = { NSMenu() }
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = currentEvent(),
              event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control) else { return nil }
        return super.hitTest(point)
    }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }
}

private struct MenuArea: NSViewRepresentable {
    let menu: () -> NSMenu
    func makeNSView(context: Context) -> MenuAreaView { MenuAreaView() }
    func updateNSView(_ view: MenuAreaView, context: Context) { view.makeMenu = menu }
}

extension View {
    // 旁白的"显示菜单"走这个操作。
    func rightClickMenu(_ menu: @escaping () -> NSMenu) -> some View {
        overlay(MenuArea(menu: menu).accessibilityHidden(true))
            .accessibilityAction(named: L("更多操作", "More actions")) {
                menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
    }
}
