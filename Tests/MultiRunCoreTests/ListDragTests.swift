import AppKit
import ObjectiveC
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

// 走系统表格自己的拖放接口，确认拖动排序真的接到了存盘。不起真正的拖动会话，不碰鼠标。
@MainActor
private final class DragInfo: NSObject, @preconcurrency NSDraggingInfo {
    let board = NSPasteboard(name: .init("multirun-test-drag-" + UUID().uuidString))
    let source: Any?
    let location: NSPoint
    let window: NSWindow?
    init(source: Any?, location: NSPoint, window: NSWindow) { self.source = source; self.location = location; self.window = window }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 7 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@MainActor
final class ListDragTests: XCTestCase {
    // 没有真正初始化过的拖动会话不能释放。
    private static var sessions: [AnyObject] = []

    func testDraggingReordersWithinASectionAndIsSaved() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let f = try AppModelFixture(), _ = try f.profile(.claude, "甲"), _ = try f.profile(.claude, "乙")
        let group = try await f.controller.createGroup(client: .claude, name: "团队", seed: .empty)
        for name in ["丙", "丁"] { try f.store.setGroup(try f.profile(.claude, name), to: .group(group.id)) }
        f.model.refresh()
        let host = NSHostingView(rootView: AccountPage(model: f.model, client: .claude))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 580, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        func pump() { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded() }
        pump()
        func outlines(_ view: NSView) -> [NSOutlineView] { ((view as? NSOutlineView).map { [$0] } ?? []) + view.subviews.flatMap(outlines) }
        let outline = try XCTUnwrap(outlines(host).first)
        let source = try XCTUnwrap(outline.dataSource)
        // 表格是平的：段标题和内容都是根下的行，放下的位置就是行号。
        func item(_ row: Int) throws -> Any { try XCTUnwrap(outline.item(atRow: row)) }
        func draggable(_ row: Int) throws -> Bool { source.outlineView?(outline, pasteboardWriterForItem: try item(row)) != nil }
        func drop(_ row: Int, at index: Int) throws -> Bool {
            let dragged = try item(row)
            let writer = try XCTUnwrap(source.outlineView?(outline, pasteboardWriterForItem: dragged))
            let info = DragInfo(source: outline, location: outline.convert(NSPoint(x: 200, y: outline.rect(ofRow: row).midY), to: nil), window: window)
            defer { info.board.releaseGlobally() }
            info.board.clearContents(); info.board.writeObjects([writer])
            let session = class_createInstance(NSDraggingSession.self, 0)! as AnyObject
            Self.sessions.append(session)
            source.outlineView?(outline, draggingSession: unsafeBitCast(session, to: NSDraggingSession.self), willBeginAt: .zero, forItems: [dragged])
            let allowed = source.outlineView?(outline, validateDrop: info, proposedItem: nil, proposedChildIndex: index) ?? []
            let accepted = allowed.isEmpty ? false : source.outlineView?(outline, acceptDrop: info, item: nil, childIndex: index) ?? false
            pump()
            return accepted
        }
        func saved() throws -> [String] { try f.store.listed().filter { $0.client == .claude }.map(\.name) }

        XCTAssertEqual(try saved(), ["默认", "甲", "乙", "丙", "丁"])
        // 行依次是：第一段的空标题、留白、默认、甲、乙、"团队"标题、丙、丁。
        XCTAssertEqual(outline.numberOfRows, 8)
        XCTAssertEqual(try (0..<8).map(draggable), [false, false, true, true, true, false, true, true])
        // "乙"拖到"默认"前面。
        XCTAssertTrue(try drop(4, at: 2))
        XCTAssertEqual(try saved(), ["乙", "默认", "甲", "丙", "丁"])
        XCTAssertEqual(f.model.profiles.filter { $0.client == .claude }.map(\.name), try saved())
        // "丙"拖到本段最后。
        XCTAssertTrue(try drop(6, at: 8))
        XCTAssertEqual(try saved(), ["乙", "默认", "甲", "丁", "丙"])
        // 拖不到别的段。
        let before = try Data(contentsOf: f.store.paths.catalog)
        XCTAssertFalse(try drop(2, at: 7))
        XCTAssertFalse(try drop(6, at: 3))
        XCTAssertEqual(try Data(contentsOf: f.store.paths.catalog), before)
        XCTAssertFalse(window.isVisible)
    }
}
