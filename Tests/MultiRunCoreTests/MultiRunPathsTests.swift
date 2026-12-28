import XCTest
@testable import MultiRunCore

@MainActor
final class MultiRunPathsTests: XCTestCase {
    func testAllIsolatedPathsUseOneRootAndDefaultAccountsUseSyntheticHome() throws {
        let f = try Fixture(), paths = f.paths
        XCTAssertTrue(paths.isIsolated)
        for url in [paths.support, paths.profiles, paths.userHome, paths.launchers, paths.logs,
                    paths.catalog, paths.settings, paths.runtimes, paths.updates, paths.updateLock, paths.log, paths.systemCalls] {
            XCTAssertTrue(url.path.hasPrefix(f.root.path + "/"), url.path)
        }
        XCTAssertEqual(paths.userHome.path, f.root.appendingPathComponent("user").path)
        XCTAssertEqual(paths.launchers.lastPathComponent, "Applications")
        XCTAssertEqual(paths.systemCalls.deletingLastPathComponent().path, f.root.path)
        for client in ClientKind.allCases {
            let directories = paths.defaultDirectories(for: client)
            XCTAssertTrue(try XCTUnwrap(directories.data).path.hasPrefix(paths.userHome.path + "/"))
            XCTAssertTrue(try XCTUnwrap(directories.home).path.hasPrefix(paths.userHome.path + "/"))
        }
        let normal = MultiRunPaths(home: f.root)
        XCTAssertFalse(normal.isIsolated)
        XCTAssertEqual(normal.launchers.path, f.root.appendingPathComponent("Applications/Multi-run").path)
        XCTAssertEqual(normal.log.path, f.root.appendingPathComponent("Library/Logs/MultiRun.log").path)
    }
}
