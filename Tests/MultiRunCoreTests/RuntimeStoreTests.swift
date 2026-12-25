import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore

@MainActor
final class RuntimeStoreTests: XCTestCase {
    func testInterruptedCleanupRetriesOnlyExactRealDirectoriesOutsideListLock() throws {
        let f = try Fixture(), store = f.store
        let profile = try store.create(client: .claude, name: "保留")
        let prefix = ".removed-\(profile.id.uuidString)-"
        let stale = try f.directory("support/Runtimes.noindex/" + prefix + UUID().uuidString)
        let running = try f.directory("support/Runtimes.noindex/" + prefix + UUID().uuidString + "/Client.app")
        let external = try f.directory("external")
        let linked = f.paths.runtimes.appendingPathComponent(prefix + UUID().uuidString)
        try f.fm.createSymbolicLink(at: linked, withDestinationURL: external)
        let malformedNames = [".removed-invalid-" + UUID().uuidString, prefix + "invalid", prefix + UUID().uuidString + "-extra", prefix + UUID().uuidString + ".app"]
        let malformed = try malformedNames.map { try f.directory("support/Runtimes.noindex/" + $0) }
        let file = f.paths.runtimes.appendingPathComponent(prefix + UUID().uuidString)
        try Data("保留文件".utf8).write(to: file)
        var removed: [URL] = []
        let runtime = RuntimeStore(root: f.paths.runtimes, remove: { path in
            XCTAssertNoThrow(try FileLock(url: f.paths.support.appendingPathComponent("profiles.lock")))
            removed.append(path)
            try f.fm.removeItem(at: path)
        })
        try runtime.cleanup(using: store, isRunning: { FileSafety.samePath($0, running) })
        XCTAssertEqual(removed.map(\.path), [stale.path])
        XCTAssertFalse(f.fm.fileExists(atPath: stale.path))
        for path in malformed + [running, linked, external, file] {
            XCTAssertTrue(f.fm.fileExists(atPath: path.path), path.lastPathComponent)
        }
    }

    func testInterruptedCleanupStopsForUnreadableCatalogAndContinuesAfterRemoveFailure() throws {
        let f = try Fixture(), store = f.store
        _ = try store.create(client: .claude, name: "保留")
        for _ in 0..<2 { _ = try f.directory("support/Runtimes.noindex/.removed-\(UUID().uuidString)-\(UUID().uuidString)") }
        let original = try Data(contentsOf: f.paths.catalog)
        let before = try tree(f.paths.runtimes)
        var attempts = 0
        let runtime = RuntimeStore(root: f.paths.runtimes, remove: { path in
            attempts += 1
            if attempts == 1 { throw MultiRunError("模拟清理失败") }
            try f.fm.removeItem(at: path)
        })
        try Data("损坏".utf8).write(to: f.paths.catalog)
        XCTAssertThrowsError(try runtime.cleanup(using: store, isRunning: { _ in false }))
        XCTAssertEqual(try tree(f.paths.runtimes), before)
        XCTAssertEqual(attempts, 0)
        try original.write(to: f.paths.catalog)
        let warnings = try runtime.cleanup(using: store, isRunning: { _ in false })
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(warnings.count, 1)
    }

    func testCleanupDeletesOutsideCatalogLockAndContinuesAfterFailure() throws {
        let f = try Fixture(), store = f.store
        _ = try store.create(client: .claude, name: "保留")
        _ = try f.directory("support/Runtimes.noindex/\(UUID().uuidString)")
        _ = try f.directory("support/Runtimes.noindex/\(UUID().uuidString)")
        var attempted: [URL] = []
        let runtime = RuntimeStore(root: f.paths.runtimes, remove: { url in
            XCTAssertNoThrow(try FileLock(url: f.paths.support.appendingPathComponent("profiles.lock")))
            attempted.append(url)
            if attempted.count == 1 { throw MultiRunError("模拟清理失败") }
            try f.fm.removeItem(at: url)
        })
        XCTAssertNoThrow(try runtime.cleanup(using: store, isRunning: { _ in false }))
        XCTAssertEqual(attempted.count, 2)
        XCTAssertEqual(attempted.filter { f.fm.fileExists(atPath: $0.path) }.count, 1)
    }

