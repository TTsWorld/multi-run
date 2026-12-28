import AppKit
import SwiftUI
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class LoginItemTests: XCTestCase {
    func testLoginItemReadsActualStateAndFakeRecordsChanges() throws {
        let f = try ControllerFixture(), item = RecordingLoginItem(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
        let model = AppModel(store: f.files.store, controller: f.controller, relay: nil,
                             locator: ClientLocator(home: f.files.root, applications: f.files.root, registered: { _ in nil }), loginItem: item)
        XCTAssertFalse(model.loginAtLaunch)
        model.setLoginAtLaunch(true)
        XCTAssertTrue(model.loginAtLaunch)
        try item.setEnabled(false)
        XCTAssertFalse(model.loginAtLaunch)
        XCTAssertTrue(model.settings.launchAtLogin)
        XCTAssertTrue(try String(contentsOf: f.files.paths.systemCalls, encoding: .utf8).contains("loginItem.setEnabled"))
    }
}
