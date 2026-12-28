import AppKit
import MultiRunCore

@MainActor
protocol DialogSystem {
    func activate()
    func runModal(_ alert: NSAlert, on window: NSWindow?) -> NSApplication.ModalResponse
}

@MainActor
struct SystemDialogs: DialogSystem {
    func activate() { NSApp.activate() }
    var sheet: (NSAlert, NSWindow) -> NSApplication.ModalResponse = SystemDialogs.runSheet
    var standalone: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    func runModal(_ alert: NSAlert, on window: NSWindow?) -> NSApplication.ModalResponse {
        window.map { sheet(alert, $0) } ?? standalone(alert)
    }
    // 附在窗口上的同时保持同步返回，调用处不用改成回调。
    static func runSheet(_ alert: NSAlert, on window: NSWindow) -> NSApplication.ModalResponse {
        alert.beginSheetModal(for: window) { NSApp.stopModal(withCode: $0) }
        return NSApp.runModal(for: alert.window)
    }
}

@MainActor
enum DialogAttachments {
    static func vertical(_ controls: [NSView], width: CGFloat) -> NSView {
        let height = controls.reduce(CGFloat(0)) { $0 + $1.frame.height } + CGFloat(max(0, controls.count - 1)) * 10
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        var top = height
        for control in controls {
            top -= control.frame.height
            control.frame = NSRect(x: 0, y: top, width: width, height: control.frame.height)
            view.addSubview(control)
            top -= 10
        }
        return view
    }
}

@MainActor
final class CopyDialogOptions: NSObject {
    let alert: NSAlert
    let isRunning: Bool
    init(alert: NSAlert, isRunning: Bool) { self.alert = alert; self.isRunning = isRunning }
    @objc func changed(_ checkbox: NSButton) { alert.buttons[0].title = isRunning && checkbox.state == .on ? L("退出并复制", "Quit and Duplicate") : L("复制", "Duplicate") }
}

extension AppModel {
    func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        presentingDialogs += 1
        defer {
            presentingDialogs -= 1
            recheckRelaunch()
        }
        // 从面板发起的单独居中，要在关掉面板之前判断。
        var window = panelOpen ? nil : visibleWindow()
        // 窗口上已经有弹窗时附在最上面的弹窗上，附在窗口上会一直排队、看不见。
        while let sheet = window?.attachedSheet { window = sheet }
        onClosePanel?()
        dialogs.activate()
        return dialogs.runModal(alert, on: window)
    }
}