    func testHiddenTemporaryCopiesAreRemovedExceptRunningOnes() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let profile = try f.store.create(client: .claude, name: "保留"), official = try f.app()
        let runtime = actions.store(root: f.paths.runtimes)
        _ = runtime.application(for: profile, official: official, isRunning: { _ in false })
        let parent = runtime.directory(for: profile.id)
        let stale = parent.appendingPathComponent(".old-\(UUID().uuidString).app")
        let live = parent.appendingPathComponent(".new-\(UUID().uuidString).app")
        try f.fm.copyItem(at: official, to: stale)
        try f.fm.copyItem(at: official, to: live)
        _ = runtime.application(for: profile, official: official, isRunning: { FileSafety.samePath($0, live) })
        XCTAssertFalse(f.fm.fileExists(atPath: stale.path))
        XCTAssertTrue(f.fm.fileExists(atPath: live.path))
    }

    func testTemporaryCleanupDoesNotFollowARuntimeDirectorySymlink() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let profile = try f.store.create(client: .claude, name: "保留"), official = try f.app()
        let runtime = actions.store(root: f.paths.runtimes)
        _ = try f.directory("support/Runtimes.noindex")
        let external = try f.directory("external")
        let stale = external.appendingPathComponent(".old-\(UUID().uuidString).app")
        try f.fm.copyItem(at: official, to: stale)
        try f.fm.createSymbolicLink(at: runtime.directory(for: profile.id), withDestinationURL: external)
        _ = runtime.application(for: profile, official: official, isRunning: { _ in false })
        XCTAssertTrue(f.fm.fileExists(atPath: stale.path))
    }

    func testOlderIconStampsAreRestyledWithoutRecloning() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let profile = try f.store.create(client: .claude, name: "旧图标"), official = try f.app()
        let runtime = actions.store(root: f.paths.runtimes)
        _ = runtime.application(for: profile, official: official, isRunning: { _ in false })
        let stamp = runtime.directory(for: profile.id).appendingPathComponent("stamp.json")
        for format in [1, 2] {
            try JSONSerialization.data(withJSONObject: ["format": format, "color": profile.color, "initial": profile.initial]).write(to: stamp)
            _ = runtime.application(for: profile, official: official, isRunning: { _ in false })
        }
        XCTAssertEqual(actions.icons, 3)
        XCTAssertEqual(actions.clones, 1)
    }

    func testNewCloneHasCustomNameIconAndUntouchedContents() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let profile = try f.store.create(client: .claude, name: "工/作:一")
        let official = try f.app()
        let before = try tree(official)
        let runtimes = actions.store(root: f.paths.runtimes)
        let app = runtimes.application(for: profile, official: official, isRunning: { _ in false })
        XCTAssertEqual(app.lastPathComponent, "Claude 工-作-一.app")
        XCTAssertEqual(actions.clones, 1)
        XCTAssertEqual(actions.icons, 1)
        XCTAssertTrue(f.fm.fileExists(atPath: app.appendingPathComponent("Icon\r").path))
        XCTAssertEqual(try tree(app.appendingPathComponent("Contents")), try tree(official.appendingPathComponent("Contents")))
        XCTAssertEqual(try tree(official), before)
        XCTAssertEqual(RuntimeStore.owner(of: app, root: f.paths.runtimes), profile.id)
    }

    func testSameVersionReusesClone() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .codex, name: "工作"), source = try f.app(bundle: ClientSpec(.codex).bundleIdentifier)
        let runtimes = actions.store(root: f.paths.runtimes)
        let first = runtimes.application(for: p, official: source, isRunning: { _ in false })
        XCTAssertEqual(runtimes.application(for: p, official: source, isRunning: { _ in false }), first)
        XCTAssertEqual(actions.clones, 1)
        XCTAssertEqual(actions.icons, 1)
    }

    func testRuntimeOwnerAcceptsAnAliasToTheSameRuntimeRoot() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .claude, name: "工作"), source = try f.app()
        let runtimes = actions.store(root: f.paths.runtimes)
        let app = runtimes.application(for: p, official: source, isRunning: { _ in false })
        let alias = f.root.appendingPathComponent("runtime-alias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: f.paths.runtimes)
        let aliasApp = alias.appendingPathComponent(p.id.uuidString).appendingPathComponent(app.lastPathComponent)
        XCTAssertEqual(RuntimeStore.owner(of: aliasApp, root: f.paths.runtimes), p.id)
        XCTAssertNil(RuntimeStore.owner(of: app, root: f.root.appendingPathComponent("other-root")))
    }

    func testOlderCloneIsRebuiltButNewerCloneIsKept() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .claude, name: "工作")
        let v1 = try f.app("v1", version: "1.9"), v2 = try f.app("v2", version: "1.10")
        let runtimes = actions.store(root: f.paths.runtimes)
        _ = runtimes.application(for: p, official: v1, isRunning: { _ in false })
        let newer = runtimes.application(for: p, official: v2, isRunning: { _ in false })
        XCTAssertEqual(ClientLocator.info(newer)?["CFBundleShortVersionString"] as? String, "1.10")
        XCTAssertEqual(actions.clones, 2)
        XCTAssertEqual(runtimes.application(for: p, official: v1, isRunning: { _ in false }), newer)
        XCTAssertEqual(actions.clones, 2)
    }

    func testRenameColorInitialAndMissingIconAreUpdated() throws {
        let f = try Fixture(), actions = RuntimeActions()
        var p = try f.store.create(client: .claude, name: "工作")
        let source = try f.app(), runtimes = actions.store(root: f.paths.runtimes)
        let first = runtimes.application(for: p, official: source, isRunning: { _ in false })
        p.name = "个人"
        let renamed = runtimes.application(for: p, official: source, isRunning: { _ in false })
        XCTAssertEqual(renamed.lastPathComponent, "Claude 个人.app")
        XCTAssertFalse(f.fm.fileExists(atPath: first.path))
        XCTAssertEqual(actions.icons, 2)
        p.color = 2
        _ = runtimes.application(for: p, official: source, isRunning: { _ in false })
        XCTAssertEqual(actions.icons, 3)
        try f.fm.removeItem(at: renamed.appendingPathComponent("Icon\r"))
        _ = runtimes.application(for: p, official: source, isRunning: { _ in false })
        XCTAssertEqual(actions.icons, 4)
        XCTAssertEqual(actions.clones, 1)
    }

    func testRunningCloneIsNeverModifiedEvenWhenOldAndIconMissing() throws {
        let f = try Fixture(), actions = RuntimeActions()
        var p = try f.store.create(client: .claude, name: "工作")
        let oldSource = try f.app("v1", version: "1"), newSource = try f.app("v2", version: "2")
        let runtimes = actions.store(root: f.paths.runtimes)
        let old = runtimes.application(for: p, official: oldSource, isRunning: { _ in false })
        try f.fm.removeItem(at: old.appendingPathComponent("Icon\r"))
        let before = try tree(runtimes.directory(for: p.id))
        p.name = "改名"; p.color = 7
        XCTAssertEqual(runtimes.application(for: p, official: newSource, isRunning: { FileSafety.samePath($0, old) }).path, old.path)
        XCTAssertEqual(try tree(runtimes.directory(for: p.id)), before)
        XCTAssertEqual(actions.clones, 1)
        XCTAssertEqual(actions.icons, 1)
    }

    func testRunningProfileUsingOfficialDoesNotBuildCopy() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .claude, name: "工作"), source = try f.app()
        let app = actions.store(root: f.paths.runtimes).application(for: p, official: source, profileIsRunning: true, isRunning: { _ in false })
        XCTAssertEqual(app, source)
        XCTAssertEqual(actions.clones, 0)
    }

    func testCloneAndIconFailuresFallBackToOfficialWithoutPartialApp() throws {
        for failure in ["clone", "icon"] {
            let f = try Fixture(), actions = RuntimeActions()
            let p = try f.store.create(client: .claude, name: "工作"), source = try f.app()
            actions.failClone = failure == "clone"; actions.failIcon = failure == "icon"
            let runtimes = actions.store(root: f.paths.runtimes)
            XCTAssertEqual(runtimes.application(for: p, official: source, isRunning: { _ in false }), source)
            XCTAssertNil(runtimes.current(for: p.id))
            XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: runtimes.directory(for: p.id).path), [])
        }
    }

    func testFailedReplacementRestoresOldCopyAtOriginalLocation() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .claude, name: "工作")
        let v1 = try f.app("v1", version: "1"), v2 = try f.app("v2", version: "2")
        let runtimes = actions.store(root: f.paths.runtimes)
        let old = runtimes.application(for: p, official: v1, isRunning: { _ in false })
        let before = try tree(runtimes.directory(for: p.id))
        actions.failInstall = true
        XCTAssertEqual(runtimes.application(for: p, official: v2, isRunning: { _ in false }), old)
        XCTAssertEqual(try tree(runtimes.directory(for: p.id)), before)
    }

    func testCloneFailureDuringUpgradeKeepsOldCopy() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .claude, name: "工作")
        let v1 = try f.app("v1", version: "1"), v2 = try f.app("v2", version: "2")
        let runtimes = actions.store(root: f.paths.runtimes)
        let old = runtimes.application(for: p, official: v1, isRunning: { _ in false })
        let before = try tree(old)
        actions.failClone = true
        XCTAssertEqual(runtimes.application(for: p, official: v2, isRunning: { _ in false }), old)
        XCTAssertEqual(try tree(old), before)
    }

    func testFailedRenameReclonesAndKeepsNewerVersion() throws {
        let f = try Fixture(), actions = RuntimeActions()
        var p = try f.store.create(client: .claude, name: "工作")
        let oldSource = try f.app("v1", version: "1"), ahead = try f.app("v3", version: "3")
        let runtimes = actions.store(root: f.paths.runtimes)
        let previous = runtimes.application(for: p, official: ahead, isRunning: { _ in false })
        actions.failRename = true
        p.name = "个人"
        let renamed = runtimes.application(for: p, official: oldSource, isRunning: { _ in false })
        XCTAssertEqual(renamed.lastPathComponent, "Claude 个人.app")
        XCTAssertEqual(ClientLocator.info(renamed)?["CFBundleShortVersionString"] as? String, "3")
        XCTAssertFalse(f.fm.fileExists(atPath: previous.path))
        XCTAssertEqual(actions.clones, 2)
    }

    func testCleanupOnlyUnownedUUIDDirectoriesAndNeverRunningCopiesOrSymlinks() throws {
        let f = try Fixture(), actions = RuntimeActions(), store = f.store
        let p = try store.create(client: .claude, name: "保留")
        let source = try f.app(), runtimes = actions.store(root: f.paths.runtimes)
        let kept = runtimes.application(for: p, official: source, isRunning: { _ in false })
        let orphan = try f.directory("support/Runtimes.noindex/\(UUID().uuidString)")
        let other = try f.directory("support/Runtimes.noindex/not-a-uuid")
        let runningDir = try f.directory("support/Runtimes.noindex/\(UUID().uuidString)")
        let running = runningDir.appendingPathComponent("Client.app")
        try f.fm.copyItem(at: source, to: running)
        let external = try f.directory("external")
        let symlink = f.paths.runtimes.appendingPathComponent(UUID().uuidString)
        try f.fm.createSymbolicLink(at: symlink, withDestinationURL: external)
        try runtimes.cleanup(using: store, isRunning: { FileSafety.samePath($0, running) })
        XCTAssertFalse(f.fm.fileExists(atPath: orphan.path))
        for path in [kept, other, running, symlink, external] { XCTAssertTrue(f.fm.fileExists(atPath: path.path)) }
    }

    func testSystemProfileUsesOfficialAndRemovedImportRuntimeIsCleaned() throws {
        let f = try Fixture(), actions = RuntimeActions(), store = f.store
        let source = try f.app(), runtimes = actions.store(root: f.paths.runtimes)
        XCTAssertEqual(runtimes.application(for: .system(.claude), official: source, isRunning: { _ in false }), source)
        XCTAssertEqual(actions.clones, 0)
        let data = try f.directory("external")
        let imported = try store.importProfile(client: .claude, name: "导入", data: data)
        let copy = runtimes.application(for: imported, official: source, isRunning: { _ in false })
        XCTAssertNotEqual(copy, source)
        try store.removeLocked(imported, isRunning: { _ in false })
        try runtimes.cleanup(using: store, isRunning: { _ in false })
        XCTAssertFalse(f.fm.fileExists(atPath: copy.path))
        XCTAssertTrue(f.fm.fileExists(atPath: data.path))
    }

    func testNativeCloneOnTemporaryApp() throws {
        let f = try Fixture()
        let p = try f.store.create(client: .claude, name: "原生克隆"), source = try f.app()
        let runtimes = RuntimeStore(root: f.paths.runtimes, setIcon: { _, app in try Data().write(to: app.appendingPathComponent("Icon\r")) })
        let result = runtimes.application(for: p, official: source, isRunning: { _ in false })
        XCTAssertNotEqual(result, source)
        XCTAssertEqual(try tree(result.appendingPathComponent("Contents")), try tree(source.appendingPathComponent("Contents")))
    }

    func testMissingCatalogNeverAuthorizesCleanup() throws {
        let f = try Fixture()
        let orphan = try f.directory("support/Runtimes.noindex/\(UUID().uuidString)")
        let runtime = RuntimeStore(root: f.paths.runtimes)
        try runtime.cleanup(using: f.store, isRunning: { _ in false })
        XCTAssertTrue(f.fm.fileExists(atPath: orphan.path))
    }

    func testIconFailureOnExistingCopyPreservesTheCopyAndItsNewerVersion() throws {
        let f = try Fixture(), actions = RuntimeActions()
        var p = try f.store.create(client: .claude, name: "工作")
        let newer = try f.app("newer", version: "3"), older = try f.app("older", version: "2")
        let runtimes = actions.store(root: f.paths.runtimes)
        let copy = runtimes.application(for: p, official: newer, isRunning: { _ in false })
        let before = try tree(copy)
        actions.failIcon = true
        p.color = 6
        XCTAssertEqual(runtimes.application(for: p, official: older, isRunning: { _ in false }).path, copy.path)
        XCTAssertEqual(try tree(copy), before)
        XCTAssertEqual(ClientLocator.info(copy)?["CFBundleShortVersionString"] as? String, "3")
    }

    func testMarketingVersionIsComparedBeforeBuildNumber() throws {
        let f = try Fixture(), actions = RuntimeActions()
        let p = try f.store.create(client: .claude, name: "工作")
        let stable = try f.app("stable", version: "1.2"), patch = try f.app("patch", version: "1.2.1")
        var info = try XCTUnwrap(ClientLocator.info(stable))
        info["CFBundleVersion"] = "100"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: stable.appendingPathComponent("Contents/Info.plist"))
        let runtimes = actions.store(root: f.paths.runtimes)
        _ = runtimes.application(for: p, official: stable, isRunning: { _ in false })
        let updated = runtimes.application(for: p, official: patch, isRunning: { _ in false })
        XCTAssertEqual(ClientLocator.info(updated)?["CFBundleShortVersionString"] as? String, "1.2.1")
        XCTAssertEqual(actions.clones, 2)
        _ = runtimes.application(for: p, official: stable, isRunning: { _ in false })
        XCTAssertEqual(actions.clones, 2)
    }
}

extension RuntimeStoreTests {
    func testRuntimeAndLauncherUseTheSameBoundedFilenameForLongDisplayNames() throws {
        let f = try Fixture(), p = try f.store.create(client: .claude, name: String(repeating: "项目", count: 100) + "/:\n.")
        let runtime = RuntimeActions().store(root: f.paths.runtimes)
        let name = runtime.target(for: p).lastPathComponent
        XCTAssertEqual(name, LauncherStore.fileName("Claude " + p.name))
        XCTAssertLessThanOrEqual(name.utf8.count, 184)
        XCTAssertFalse(name.contains("\n")); XCTAssertFalse(name.contains(":"))
    }
}
