@testable import MultiRunApp
import Combine
import XCTest
@testable import MultiRunCore

@MainActor
final class UpdateWatchTests: XCTestCase {

    func testUpdateWatchChecksEveryConditionAndBoundary() throws {
        let f = try Fixture(), p = try f.store.create(client: .claude, name: "工作")
        let changed = Date(timeIntervalSince1970: 1000)
        func decision(_ profile: Profile = p, stopped: TimeInterval = 1000, change: Date? = changed, restart: Date? = changed,
                      userQuit: Bool = false, official: Bool = true, now: TimeInterval = 1004) -> Bool {
            UpdateWatch.shouldReopen(profile: profile, stoppedAt: Date(timeIntervalSince1970: stopped), versionChangedAt: change,
                                     restartedAt: restart, userRequestedQuit: userQuit, fromOfficial: official, now: Date(timeIntervalSince1970: now))
        }
        XCTAssertTrue(decision())
        XCTAssertFalse(decision(.system(.claude)))
        XCTAssertFalse(decision(change: nil)); XCTAssertFalse(decision(restart: nil))
        XCTAssertFalse(decision(userQuit: true)); XCTAssertFalse(decision(official: false))
        XCTAssertFalse(decision(now: 1003.999))
        XCTAssertFalse(decision(stopped: 820)); XCTAssertTrue(decision(stopped: 820.001))
        XCTAssertFalse(decision(stopped: 1180, now: 1184)); XCTAssertTrue(decision(stopped: 1179.999, now: 1184))
        XCTAssertFalse(decision(restart: Date(timeIntervalSince1970: 999)))
    }
}
