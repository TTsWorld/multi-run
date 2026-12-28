import AppKit
import SwiftUI

final class KeyPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() }
        else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class PanelController {
    private(set) var panel: KeyPanel?
    private let model: AppModel
    private let keyWindow: () -> NSWindow?
    private var host: NSHostingView<PanelView>?
    private enum Visibility {
        case closed
        case locating(Task<Void, Never>)
        case visible(Placement)
    }

    private var visibility = Visibility.closed
    private var focusCheck: Task<Void, Never>?
    private var clickMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?

    struct Placement: Equatable {
        let anchor: NSPoint
        let maximumHeight: CGFloat
    }

    static func placement(buttonRect: NSRect?, visibleFrame: NSRect) -> Placement {
        let left = visibleFrame.minX + 6
        let right = max(left, visibleFrame.maxX - 300 - 6)
        let x = min(right, max(left, buttonRect.map { $0.minX - 12 } ?? right))
        let y = (buttonRect?.minY ?? visibleFrame.maxY) - 6
        return Placement(anchor: NSPoint(x: x, y: y), maximumHeight: y - visibleFrame.minY - 6)
    }

    static func statusPlacement(buttonRect: NSRect, windowFrame: NSRect, screenFrame: NSRect, visibleFrame: NSRect) -> Placement? {
        guard [buttonRect, windowFrame, screenFrame, visibleFrame].allSatisfy({
            $0.origin.x.isFinite && $0.origin.y.isFinite && $0.size.width.isFinite && $0.size.height.isFinite
                && $0.size.width > 0 && $0.size.height > 0
        }), screenFrame.intersects(windowFrame), screenFrame.intersects(buttonRect) else { return nil }
        let value = placement(buttonRect: buttonRect, visibleFrame: visibleFrame)
        return value.maximumHeight.isFinite && value.maximumHeight > 0 ? value : nil
    }

    init(model: AppModel, keyWindow: (() -> NSWindow?)? = nil) {
        self.model = model
        self.keyWindow = keyWindow ?? { NSApp.keyWindow }
    }

    deinit {
        if case .locating(let task) = visibility { task.cancel() }
        focusCheck?.cancel()
        clickMonitors.forEach { NSEvent.removeMonitor($0) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    func toggle(below button: NSStatusBarButton) {
        if case .closed = visibility, !model.panelOpen { show(below: button) }
        else { close() }
    }

    func show(below button: NSStatusBarButton) {
        guard !model.terminating, !model.panelOpen, case .closed = visibility else { return }
        if let placement = locate(button) { open(at: placement); return }
        visibility = .locating(Task { [weak self, weak button] in
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                if self.model.terminating { self.close(); return }
                if let button, let placement = self.locate(button) {
                    self.visibility = .closed
                    self.open(at: placement)
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.visibility = .closed
            if let screen = NSScreen.main { self.open(at: Self.placement(buttonRect: nil, visibleFrame: screen.visibleFrame)) }
        })
    }

    private func locate(_ button: NSStatusBarButton) -> Placement? {
        guard let window = button.window, let screen = window.screen else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return Self.statusPlacement(buttonRect: rect, windowFrame: window.frame, screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
    }

    private func open(at placement: Placement) {
        guard placement.maximumHeight > 0, !model.terminating else { return }
        let panel = makePanelIfNeeded()
        visibility = .visible(placement)
        model.setPanelOpen(true)
        model.refresh()
        guard !model.terminating, model.panelOpen, case .visible = visibility else { close(); return }
        host?.rootView = content(maximumHeight: placement.maximumHeight)
        resize(min(panel.frame.height, placement.maximumHeight))
        panel.makeKeyAndOrderFront(nil)
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let outside = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        // 后台主窗口的右键不一定改变键盘焦点。
        let desktop = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, let window = event.window, let main = self.model.visibleWindow(),
                   window === main || window.sheetParent === main { self.close() }
            }
            return event
        }
        clickMonitors = [outside, desktop].compactMap { $0 }
    }

    func close() {
        if case .locating(let task) = visibility { task.cancel() }
        visibility = .closed
        clickMonitors.forEach { NSEvent.removeMonitor($0) }
        clickMonitors.removeAll()
        panel?.orderOut(nil)
        focusCheck?.cancel(); focusCheck = nil
        if model.panelOpen { model.setPanelOpen(false) }
    }

    private func content(maximumHeight: CGFloat) -> PanelView {
        PanelView(model: model, close: { [weak self] in self?.close() }, maximumHeight: maximumHeight,
                  onHeightChange: { [weak self] in self?.resize($0) })
    }

    private func resize(_ height: CGFloat) {
        guard height.isFinite, height > 0, case .visible(let position) = visibility, let panel else { return }
        let height = min(height, position.maximumHeight)
        let frame = NSRect(x: position.anchor.x, y: position.anchor.y - height, width: 300, height: height)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    private func checkFocus() {
        guard model.panelOpen else { return }
        focusCheck?.cancel()
        focusCheck = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, self.model.panelOpen, self.keyWindow() !== self.panel else { return }
            self.close()
        }
    }

    @discardableResult
    func makePanelIfNeeded() -> KeyPanel {
        if let panel { return panel }
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 440), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.onCancel = { [weak self] in self?.close() }

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: panel.frame.size))
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        let host = NSHostingView(rootView: content(maximumHeight: 700))
        host.sizingOptions = []
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect
        self.host = host
        self.panel = panel
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFocus() }
        }
        return panel
    }
}
