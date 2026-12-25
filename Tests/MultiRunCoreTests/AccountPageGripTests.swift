import AppKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

// 账号页悬停时左边留白里的拖动标志。窗口放在屏幕外、从不显示，直接把视图画进位图。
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

    func testTheHoverAreaIncludesTheMarginsAndTheGripBlocksNothing() async throws {
        let (f, profiles) = try await fixture()
        let hovered = page(f, hovering: profiles["工作"])
        let area = hovered.rows[1], frame = area.convert(area.bounds, to: hovered.host)
        // 卡片从 20pt 到 560pt，行内容要盖住两边的留白，鼠标移到小点上才不会算离开。
        XCTAssertLessThanOrEqual(frame.minX, 20); XCTAssertGreaterThanOrEqual(frame.maxX, 560)

        let grip = hovered.host.convert(NSPoint(x: 27, y: frame.midY), to: nil)
        let blank = hovered.host.convert(NSPoint(x: 400, y: frame.midY), to: nil)
        let content = try XCTUnwrap(hovered.window.contentView)
        func hit(_ point: NSPoint, _ type: NSEvent.EventType) throws -> NSView? {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            hovered.rows.forEach { $0.currentEvent = { event } }
            return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        }
        XCTAssertTrue(try hit(grip, .rightMouseDown) === area, "右键点在标志上要出菜单")
        // 按下时标志和空白处落到同一个视图上，表格照常起拖。
        XCTAssertTrue(try hit(grip, .leftMouseDown) === hit(blank, .leftMouseDown))
        func table(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(table).first }
        let list = try XCTUnwrap(table(hovered.host))
        let point = list.convert(grip, from: nil)
        XCTAssertTrue(list.canDragRows(with: [list.row(at: point)], at: point))
        XCTAssertFalse(hovered.window.isVisible)
    }
}
