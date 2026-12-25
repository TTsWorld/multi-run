// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit
import MultiRunCore

@MainActor final class UpdatePrompt: NSObject {
    private var alert: NSAlert?
    private var release: UpdateRelease?
    var isPresented: Bool { alert != nil }
    private let showWindow: (NSAlert) -> Void
    private let closeWindow: (NSWindow) -> Void
    private let updater: Updater
    private let openDownloadPage: () -> Void
    init(updater: Updater, openDownloadPage: @escaping () -> Void,
         showWindow: ((NSAlert) -> Void)? = nil,
         closeWindow: ((NSWindow) -> Void)? = nil) {
        self.updater = updater; self.openDownloadPage = openDownloadPage; self.showWindow = showWindow ?? { NSApp.activate(); $0.window.center(); $0.window.makeKeyAndOrderFront(nil) }; self.closeWindow = closeWindow ?? { $0.close() }
    }
    func show(_ outcome: UpdateOutcome) {
        if let old = self.alert { closeWindow(old.window) }
        let alert = NSAlert(); self.alert = alert
        alert.messageText = outcome.message
        if case .available(let release) = outcome {
            self.release = release
            alert.informativeText = L("当前版本是 \(updater.version)。关掉 Multi-run 窗口或切到其他应用、且登录结束后，会安装并重启，客户端窗口会保留。", "You have \(updater.version). After you close the Multi-run window or switch to another app, and any sign-in is done, the update is installed and Multi-run reopens. Client windows stay open.")
            for (index, title) in [updater.canInstall ? L("安装", "Install") : L("打开下载页", "Open Download Page"), L("以后再说", "Later"), L("跳过这个版本", "Skip This Version")].enumerated() { button(title, tag: index, alert: alert) }
            if !release.notes.isEmpty {
                let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
                text.string = release.notes; text.isEditable = false; text.font = .systemFont(ofSize: 12)
                let scroll = NSScrollView(frame: text.frame); scroll.documentView = text; scroll.hasVerticalScroller = true
                alert.accessoryView = scroll
            }
        } else {
            release = nil
            switch outcome {
            case .downloadPage, .failed: button(L("打开下载页", "Open Download Page"), tag: 3, alert: alert)
            default: break
            }
            button(L("好", "OK"), tag: 1, alert: alert)
        }
        alert.layout(); showWindow(alert)
    }
    private func button(_ title: String, tag: Int, alert: NSAlert) {
        let button = alert.addButton(withTitle: title); button.tag = tag; button.target = self; button.action = #selector(clicked(_:))
    }
    @objc func clicked(_ button: NSButton) {
        guard let window = button.window else { return }
        closeWindow(window)
        guard let current = alert, current.window === window else { return }
        alert = nil
        switch button.tag {
        case 0:
            guard let release else { return }
            if updater.canInstall { Task { let result = await updater.install(release); if case .failed = result { show(result) } } }
            else { openDownloadPage() }
        case 2: if let release { updater.skip(release) }
        case 3: openDownloadPage()
        default: updater.later()
        }
        updater.relaunchConditionsChanged()
    }
}
