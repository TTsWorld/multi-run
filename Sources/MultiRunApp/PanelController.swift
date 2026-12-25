// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit
import SwiftUI

final class KeyPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) }
        else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class PanelController {
    private let model: AppModel
    private(set) var panel: KeyPanel?
    private let keyWindow: () -> NSWindow?
    private var host: NSHostingView<AnyView>?
    private var globalMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var anchor = NSPoint.zero
    private var maximumHeight: CGFloat = 700
    private var contentHeight: CGFloat = 440
    private var showTask: Task<Void, Never>?

    struct Placement: Equatable {
        let anchor: NSPoint
        let maximumHeight: CGFloat
    }

    static func placement(buttonRect: NSRect?, visibleFrame: NSRect) -> Placement {
        let x = min(max((buttonRect?.minX ?? visibleFrame.maxX) - 12, visibleFrame.minX + 6), visibleFrame.maxX - 306)
        let y = buttonRect.map { $0.minY - 6 } ?? (visibleFrame.maxY - 6)
        return Placement(anchor: NSPoint(x: x, y: y), maximumHeight: y - visibleFrame.minY - 6)
    }

    static func statusPlacement(buttonRect: NSRect, windowFrame: NSRect, screenFrame: NSRect, visibleFrame: NSRect) -> Placement? {
        guard windowFrame.height > 0, buttonRect.width > 0, buttonRect.height > 0,
              screenFrame.intersects(buttonRect), screenFrame.intersects(windowFrame) else { return nil }
        let placement = placement(buttonRect: buttonRect, visibleFrame: visibleFrame)
        return placement.maximumHeight > 0 ? placement : nil
    }

    init(model: AppModel, keyWindow: (() -> NSWindow?)? = nil) {
        self.model = model; self.keyWindow = keyWindow ?? { NSApp.keyWindow }
    }
    deinit {
        showTask?.cancel()
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }
    func toggle(below button: NSStatusBarButton) {
        if panel?.isVisible == true || showTask != nil { close(); return }
        show(below: button)
    }
    func show(below button: NSStatusBarButton) {
        guard panel?.isVisible != true, showTask == nil else { return }
        showTask = Task { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(2)
            var placement = self.statusPlacement(below: button)
            while placement == nil && Date() < deadline {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                placement = self.statusPlacement(below: button)
            }
            guard !Task.isCancelled else { return }
            self.showTask = nil
            if let placement { self.present(at: placement) }
            else if let screen = NSScreen.screens.first { self.present(at: Self.placement(buttonRect: nil, visibleFrame: screen.visibleFrame)) }
        }
    }
    private func statusPlacement(below button: NSStatusBarButton) -> Placement? {
        guard let window = button.window, let screen = window.screen else { return nil }
        return Self.statusPlacement(buttonRect: window.convertToScreen(button.convert(button.bounds, to: nil)),
                                    windowFrame: window.frame, screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
    }
    private func present(at placement: Placement) {
        anchor = placement.anchor
        maximumHeight = placement.maximumHeight
        model.refresh()
        let panel = makePanelIfNeeded()
        host?.rootView = content()
        resize(contentHeight)
        panel.makeKeyAndOrderFront(nil)
        model.setPanelOpen(true)
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }
    func close() {
        showTask?.cancel()
        showTask = nil
        panel?.orderOut(nil)
        model.setPanelOpen(false)
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
    }
    private func resize(_ height: CGFloat) {
        guard let panel, height.isFinite, height > 0 else { return }
        contentHeight = height
        let height = min(height, maximumHeight)
        let rect = NSRect(x: anchor.x, y: anchor.y - height, width: 300, height: height)
        if panel.frame != rect { panel.setFrame(rect, display: true) }
    }
    private func content() -> AnyView {
        AnyView(PanelView(model: model, close: { [weak self] in self?.close() }, maximumHeight: maximumHeight,
                          onHeightChange: { [weak self] height in self?.resize(height) }))
    }
    @discardableResult
    func makePanelIfNeeded() -> KeyPanel {
        if let panel { return panel }
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 440), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.onCancel = { [weak self] in self?.close() }
        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 300, height: 440))
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        let host = NSHostingView(rootView: content())
        host.frame = effect.bounds
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect
        self.panel = panel; self.host = host
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self, weak panel] _ in
            // 稍等一下，让新的键盘焦点窗口定下来。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                MainActor.assumeIsolated {
                    // 点到别的应用时没有焦点窗口，点到桌面窗口时焦点是它。
                    guard let self, self.keyWindow() !== panel else { return }
                    self.close()
                }
            }
        }
        return panel
    }
}
