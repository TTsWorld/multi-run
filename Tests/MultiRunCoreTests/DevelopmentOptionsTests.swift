import XCTest
@testable import MultiRunCore

@MainActor
final class DevelopmentOptionsTests: XCTestCase {
    func testUpdateOverridesRequireBothRootAndTargetInsideRoot() throws {
        let f = try Fixture()
        let override = ["MULTIRUN_UPDATE_FEED": "http://127.0.0.1/feed", "MULTIRUN_UPDATE_KEY": "test-key"]
        let untrusted = DevelopmentOptions(environment: override, publicKey: "built-in", applicationURL: f.root.appendingPathComponent("App.app"))
        XCTAssertEqual(untrusted.updatePublicKey, "built-in")
        var environment = override; environment["MULTIRUN_HOME"] = f.root.path
        let outside = DevelopmentOptions(environment: environment, publicKey: "built-in", applicationURL: URL(fileURLWithPath: "/Applications/Multi-run.app"))
        XCTAssertEqual(outside.updateFeed, untrusted.updateFeed)
        XCTAssertEqual(outside.updatePublicKey, "built-in")
        let inside = DevelopmentOptions(environment: environment, applicationURL: f.root.appendingPathComponent("App.app"))
        XCTAssertTrue(inside.isIsolated)
        XCTAssertEqual(inside.updatePublicKey, "test-key")
        XCTAssertEqual(inside.updateFeed.absoluteString, "http://127.0.0.1/feed")
        let alias = f.root.appendingPathComponent("outside")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: f.root.deletingLastPathComponent())
        let escaped = DevelopmentOptions(environment: environment, publicKey: "built-in", applicationURL: alias.appendingPathComponent("App.app"))
        XCTAssertEqual(escaped.updatePublicKey, "built-in")
    }
}

extension DevelopmentOptionsTests {
    func testHelperReadsVersionAndPublicKeyFromItsContainingApplication() throws {
        let f = try Fixture(), app = try f.app("MultiRun", version: "7.8.9", bundle: "dev.multirun.app")
        let helpers = app.appendingPathComponent("Contents/Helpers")
        try f.fm.createDirectory(at: helpers, withIntermediateDirectories: true)
        let executable = helpers.appendingPathComponent("multirun")
        try Data("合成命令行文件".utf8).write(to: executable)
        var info = try XCTUnwrap(ClientLocator.info(app)); info["MRUpdatePublicKey"] = String(repeating: "A", count: 43) + "="
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let target = try XCTUnwrap(ApplicationBundle.containing(executable))
        XCTAssertEqual(target, app)
        let options = DevelopmentOptions(environment: ["MULTIRUN_HOME": f.root.path], applicationURL: target)
        XCTAssertEqual(options.updatePublicKey, info["MRUpdatePublicKey"] as? String)
        XCTAssertEqual(ApplicationBundle.version(at: target), "7.8.9")
        XCTAssertTrue(UpdateServices(paths: f.paths, options: options).packages.configuration.hasKey)
    }
}

extension DevelopmentOptionsTests {
    func testQuietNeedsAnIsolatedRootAndSurvivesAnUpdateRestart() {
        XCTAssertFalse(DevelopmentOptions(environment: ["MULTIRUN_QUIET": "1"], publicKey: "").quiet)
        XCTAssertFalse(DevelopmentOptions(environment: ["MULTIRUN_HOME": "/private/tmp/none", "MULTIRUN_QUIET": "0"], publicKey: "").quiet)
        let quiet = DevelopmentOptions(environment: ["MULTIRUN_HOME": "/private/tmp/none", "MULTIRUN_QUIET": "1"], publicKey: "")
        XCTAssertTrue(quiet.quiet)
        XCTAssertEqual(quiet.updateEnvironment["MULTIRUN_QUIET"], "1")
    }
}
