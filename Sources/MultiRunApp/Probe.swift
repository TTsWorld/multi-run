#if MULTIRUN_PROBE
@preconcurrency import AppKit
import ApplicationServices
import MultiRunCore

// 只在隔离的验收进程中读写指令文件。
@MainActor
final class Probe {
    private let folder: URL
    private let model: AppModel
    private let window: WindowController
    private let panel: PanelController
    private let item: NSStatusItem
    private var consumed = 0

    init(folder: URL, model: AppModel, window: WindowController, panel: PanelController, item: NSStatusItem) {
        self.folder = folder
        self.model = model
        self.window = window
        self.panel = panel
        self.item = item
    }

    func start() {
        let output = folder.appendingPathComponent("probe.out")
        // 重启时丢弃旧进程已处理的指令，回复首行标识本次进程。
        do {
            try Data().write(to: folder.appendingPathComponent("probe.in"))
            try Data("MULTIRUN-PROBE-ENABLED\t\(getpid())\n".utf8).write(to: output)
        } catch {
            NSLog("Probe startup error: %@", String(describing: error))
            return
        }
        Task {
            while !Task.isCancelled {
                await poll()
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }

    private func poll() async {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("probe.in"), encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        while consumed < lines.count {
            let parts = lines[consumed].components(separatedBy: "\t")
            consumed += 1
            guard let id = parts.first else { continue }
            var reply: [String: Any] = ["id": id]
            do {
                guard parts.count >= 2 else { throw Failure("Missing command") }
                reply["value"] = try await execute(parts[1], Array(parts.dropFirst(2)))
            } catch {
                reply["error"] = (error as? Failure)?.message ?? String(describing: error)
            }
            do {
                let data = try JSONSerialization.data(withJSONObject: reply) + Data([10])
                let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("probe.out"))
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                NSLog("Probe output error: %@", String(describing: error))
            }
        }
    }

    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private func execute(_ command: String, _ args: [String]) async throws -> Any {
        switch command {
        case "state": return state()
        case "ax": return await Self.off { Self.dump() }
        case "mainmenu":
            return (NSApp.mainMenu?.items ?? []).map { [$0.title, $0.submenu?.items.map(\.title) ?? []] as [Any] }
        case "field": return (target?.firstResponder as? NSTextView)?.string as Any? ?? NSNull()
        case "selection":
            guard let field = target?.firstResponder as? NSTextView else { return NSNull() }
            let text = field.string as NSString
            let range = field.selectedRange()
            guard range.location <= text.length, range.length <= text.length - range.location else { return NSNull() }
            return text.substring(with: range)
        case "activate":
            NSApp.activate()
            return true
        case "tall-window":
            let height = min(900, window.window.screen?.visibleFrame.height ?? 900)
            window.window.setContentSize(NSSize(width: 780, height: height))
            window.window.center()
            return true
        case "status":
            guard let button = item.button else { throw Failure("Missing status button") }
            button.performClick(nil)
            return true
        case "alert":
            return try alert(args)
        default: break
        }
        guard let text = args.first else { throw Failure("Missing argument for " + command) }
        switch command {
        case "key":
            try key(text, command: args.dropFirst().first == "cmd")
        case "type":
            guard let field = target?.firstResponder as? NSTextView else {
                throw Failure("No text responder")
            }
            field.insertText(text, replacementRange: field.selectedRange())
        case "press":
            guard let element = await Self.off({ Self.find(text) }) else { throw Failure("Element not found: " + text) }
            // 对本进程执行动作会直接在当前线程调用按钮，必须留在主线程。
            let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
            guard result == .success else { throw Failure("AX press failed: " + String(result.rawValue)) }
        case "click", "menu":
            let kind = args.dropFirst().first ?? "left"
            guard let point = await Self.off({ Self.find(text).flatMap(Self.center) }) else {
                throw Failure("Element not found: " + text)
            }
            if command == "menu" {
                return try await track(pick: args.count > 2 ? args[2] : nil) {
                    try self.mouse(point, kind: kind)
                }
            }
            try mouse(point, kind: kind)
        case "picker":
            guard let point = await Self.off({ Self.near(text, roles: ["AXPopUpButton", "AXMenuButton"]).flatMap(Self.center) }) else {
                throw Failure("Picker not found: " + text)
            }
            return try await track(pick: args.dropFirst().first) { try self.mouse(point, kind: "left") }
        case "switch":
            guard let point = await Self.off({ Self.near(text, roles: ["AXCheckBox", "AXSwitch"]).flatMap(Self.center) }) else {
                throw Failure("Switch not found: " + text)
            }
            try mouse(point, kind: "left")
        case "mainitem":
            guard args.count == 2,
                  let menu = NSApp.mainMenu?.items.first(where: { $0.title == text })?.submenu,
                  let index = menu.items.firstIndex(where: { $0.title == args[1] }) else {
                throw Failure("Menu item not found")
            }
            let selection = MenuCapture()
            selection.menu = menu
            RunLoop.main.perform {
                MainActor.assumeIsolated { selection.menu?.performActionForItem(at: index) }
            }
        case "report":
            model.report(text)
        default: throw Failure("Unknown command: " + command)
        }
        return true
    }

    private var target: NSWindow? { NSApp.modalWindow ?? NSApp.keyWindow ?? window.window.attachedSheet ?? window.window }

    private func state() -> [String: Any] {
        let main = window.window
        let key = NSApp.keyWindow
        let keyName = key == nil ? "none" : key === main ? "main" : key === panel.panel ? "panel" : "sheet"
        return ["active": NSApp.isActive, "policy": NSApp.activationPolicy().rawValue, "hidden": NSApp.isHidden,
                "visible": main.isVisible, "mini": main.isMiniaturized, "key": keyName,
                "panel": panel.panel?.isVisible ?? false, "title": main.title, "subtitle": main.subtitle,
                "sheet": model.sheet.map { String(describing: $0) } ?? "", "sheetAttached": main.attachedSheet != nil,
                "modal": NSApp.modalWindow != nil,
                "notices": model.notices, "result": model.updateResult?.message ?? "",
                "profiles": model.profiles.map { ["name": $0.qualifiedName, "color": $0.color, "state": String(describing: model.state($0))] }]
    }

    private func key(_ text: String, command: Bool) throws {
        let keys: [String: (String, UInt16)] = [
            "a": ("a", 0), "x": ("x", 7), "v": ("v", 9), "q": ("q", 12), "w": ("w", 13),
            "n": ("n", 45), "m": ("m", 46), "h": ("h", 4), ",": (",", 43),
            "return": ("\r", 36), "esc": ("\u{1b}", 53)
        ]
        guard let (characters, code) = keys[text], let target else { throw Failure("Invalid key or target") }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: command ? .command : [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code) else { throw Failure("Cannot create key event") }
            NSApp.postEvent(event, atStart: false)
        }
    }

