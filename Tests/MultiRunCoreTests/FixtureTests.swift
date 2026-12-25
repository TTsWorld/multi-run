import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class FixtureTests: XCTestCase {
    func testConcurrentBackgroundFixturesRegisterAndRecordEveryRootSafely() async throws {
        let roots = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    XCTAssertFalse(Thread.isMainThread)
                    let f = try Fixture(), root = f.root
                    try Data("临时数据".utf8).write(to: f.directory("nested").appendingPathComponent("file"))
                    let snapshot = FixtureCleanupObserver.shared.snapshot()
                    XCTAssertEqual(snapshot.roots.filter { $0 == root }.count, 1)
                    XCTAssertNotNil(snapshot.names[root.path])
                    return root
                }
            }
            var roots: [URL] = []
            for try await root in group { roots.append(root) }
            return roots
        }
        XCTAssertEqual(Set(roots).count, 32)
        let snapshot = FixtureCleanupObserver.shared.snapshot()
        for root in roots {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
            XCTAssertEqual(snapshot.roots.filter { $0 == root }.count, 1)
            XCTAssertNotNil(snapshot.names[root.path])
        }
    }
    func testSyntheticApplicationsContainReadableIcons() throws {
        let f = try Fixture(), app = try f.app()
        let name = try XCTUnwrap(ClientLocator.info(app)?["CFBundleIconFile"] as? String)
        let file = app.appendingPathComponent("Contents/Resources").appendingPathComponent(name)
        let image = try XCTUnwrap(NSImage(contentsOf: file))
        XCTAssertTrue(image.isValid)
        let base = ProfileIcon.baseImage(for: app)
        XCTAssertEqual(base.tiffRepresentation, image.tiffRepresentation)
    }
    func testFixtureRemovesReadOnlyTreesWithoutFollowingLinks() throws {
        let outside = try Fixture(), sentinel = outside.root.appendingPathComponent("keep")
        try Data("保留".utf8).write(to: sentinel)
        _ = chmod(sentinel.path, 0o400)
        var f: Fixture? = try Fixture()
        let root = f!.root, nested = try f!.directory("readonly/nested")
        try Data("测试".utf8).write(to: nested.appendingPathComponent("file"))
        try f!.fm.createSymbolicLink(at: root.appendingPathComponent("external"), withDestinationURL: outside.root)
        _ = chmod(nested.path, 0o500); _ = chmod(nested.deletingLastPathComponent().path, 0o500); _ = chmod(root.path, 0o500)
        f = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(FileSafety.info(sentinel)!.st_mode & 0o777, 0o400)
    }
}
