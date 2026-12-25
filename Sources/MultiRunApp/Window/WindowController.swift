import AppKit
import Combine
import SwiftUI
import MultiRunCore

@MainActor
final class WindowController: NSObject, MainWindow, NSWindowDelegate {
    static let defaultSize = NSSize(width: 780, height: 540)
    static let minimumSize = NSSize(width: 680, height: 440)
    let window: NSWindow
    // 最小化或随应用隐藏时仍算开着，关掉才算没开。
    private(set) var isOpen = false
    private let model: AppModel
    private var observation: AnyCancellable?

    init(model: AppModel, remembersFrame: Bool) {
        self.model = model
        let host = NSHostingController(rootView: WindowRoot(model: model))
        host.sceneBridgingOptions = [.toolbars]
        host.sizingOptions = []
        // 侧栏列表的顶部留白按建立时的标题栏算，样式要在装内容之前设好，否则第一次弹窗时整列上移。
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.contentViewController = host
        super.init()
        window.isReleasedWhenClosed = false
        // 系统的状态恢复会在启动时再开一个窗口。
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.defaultSize)
        window.center()
        if remembersFrame { window.setFrameAutosaveName("MainWindow") }
        window.delegate = self
        updateTitle()
        observation = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateTitle() }
        }
    }

    static func titles(page: Page, running: Int) -> (title: String, subtitle: String) {
        switch page {
        case .accounts(let client): return (ClientSpec(client).title, running > 0 ? L("\(running) 个运行中", "\(running) running") : L("都没有运行", "None running"))
        case .settings: return (L("设置", "Settings"), "")
        case .about: return (L("关于", "About"), "")
        }
    }
    func updateTitle() {
        var running = 0
        if case .accounts(let client) = model.page { running = model.runningCount(client) }
        let titles = Self.titles(page: model.page, running: running)
        if window.title != titles.title { window.title = titles.title }
        if window.subtitle != titles.subtitle { window.subtitle = titles.subtitle }
    }

    var isOnScreen: Bool { window.isVisible && !window.isMiniaturized }

    private func prepare() {
        isOpen = true
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        // 启动步骤还没做完时不刷新，免得提前接手登录链接。
        if model.ready { model.refresh() }
        // 登录时启动等状态以系统为准，每次打开窗口都重新读。
        model.objectWillChange.send()
    }
    func show() {
        prepare()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // 第二个实例叫出窗口时系统可能拒绝激活，窗口会排在别的应用后面，至少要让它看得见。
        window.orderFrontRegardless()
    }
    func showBehind() {
        prepare()
        window.orderBack(nil)
    }
    func present(_ presentation: NoticePresentation) {
        switch presentation {
        case .none: break
        case .activate: show()
        case .orderFront: prepare(); window.orderFrontRegardless()
        }
    }
    // 退出时立即收起，不等清理完成。
    func hide() {
        window.sheets.forEach { window.endSheet($0) }
        window.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        model.sheet = nil
        model.recheckRelaunch()
    }
}
