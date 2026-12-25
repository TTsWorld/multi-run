import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class ClientLocatorTests: XCTestCase {
    func testClientLocationsAndDockStatesAreCachedBetweenExplicitRefreshes() throws {
        let f = try Fixture()
        var searches = 0
        let locator = ClientLocator(home: f.root, applications: f.root, registered: { _ in searches += 1; return nil })
        for _ in 0..<20 { XCTAssertNil(locator.find(.claude)) }
        XCTAssertEqual(searches, 1)
        locator.refresh(); XCTAssertNil(locator.find(.claude)); XCTAssertEqual(searches, 2)
        let model = try AppModelFixture(), p = try model.profile()
        model.model.toggleDock(p)
        let before = try String(contentsOf: model.files.paths.systemCalls, encoding: .utf8)
        for _ in 0..<20 { XCTAssertTrue(model.model.isDocked(p)) }
        XCTAssertEqual(try String(contentsOf: model.files.paths.systemCalls, encoding: .utf8), before)
        model.dockSystem.entries = []; model.model.refreshAccountCaches()
        XCTAssertFalse(model.model.isDocked(p))
    }
}
