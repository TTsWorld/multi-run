import AppKit
import ObjectiveC
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

// 账号页能拖的行左边那条留白：悬停时的拖动标志、手形指针，以及这一条里的操作。窗口放在屏幕外、从不显示。
@MainActor
final class AccountPageGripTests: XCTestCase {
    private struct Page {
        let window: NSWindow
        let host: NSView
        // 行内容（右键菜单盖住的范围，也就是悬停的范围），从上到下。
        let rows: [MenuAreaView]
    }

    // "默认""工作""个人"在没分组的段里，"客户 A"自己一段。
    private func fixture() async throws -> (AppModelFixture, [String: Profile]) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture()
        let work = try f.profile(.claude, "工作"), own = try f.profile(.claude, "个人"), client = try f.profile(.claude, "客户 A")
        let group = try await f.controller.createGroup(client: .claude, name: "客户项目", seed: .empty)
        try f.store.setGroup(client, to: .group(group.id)); f.model.refresh()
        return (f, ["工作": work, "个人": own, "客户 A": client])
    }
    private func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded()
    }
    private func page(_ f: AppModelFixture, hovering profile: Profile? = nil) -> Page {
        var hover = RowHover()
        if let profile { hover.update(profile.id, inside: true) }
        let host = NSHostingView(rootView: AccountPage(model: f.model, client: .claude, hover: hover))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 580, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentView = host
        settle(host)
        func areas(_ view: NSView) -> [MenuAreaView] { (view as? MenuAreaView).map { [$0] } ?? view.subviews.flatMap(areas) }
        return Page(window: window, host: host, rows: areas(host).sorted { $0.convert(NSPoint.zero, to: host).y < $1.convert(NSPoint.zero, to: host).y })
    }

    // 和上一次相比变了的像素，单位是点。
    private func changes(_ page: Page, from base: Page) throws -> [NSPoint] {
        func render(_ page: Page) throws -> NSBitmapImageRep {
            let bitmap = try XCTUnwrap(page.host.bitmapImageRepForCachingDisplay(in: page.host.bounds))
            page.host.cacheDisplay(in: page.host.bounds, to: bitmap)
            return bitmap
        }
        let a = try render(base), b = try render(page)
        XCTAssertEqual(a.pixelsWide, b.pixelsWide); XCTAssertEqual(a.pixelsHigh, b.pixelsHigh)
        let first = try XCTUnwrap(a.bitmapData), second = try XCTUnwrap(b.bitmapData)
        let size = a.bitsPerPixel / 8, scale = CGFloat(a.pixelsWide) / page.host.bounds.width
        var result: [NSPoint] = []
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide where memcmp(first + y * a.bytesPerRow + x * size, second + y * b.bytesPerRow + x * size, size) != 0 {
                result.append(NSPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale))
            }
        }
        return result
    }

    func testHoverKeepsOnlyTheRowUnderTheMouse() {
        let first = UUID(), second = UUID()
        var hover = RowHover()
        hover.update(first, inside: true)
        XCTAssertEqual(hover.row, first)
        // 先进了下一行，上一行的离开才到。
        hover.update(second, inside: true); hover.update(first, inside: false)
        XCTAssertEqual(hover.row, second)
        hover.update(second, inside: false)
        XCTAssertNil(hover.row)
        hover.update(first, inside: true); hover.clear()
        XCTAssertNil(hover.row)
    }

    func testTheGripAppearsInTheLeftMarginWithoutMovingAnything() async throws {
        let (f, profiles) = try await fixture()
        let resting = page(f)
        XCTAssertEqual(try changes(page(f), from: resting), [])
        for name in ["工作", "个人"] {
            let index = name == "工作" ? 1 : 2
            let hovered = page(f, hovering: profiles[name])
            let changed = try changes(hovered, from: resting)
            let row = resting.rows[index].convert(resting.rows[index].bounds, to: resting.host)
            XCTAssertFalse(changed.isEmpty, name)
            // 卡片左边缘在 20pt，图标图片从 30pt 开始：标志只落在两者之间、本行的中间。
            XCTAssertTrue(changed.allSatisfy { $0.x >= 23 && $0.x < 31 && abs($0.y - row.midY) <= 6 }, "\(name) \(changed.prefix(5))")
        }
    }

    func testTheGripIsClearedOnceTheOrderChanges() async throws {
        let (f, profiles) = try await fixture()
        let hovered = page(f, hovering: profiles["工作"])
        XCTAssertFalse(try changes(hovered, from: page(f)).isEmpty)
        f.model.move(try XCTUnwrap(f.model.profiles.first { $0.id == profiles["工作"]?.id }), to: .down)
        settle(hovered.host)
        // 和没有悬停、同样顺序的页面一样。
        XCTAssertEqual(try changes(hovered, from: page(f)), [])
    }

    func testASectionWithOneRowShowsNoGrip() async throws {
        let (f, profiles) = try await fixture()
        XCTAssertEqual(try changes(page(f, hovering: profiles["客户 A"]), from: page(f)), [])
    }

    // 拦下来的拖动会话没有真正初始化过，不能释放。
    private static var sessions: [AnyObject] = []

    // 把一串鼠标事件交给按下处的视图；后面的事件先排进本应用的队列，表格跟踪拖动时从那里取。不碰真实鼠标。
    private func send(_ events: [NSEvent], to view: NSView) {
        for event in events.dropFirst() { NSApp.postEvent(event, atStart: false) }
        view.mouseDown(with: events[0])
        while let next = NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: Date().addingTimeInterval(0.1), inMode: .default, dequeue: true) {
            if next.type == .leftMouseUp { view.mouseUp(with: next) } else { view.mouseDragged(with: next) }
        }
    }

    func testDraggingAndRightClickWorkAnywhereInTheStrip() async throws {
        let (f, profiles) = try await fixture()
        for hovering in [nil, profiles["工作"]] {
            let page = page(f, hovering: hovering)
            let area = page.rows[1], frame = area.convert(area.bounds, to: page.host)
            // 卡片从 20pt 到 560pt，行内容要盖住两边的留白，鼠标移到标志上才不会算离开。
            XCTAssertLessThanOrEqual(frame.minX, 20); XCTAssertGreaterThanOrEqual(frame.maxX, 560)
            let content = try XCTUnwrap(page.window.contentView)
            func table(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(table).first }
            let list = try XCTUnwrap(table(page.host))
            func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: page.host.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: page.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            }
            func hit(_ down: NSEvent) throws -> NSView {
                page.rows.forEach { $0.currentEvent = { down } }
                return try XCTUnwrap(content.hitTest(try XCTUnwrap(content.superview).convert(down.locationInWindow, from: nil)))
            }

            // 表格起拖走 NSView 的这个方法；换掉它只做记录，不会真的开始系统拖动。
            let selector = #selector(NSView.beginDraggingSession(with:event:source:))
            let method = try XCTUnwrap(class_getInstanceMethod(NSView.self, selector))
            XCTAssertEqual(class_getInstanceMethod(type(of: list), selector), method, "表格自己实现了起拖，拦截不到")
            var started = 0
            let record: @convention(block) (AnyObject, AnyObject, AnyObject, AnyObject) -> AnyObject? = { _, _, _, _ in
                started += 1
                let session = class_createInstance(NSDraggingSession.self, 0) as AnyObject
                Self.sessions.append(session)
                return session
            }
            let original = method_setImplementation(method, imp_implementationWithBlock(record))
            defer { method_setImplementation(method, original) }
            func drags(from start: NSPoint) throws -> Int {
                let before = started
                let moves = try (1...6).map { try event(.leftMouseDragged, NSPoint(x: start.x, y: start.y + CGFloat($0) * 8)) }
                let down = try event(.leftMouseDown, start)
                send([down] + moves + [try event(.leftMouseUp, NSPoint(x: start.x, y: start.y + 48))], to: try hit(down))
                return started - before
            }

            // 整条的左上角、右下角、标志上，再和行里的空白处比。
            for point in [NSPoint(x: 17, y: frame.minY + 3), NSPoint(x: 29, y: frame.maxY - 3), NSPoint(x: 27, y: frame.midY), NSPoint(x: 400, y: frame.midY)] {
                XCTAssertTrue(try hit(try event(.rightMouseDown, point)) === area, "右键要出这一行的菜单 \(point)")
                XCTAssertEqual(try drags(from: point), 1, "按住要能拖起来 \(point)")
            }
            // 段标题上拖不起任何东西，说明上面数到的是这一行的拖动。
            let header = page.rows[3].convert(page.rows[3].bounds, to: page.host)
            XCTAssertEqual(try drags(from: NSPoint(x: 200, y: header.minY - 20)), 0)
            XCTAssertFalse(page.window.isVisible)
        }
    }

    // 手形指针装上后，系统会在那一行的视图上加跟踪区；不用悬停就该有，和点显没显示无关。
    func testOnlyRowsThatCanBeDraggedHaveThePointerBeforeAnyHover() async throws {
        guard #available(macOS 15.0, *) else { throw XCTSkip("macOS 14 走 onContinuousHover，没有可查的跟踪区") }
        let (f, _) = try await fixture()
        func hasPointer(_ view: NSView) -> Bool {
            view.trackingAreas.contains { area in area.owner.map { String(describing: type(of: $0)).hasPrefix("PointerBridge") } == true }
                || view.subviews.contains(where: hasPointer)
        }
        let resting = page(f)
        let cells = resting.rows.compactMap { row in sequence(first: row as NSView, next: \.superview).first { $0 is NSTableCellView } }
        XCTAssertEqual(cells.map(hasPointer), [true, true, true, false])
        let panel = NSHostingView(rootView: PanelView(model: f.model, close: {}))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = panel
        settle(panel)
        XCTAssertFalse(hasPointer(panel))
    }
}
