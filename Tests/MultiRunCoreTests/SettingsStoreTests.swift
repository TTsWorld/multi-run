import XCTest
@testable import MultiRunCore

@MainActor
final class SettingsStoreTests: XCTestCase {
    func testMissingSettingsAndPartialSettingsHaveDesignDefaults() throws {
        let f = try Fixture(), store = SettingsStore(paths: f.paths)
        XCTAssertEqual(store.settings, AppSettings())
        XCTAssertFalse(f.fm.fileExists(atPath: f.paths.settings.path))
        _ = try f.directory("support")
        try Data(#"{"quitClientsOnExit":true,"collapsedSections":["codex"]}"#.utf8).write(to: f.paths.settings)
        store.reload()
        XCTAssertNil(store.notice)
        XCTAssertTrue(store.settings.quitClientsOnExit)
        XCTAssertTrue(store.settings.loginInOwnWindow)
        XCTAssertTrue(store.settings.reopenAfterClientUpdate)
        XCTAssertFalse(store.settings.launcherApps)
        XCTAssertTrue(store.settings.showCurrentAccount)
        XCTAssertEqual(store.settings.updateMode, .ask)
        XCTAssertEqual(store.settings.collapsedSections, [.codex])
    }

    func testSectionNamesWrittenByOlderBuildsAreSkippedInsteadOfDamagingSettings() throws {
        let f = try Fixture()
        _ = try f.directory("support")
        try Data(#"{"collapsedSections":["awake","codex","usage"],"launcherApps":true}"#.utf8).write(to: f.paths.settings)
        let store = SettingsStore(paths: f.paths)
        XCTAssertNil(store.notice)
        XCTAssertTrue(store.hasValidSettings)
        XCTAssertEqual(store.settings.collapsedSections, [.codex])
        XCTAssertTrue(store.settings.launcherApps)
        try store.update { $0.collapsedSections.insert(.claude) }
        XCTAssertEqual(try SettingsStore.read(paths: f.paths).collapsedSections, [.claude, .codex])
    }

    func testSettingsWrittenBeforeShortcutsWereRemovedStayValid() throws {
        let f = try Fixture()
        try f.fm.createDirectory(at: f.paths.support, withIntermediateDirectories: true)
        try Data(#"{"panelShortcut":true,"profileShortcuts":true,"collapsedSections":["settings","claude"],"launcherApps":true}"#.utf8).write(to: f.paths.settings)
        let store = SettingsStore(paths: f.paths)
        XCTAssertTrue(store.isWritable); XCTAssertNil(store.notice)
        XCTAssertTrue(store.settings.launcherApps)
        XCTAssertEqual(store.settings.collapsedSections, [.claude])
        try store.update { $0.colorfulIcon = false }
        XCTAssertFalse(try String(contentsOf: f.paths.settings, encoding: .utf8).contains("Shortcut"))
        XCTAssertEqual(AppSettings().collapsedSections, [])
    }

    func testSettingsAreLockedRereadAndSavedPrivately() throws {
        let f = try Fixture(), a = SettingsStore(paths: f.paths), b = SettingsStore(paths: f.paths)
        let checked = Date(timeIntervalSince1970: 1234)
        try a.update { $0.loginInOwnWindow = false; $0.skippedUpdateVersion = "2.0"; $0.lastUpdateCheck = checked }
        try b.update { $0.launcherApps = true; $0.updateMode = .automatic; $0.collapsedSections = [.claude] }
        a.reload()
        XCTAssertFalse(a.settings.loginInOwnWindow)
        XCTAssertTrue(a.settings.launcherApps)
        XCTAssertEqual(a.settings.skippedUpdateVersion, "2.0")
        XCTAssertEqual(a.settings.lastUpdateCheck, checked)
        XCTAssertEqual(a.settings.updateMode, .automatic)
        XCTAssertEqual(a.settings.collapsedSections, [.claude])
        XCTAssertEqual(try f.fm.attributesOfItem(atPath: f.paths.settings.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try f.fm.attributesOfItem(atPath: f.paths.support.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertTrue(f.fm.fileExists(atPath: f.paths.support.appendingPathComponent("settings.lock").path))
    }

    func testBadSettingsPreserveOriginalAndStopAllWritesUntilRepaired() throws {
        for value in ["损坏", #"{"launcherApps":"不是布尔值"}"#, #"{"collapsedSections":[false]}"#] {
            let f = try Fixture()
            _ = try f.directory("support")
            let bytes = Data(value.utf8)
            try bytes.write(to: f.paths.settings)
            let before = try tree(f.root)
            let settings = SettingsStore(paths: f.paths)
            XCTAssertFalse(settings.isWritable)
            XCTAssertEqual(settings.settings, AppSettings())
            XCTAssertTrue(settings.notice?.contains("原文件未被覆盖") == true)
            XCTAssertThrowsError(try settings.update { $0.launcherApps = true })
            XCTAssertEqual(try tree(f.root), before)
            try Data("{}".utf8).write(to: f.paths.settings)
            settings.reload()
            XCTAssertTrue(settings.isWritable)
            try settings.update { $0.quitClientsOnExit = true }
            XCTAssertTrue(settings.settings.quitClientsOnExit)
        }
    }

    func testSettingsSymlinkCannotOverwriteItsTarget() throws {
        let f = try Fixture(); _ = try f.directory("support")
        let target = f.root.appendingPathComponent("target")
        try Data("{}".utf8).write(to: target)
        try f.fm.createSymbolicLink(at: f.paths.settings, withDestinationURL: target)
        let settings = SettingsStore(paths: f.paths)
        XCTAssertThrowsError(try settings.update { $0.launcherApps = true })
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "{}")
    }
}

extension SettingsStoreTests {
    func testSettingsApplicationReadsCommittedValuesAfterTheWriteLockIsReleased() throws {
        let f = try Fixture(), store = SettingsStore(paths: f.paths)
        var applied = false
        store.onChange = { incoming in
            XCTAssertEqual(store.settings, incoming)
            do {
                let lock = try FileLock(url: f.paths.support.appendingPathComponent("settings.lock"))
                withExtendedLifetime(lock) { applied = incoming.launcherApps }
            } catch { XCTFail("应用设置时仍占着写锁：\(error)") }
        }
        defer { store.onChange = nil }
        try store.update { $0.launcherApps = true }
        XCTAssertTrue(applied)
    }
}