    // 辅助功能查询在后台线程执行，主线程仍能应答。
    nonisolated private static func off<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: body()) }
        }
    }

    nonisolated private static func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    nonisolated private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    nonisolated private static func role(_ element: AXUIElement) -> String {
        attr(element, kAXRoleAttribute) as? String ?? ""
    }

    nonisolated private static func labels(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
            .compactMap { attr(element, $0) as? String }.filter { !$0.isEmpty }
    }

    nonisolated private static func collect(_ element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        guard depth < 30 else { return [] }
        return [element] + children(element).flatMap { collect($0, depth: depth + 1) }
    }

    nonisolated private static func elements() -> [AXUIElement] {
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetMessagingTimeout(app, 3)
        let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        // 先查询当前键盘窗口，再查询其他可见窗口。
        if let value = attr(app, kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
            let focused = unsafeDowncast(value, to: AXUIElement.self)
            return collect(focused) + windows.filter { !CFEqual($0, focused) }.flatMap { collect($0) }
        }
        return windows.flatMap { collect($0) }
    }

    nonisolated private static func dump() -> [String] {
        elements().compactMap { element in
            var words = labels(element)
            if let title = attr(element, kAXTitleUIElementAttribute), CFGetTypeID(title) == AXUIElementGetTypeID() {
                words += labels(unsafeDowncast(title, to: AXUIElement.self))
            }
            let text = words.joined(separator: " | ")
            return text.isEmpty ? nil : role(element) + ": " + text
        }
    }

    nonisolated private static func find(_ text: String) -> AXUIElement? {
        let all = elements()
        return all.first { labels($0).contains(text) } ?? all.first { labels($0).contains { $0.contains(text) } }
    }

    nonisolated private static func center(_ element: AXUIElement) -> CGPoint? {
        guard let position = attr(element, kAXPositionAttribute), let size = attr(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &dimensions) else { return nil }
        return CGPoint(x: point.x + dimensions.width / 2, y: point.y + dimensions.height / 2)
    }

    nonisolated private static func near(_ text: String, roles: [String]) -> AXUIElement? {
        let all = elements()
        if let exact = all.first(where: { roles.contains(role($0)) && labels($0).contains(text) }) { return exact }
        guard let title = all.first(where: { labels($0).contains(text) }), let point = center(title) else { return nil }
        let candidates = all.compactMap { element -> (AXUIElement, CGFloat)? in
            guard roles.contains(role(element)), let location = center(element) else { return nil }
            return (element, abs(location.y - point.y))
        }
        guard let nearest = candidates.min(by: { $0.1 < $1.1 }), nearest.1 < 30 else { return nil }
        return nearest.0
    }

    // 投递给本应用的事件队列，不移动用户的鼠标。
    private func mouse(_ point: CGPoint, kind: String) throws {
        guard ["left", "right", "control", "double"].contains(kind) else { throw Failure("Invalid mouse event: " + kind) }
        guard let screen = NSScreen.screens.first else { throw Failure("No screen") }
        let location = NSPoint(x: point.x, y: screen.frame.height - point.y)
        let hits = NSApp.windows.filter { $0.isVisible && $0.frame.contains(location) }
        guard let target = hits.max(by: {
            ($0.level.rawValue, $0.isSheet ? 1 : 0, -$0.orderedIndex) < ($1.level.rawValue, $1.isSheet ? 1 : 0, -$1.orderedIndex)
        }) else { throw Failure("No window at point") }
        let right = kind == "right"
        for count in 1...(kind == "double" ? 2 : 1) {
            for type in [right ? NSEvent.EventType.rightMouseDown : .leftMouseDown, right ? .rightMouseUp : .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: target.convertPoint(fromScreen: location),
                                                     modifierFlags: kind == "control" ? .control : [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: count, pressure: 1) else {
                    throw Failure("Cannot create mouse event")
                }
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    @MainActor
    private final class MenuCapture {
        var menu: NSMenu?
        var titles: [String] = []
    }

    private func track(pick: String?, trigger: () throws -> Void) async throws -> [String] {
        let capture = MenuCapture()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard capture.menu == nil, let menu = note.object as? NSMenu else { return }
                capture.menu = menu
                capture.titles = menu.items.map { $0.isSeparatorItem ? "----" : $0.title }
                RunLoop.main.perform(inModes: [.eventTracking]) {
                    MainActor.assumeIsolated { capture.menu?.cancelTrackingWithoutAnimation() }
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try trigger()
        for _ in 0..<40 where capture.menu == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let menu = capture.menu else { throw Failure("Menu did not open") }
        if let pick {
            guard let index = menu.items.firstIndex(where: { $0.title == pick }), menu.items[index].isEnabled else {
                throw Failure("Menu item unavailable: " + pick + " in " + capture.titles.joined(separator: ", "))
            }
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { capture.menu?.performActionForItem(at: index) }
            }
        }
        return capture.titles
    }

    private func alert(_ args: [String]) throws -> [String: Any] {
        guard let modal = NSApp.modalWindow else {
            if args.isEmpty { return ["present": false] }
            throw Failure("No modal alert")
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let all = modal.contentView.map(views) ?? []
        let buttons = all.compactMap { $0 as? NSButton }
        let result: [String: Any] = ["present": true, "sheet": modal.sheetParent === window.window,
                                     "onsheet": modal.sheetParent != nil && modal.sheetParent === window.window.attachedSheet,
                                     "buttons": buttons.map(\.title),
                                     "texts": all.compactMap { ($0 as? NSTextField)?.stringValue }]
        if let title = args.first {
            guard let button = buttons.first(where: { $0.title == title }) else { throw Failure("Alert button not found: " + title) }
            if args.count > 1 {
                guard let field = all.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }) else {
                    throw Failure("Alert text field not found")
                }
                modal.makeFirstResponder(nil)
                field.stringValue = args[1]
            }
            RunLoop.main.perform(inModes: [.modalPanel, .default]) { button.performClick(nil) }
        }
        return result
    }
}
#endif
