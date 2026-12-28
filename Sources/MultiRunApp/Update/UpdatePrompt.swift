import AppKit
import MultiRunCore

@MainActor final class UpdatePrompt: NSObject {
    private struct Presented {
        let alert: NSAlert
        let release: UpdateRelease?
        let canInstall: Bool
    }

    private let updater: Updater
    private let openDownloadPage: () -> Void
    private let showWindow: (NSAlert) -> Void
    private let closeWindow: (NSWindow) -> Void
    private var current: Presented?
    var isPresented: Bool { current != nil }

    init(updater: Updater, openDownloadPage: @escaping () -> Void,
         showWindow: ((NSAlert) -> Void)? = nil,
         closeWindow: ((NSWindow) -> Void)? = nil) {
        self.updater = updater
        self.openDownloadPage = openDownloadPage
        self.showWindow = showWindow ?? { alert in
            let window = alert.window
            window.preventsApplicationTerminationWhenModal = false
            window.center()
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
        self.closeWindow = closeWindow ?? { $0.orderOut(nil) }
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func windowClosed(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let presented = current,
              window === presented.alert.window else { return }
        current = nil
        updater.later()
        updater.relaunchConditionsChanged()
    }

    func show(_ outcome: UpdateOutcome) {
        if let previous = current {
            current = nil
            closeWindow(previous.alert.window)
        }
        let alert = NSAlert()
        alert.messageText = outcome.message
        let release: UpdateRelease?
        let canInstall: Bool
        if case .available(let available) = outcome {
            release = available
            canInstall = updater.canInstall
            let version = updater.version
            alert.informativeText = L("当前版本是 \(version)。关掉 Multi-run 窗口或切到其他应用后，会安装并重启，客户端窗口会保留。",
                                      "You have \(version). After you close the Multi-run window or switch to another app, the update is installed and Multi-run reopens. Client windows stay open.")
            addButton(canInstall ? L("安装", "Install") : L("打开下载页", "Open Download Page"), tag: 0, to: alert)
            addButton(L("以后再说", "Later"), tag: 1, to: alert)
            addButton(L("跳过这个版本", "Skip This Version"), tag: 2, to: alert)
            if !available.notes.isEmpty { alert.accessoryView = notesView(available.notes) }
        } else {
            release = nil
            canInstall = false
            if outcome.needsDownload { addButton(L("打开下载页", "Open Download Page"), tag: 3, to: alert) }
            addButton(L("好", "OK"), tag: 1, to: alert)
        }
        alert.layout()
        current = Presented(alert: alert, release: release, canInstall: canInstall)
        showWindow(alert)
    }

    private func addButton(_ title: String, tag: Int, to alert: NSAlert) {
        let button = alert.addButton(withTitle: title)
        button.tag = tag
        button.target = self
        button.action = #selector(clicked(_:))
    }

    private func notesView(_ notes: String) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isEditable = false
        view.isRichText = false
        view.font = .systemFont(ofSize: 12)
        view.string = notes
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return scroll
    }

    @objc func clicked(_ button: NSButton) {
        guard let window = button.window else { return }
        guard let presented = current, window === presented.alert.window else {
            closeWindow(window)
            return
        }
        current = nil
        closeWindow(window)
        switch button.tag {
        case 0:
            if let release = presented.release, presented.canInstall {
                Task { [weak self] in
                    guard let self else { return }
                    let result = await updater.install(release)
                    if result.needsDownload { show(result) }
                    updater.relaunchConditionsChanged()
                }
                return
            }
            openDownloadPage()
        case 2:
            if let release = presented.release { updater.skip(release) }
        case 3:
            openDownloadPage()
        default:
            updater.later()
        }
        updater.relaunchConditionsChanged()
    }
}
