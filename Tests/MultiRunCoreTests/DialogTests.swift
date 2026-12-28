import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
private final class DialogCanvas: NSView {
    override func draw(_ dirtyRect: NSRect) { NSColor.white.setFill(); bounds.fill() }
}

@MainActor
final class DialogTests: XCTestCase {
    func testAllDialogsClosePanelActivateAndRenderNonOverlappingAccessoriesOffscreen() throws {
        let f = try AppModelFixture(), p = try f.profile(), codex = try f.profile(.codex)
        _ = f.running(p); f.model.refresh()
        let dialogs = try XCTUnwrap(f.model.dialogs as? RecordingDialogs)
        defer { dialogs.inspect = nil; f.model.onClosePanel = nil }
        let recorder = SystemCallRecorder(file: f.files.paths.systemCalls)
        f.model.onClosePanel = { recorder.record("panel.close") }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let images = root.appendingPathComponent(".build/dialog-layouts")
        try f.files.fm.createDirectory(at: images, withIntermediateDirectories: true)
        var count = 0, attachments = 0
        dialogs.inspect = { alert in
            count += 1
            let rows = try! String(contentsOf: f.files.paths.systemCalls, encoding: .utf8).split(separator: "\n").suffix(3).map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
            XCTAssertEqual(rows.compactMap { $0["name"] as? String }, ["panel.close", "dialog.activate", "dialog.present"])
            guard let view = alert.accessoryView else { return }
            attachments += 1
            XCTAssertGreaterThanOrEqual(view.bounds.width, 240); XCTAssertGreaterThanOrEqual(view.bounds.height, 24)
            let controls = view is NSControl ? [] : view.subviews
            for control in controls {
                XCTAssertTrue(view.bounds.contains(control.frame)); XCTAssertGreaterThanOrEqual(control.frame.height, 22)
            }
            for (index, a) in controls.enumerated() {
                for b in controls.dropFirst(index + 1) { XCTAssertFalse(a.frame.intersects(b.frame)) }
            }
            let canvas = DialogCanvas(frame: view.bounds)
            canvas.addSubview(view)
            let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
            canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
            let png = bitmap.representation(using: .png, properties: [:])!
            XCTAssertGreaterThan(png.count, 100)
            try! png.write(to: images.appendingPathComponent("dialog-\(attachments).png"))
        }
        f.model.confirmDuplicate(p)
        f.model.confirmDuplicate(codex)
        f.model.confirmDelete(p)
        f.model.confirmDeleteGroup(ProfileGroup(client: .claude, name: "空分组"))
        XCTAssertEqual(f.model.edit(p) { $0.values.group = .defaultAccount }, .cancelled)
        XCTAssertEqual(count, 5); XCTAssertEqual(attachments, 2)
        XCTAssertTrue(f.workspace.terminations.isEmpty)
    }
    func testDialogWordingNamesTheCopyAndTheAccountThatIsNotAffected() throws {
        for (client, account) in [(ClientKind.claude, "Claude"), (.codex, "ChatGPT")] {
            let f = try AppModelFixture(), p = try f.profile(client)
            let dialogs = try XCTUnwrap(f.model.dialogs as? RecordingDialogs)
            var seen: [[String]] = []
            dialogs.inspect = { seen.append([$0.messageText, $0.informativeText]) }
            f.model.confirmDelete(p)
            f.model.confirmDuplicate(p)
            XCTAssertEqual(seen[0], ["删除分身“工作”？", "它在本机的登录信息和会话可以移到废纸篓，之后还能恢复；也可以留在原处，以后再导入回来。你的 \(account) 账号不受影响。请先退出它，并关闭用它打开的终端。"])
            XCTAssertEqual(seen[1][0], "把“工作”复制成新分身")
        }
    }

    func testDuplicateDialogNumbersDefaultNameAndChangesButtonWithCodexHistory() throws {
        let f = try AppModelFixture(), p = try f.profile(.codex, "Straße")
        _ = try f.profile(.codex, "STRASSE 副本"); _ = try f.profile(.codex, "strasse 副本 2")
        _ = f.running(p); f.model.refresh()
        let dialogs = try XCTUnwrap(f.model.dialogs as? RecordingDialogs)
        dialogs.inspect = { alert in
            let controls = alert.accessoryView!.subviews
            XCTAssertTrue(alert.informativeText.contains("只复制设置时可以保持客户端和终端运行"))
            XCTAssertEqual((controls[0] as? NSTextField)?.stringValue, "Straße 副本 3")
            XCTAssertEqual(alert.buttons[0].title, "复制")
            let history = controls[1] as! NSButton
            XCTAssertEqual(history.state, .off)
            history.state = .on
            (history.target as! CopyDialogOptions).changed(history)
            XCTAssertEqual(alert.buttons[0].title, "退出并复制")
            history.state = .off
            (history.target as! CopyDialogOptions).changed(history)
            XCTAssertEqual(alert.buttons[0].title, "复制")
        }
        f.model.confirmDuplicate(p)
    }
}
