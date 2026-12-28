import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class UpdatePromptTests: XCTestCase {
    func testNewPromptClosesPreviousAndStaleButtonCannotCloseOrActOnTheNewPrompt() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let r = try UpdateTestRig()
        var shown: [NSAlert] = [], closed: [NSWindow] = [], downloaded = 0
        let prompt = UpdatePrompt(updater: r.updater, openDownloadPage: { downloaded += 1 }, showWindow: { shown.append($0) }, closeWindow: { closed.append($0) })
        prompt.show(.available(r.release))
        let old = try XCTUnwrap(shown.last)
        prompt.show(.downloadPage("合成说明"))
        let new = try XCTUnwrap(shown.last)
        XCTAssertEqual(closed.count, 1); XCTAssertTrue(closed[0] === old.window)
        prompt.clicked(old.buttons[0])
        XCTAssertEqual(closed.count, 2); XCTAssertTrue(closed[1] === old.window)
        XCTAssertEqual(downloaded, 0); XCTAssertNil(r.updater.pendingVersion)
        prompt.clicked(new.buttons[0])
        XCTAssertEqual(closed.count, 3); XCTAssertTrue(closed[2] === new.window); XCTAssertEqual(downloaded, 1)
        XCTAssertFalse(old.window.isVisible); XCTAssertFalse(new.window.isVisible)
    }
}
