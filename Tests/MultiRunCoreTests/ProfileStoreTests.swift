import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class ProfileStoreTests: XCTestCase {
    func testDefaultProfilesPersistRenameColorLaunchAndOrder() throws {
        let f = try Fixture(), store = f.store, system = Profile.system(.claude)
        XCTAssertEqual(try store.load(), ClientKind.allCases.map(Profile.system))
        let a = try store.create(client: .claude, name: "甲"), b = try store.create(client: .claude, name: "乙")
        try store.rename(system, to: "日常")
        try store.setColor(system, to: 5)
        try store.apply(ProfileChanges(opensAtLaunch: true), to: system)
        try store.move(system, to: .position(3))
        let profiles = try store.load().filter { $0.client == .claude }
        XCTAssertEqual(profiles.map(\.id), [a.id, b.id, system.id])
        XCTAssertEqual(profiles.last?.name, "日常")
        XCTAssertEqual(profiles.last?.color, 5)
        XCTAssertTrue(profiles.last?.opensAtLaunch == true)
        XCTAssertEqual(try ProfileSelector.match("claude/default", in: store.load()).name, "日常")
        XCTAssertThrowsError(try store.removeLocked(system, isRunning: { _ in false }))
        XCTAssertThrowsError(try store.deleteLocked(system, isRunning: { _ in false }, trash: f.trash))
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: f.paths.catalog)) as? [String: Any])
        XCTAssertNotNil(data["groups"])
        XCTAssertEqual((data["profiles"] as? [[String: Any]])?.count, 4)
    }

    func testOldListGetsDefaultsAtEachClientFrontAndMissingFieldsDecode() throws {
        let f = try Fixture(), store = f.store
        let a = try store.create(client: .claude, name: "甲"), b = try store.create(client: .codex, name: "乙")
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: f.paths.catalog)) as? [String: Any])
        value["profiles"] = try [a, b].map { profile -> [String: Any] in
            var row = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
            for field in ["opensAtLaunch", "launcherName", "group"] { row[field] = nil }
            return row
        }
        value["groups"] = nil
        try JSONSerialization.data(withJSONObject: value).write(to: f.paths.catalog)
        let loaded = try store.load()
        XCTAssertEqual(loaded.map(\.id), [Profile.system(.claude).id, a.id, Profile.system(.codex).id, b.id])
        XCTAssertFalse(loaded[1].opensAtLaunch)
        XCTAssertNil(loaded[1].launcherName)
        XCTAssertNil(loaded[1].group)
        XCTAssertEqual(try store.loadGroups(), [])
    }

    func testMovesStayInsideClientAndRejectInvalidPositions() throws {
        let f = try Fixture(), store = f.store
        let a = try store.create(client: .claude, name: "甲"), b = try store.create(client: .claude, name: "乙")
        let codex = try store.create(client: .codex, name: "另一段")
        let codexOrder = try store.load().filter { $0.client == .codex }
        try store.move(b, to: .up)
        XCTAssertEqual(try store.load().filter { $0.client == .claude }.map(\.id), [Profile.system(.claude).id, b.id, a.id])
        try store.move(b, to: .down)
        try store.move(a, to: .position(1))
        XCTAssertEqual(try store.load().filter { $0.client == .claude }.map(\.id), [a.id, Profile.system(.claude).id, b.id])
        XCTAssertEqual(try store.load().filter { $0.client == .codex }, codexOrder)
        XCTAssertThrowsError(try store.move(codex, to: .position(0)))
        XCTAssertThrowsError(try store.move(a, to: .position(4)))
        try store.move(codex, to: .position(4))
        XCTAssertEqual(try store.load().filter { $0.client == .codex }.map(\.id), [codex.id, Profile.system(.codex).id])
        for number in [1, 3, 6] {
            XCTAssertThrowsError(try store.move(codex, to: .position(number))) { error in
                XCTAssertTrue(error.localizedDescription.contains("4 到 5"))
            }
        }
    }

    func testDefaultColorCanBeReusedWhenItWasChanged() throws {
        let f = try Fixture(), store = f.store
        try store.setColor(.system(.claude), to: 4)
        XCTAssertEqual(try store.create(client: .claude, name: "甲").color, 0)
        XCTAssertEqual(try store.create(client: .claude, name: "乙").color, 1)
    }

    func testGroupsRoundTripAndValidateReferencesAndClientRestrictions() throws {
        let f = try Fixture(), store = f.store
        let claude = try store.create(client: .claude, name: "工作"), codex = try store.create(client: .codex, name: "工作")
        let group = ProfileGroup(client: .claude, name: "团队"), codexGroup = ProfileGroup(client: .codex, name: "团队")
        try store.withLoadedCatalog { try store.save(ProfileStore.Catalog(profiles: $0.profiles, groups: [group, codexGroup])) }
        try store.setGroup(claude, to: .group(group.id))
        try store.rename(claude, to: "改名后")
        XCTAssertEqual(try store.loadGroups(), [group, codexGroup])
        XCTAssertEqual(try store.load().first { $0.id == claude.id }?.group, .group(group.id))
        XCTAssertEqual(store.directories(for: try XCTUnwrap(store.load().first { $0.id == claude.id })).home, store.groupHome(client: .claude, id: group.id))
        XCTAssertThrowsError(try store.setGroup(codex, to: .group(group.id)))
        XCTAssertThrowsError(try store.setGroup(claude, to: .group(UUID())))
        XCTAssertThrowsError(try store.setGroup(.system(.claude), to: .defaultAccount))
        XCTAssertThrowsError(try store.withLoadedCatalog { try store.validateGroups([], profiles: $0.profiles) })
        let imported = try store.importProfile(client: .codex, name: "导入", data: f.directory("external-data"), home: f.directory("external-home"))
        XCTAssertThrowsError(try store.setGroup(imported, to: .group(codexGroup.id)))
        for groups in [[group, group], [ProfileGroup(client: .claude, name: "默认账号")], [ProfileGroup(client: .claude, name: " ")],
                       [group, ProfileGroup(client: .claude, name: "团队")]] {
            XCTAssertThrowsError(try store.withLoadedCatalog { try store.validateGroups(groups, profiles: $0.profiles) })
        }
        try store.setGroup(claude, to: .defaultAccount)
        XCTAssertEqual(try String(decoding: JSONEncoder().encode(GroupReference.defaultAccount), as: UTF8.self), "\"default\"")
        XCTAssertNil(store.directories(for: try XCTUnwrap(store.load().first { $0.id == claude.id })).home)
    }

    func testManagedRemoveWritesMetadataLeavesFilesAndRecoversIdentity() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        try store.setColor(p, to: 7)
        let data = try XCTUnwrap(store.directories(for: p).data)
        try Data("保留登录".utf8).write(to: data.appendingPathComponent("login"))
        let before = try tree(data)
        try store.removeLocked(p, isRunning: { _ in false })
        XCTAssertFalse(try store.load().contains { $0.id == p.id })
        let removed = store.managedRoot(for: p).appendingPathComponent("removed.json")
        XCTAssertTrue(f.fm.fileExists(atPath: removed.path))
        XCTAssertEqual(try tree(data), before)
        let candidate = try XCTUnwrap(store.recoverableProfiles(existing: store.load()).first)
        XCTAssertEqual(candidate.id, p.id)
        XCTAssertEqual(candidate.color, 7)
        let restored = try store.recover(candidate)
        XCTAssertEqual(restored.id, p.id)
        XCTAssertEqual(restored.origin, .managed)
        XCTAssertEqual(restored.name, "工作")
        XCTAssertFalse(f.fm.fileExists(atPath: removed.path))
        XCTAssertEqual(try tree(data), before)
    }

    func testRemoveChecksRunningOpenFilesAndLeavesGroupBeforeMetadata() throws {
        let f = try Fixture(), store = f.store, p = try store.create(client: .claude, name: "工作")
        let before = try tree(store.managedRoot(for: p))
        XCTAssertThrowsError(try store.removeLocked(p, isRunning: { _ in true }))
        store.directoryIsInUse = { _ in true }
        XCTAssertThrowsError(try store.removeLocked(p, isRunning: { _ in false }))
        XCTAssertEqual(try tree(store.managedRoot(for: p)), before)
        store.directoryIsInUse = { _ in false }
        try store.setGroup(p, to: .defaultAccount)
        XCTAssertThrowsError(try store.removeLocked(p, isRunning: { _ in false }))
        var left = false
        defer { store.leaveGroup = nil }
        store.leaveGroup = { current in
            XCTAssertEqual(current.group, .defaultAccount)
            XCTAssertFalse(f.fm.fileExists(atPath: store.managedRoot(for: current).appendingPathComponent("removed.json").path))
            left = true
        }
        try store.removeLocked(p, isRunning: { _ in false })
        XCTAssertTrue(left)
    }

    func testInjectedOccupancyCheckBlocksDestructiveOperationsInIsolation() throws {
        let f = try Fixture(), p = try f.store.create(client: .claude, name: "保留")
        var inspected: [URL] = []
        let store = ProfileStore(paths: f.paths, directoryIsInUse: { url in inspected.append(url); throw MultiRunError("合成终端正在使用") })
        for action in [{ try store.removeLocked(p, isRunning: { _ in false }) }, { _ = try store.deleteLocked(p, isRunning: { _ in false }, trash: f.trash) }] {
            XCTAssertThrowsError(try action()) { XCTAssertTrue($0.localizedDescription.contains("合成终端")) }
        }
        XCTAssertEqual(inspected.count, 2)
        XCTAssertTrue(f.fm.fileExists(atPath: store.managedRoot(for: p).path))
    }
    func testUnknownOccupancyUsesTheSameBackgroundTaskAdviceForRemoveAndDelete() throws {
        let f = try Fixture(), p = try f.store.create(client: .claude, name: "保留")
        let store = ProfileStore(paths: f.paths, directoryIsInUse: { _ in true })
        for action in [{ try store.removeLocked(p, isRunning: { _ in false }) }, { _ = try store.deleteLocked(p, isRunning: { _ in false }, trash: f.trash) }] {
            XCTAssertThrowsError(try action()) { error in
                XCTAssertEqual(error.localizedDescription, "目录正在被 其他程序使用。请关闭相关程序和终端后重试；如果刚退出客户端，它的后台任务可能还没结束，请稍等片刻再试。")
            }
        }
    }

    func testRecoveryAfterLostListNumbersNamesAndRejectsForgedOwner() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        try f.fm.removeItem(at: f.paths.catalog)
        XCTAssertEqual(store.recoverableProfiles(existing: try store.load()).map(\.id), [p.id])
        let fallback = try store.recover(p)
        XCTAssertEqual(fallback.name, p.folder)
        try store.removeLocked(fallback, isRunning: { _ in false })
        _ = try store.create(client: .claude, name: fallback.name)
        XCTAssertEqual(try store.recover(p).name, fallback.name + " 2")
        try store.removeLocked(p, isRunning: { _ in false })
        try Data("{}".utf8).write(to: store.managedRoot(for: p).appendingPathComponent("owner.json"))
        XCTAssertTrue(store.recoverableProfiles(existing: try store.load()).isEmpty)
    }

    func testPrivatePermissionsAndFixedPaths() throws {
        let f = try Fixture(), store = f.store
        let profile = try store.create(client: .codex, name: "工作")
        let root = store.managedRoot(for: profile)
        for path in [f.paths.support, f.paths.profiles, root, root.appendingPathComponent("data"), root.appendingPathComponent("home")] {
            XCTAssertEqual(try f.fm.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int, 0o700)
        }
        for path in [f.paths.catalog, root.appendingPathComponent("owner.json")] {
            XCTAssertEqual(try f.fm.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertEqual(profile.folder, "codex-\(profile.id.uuidString.prefix(8).lowercased())")
        XCTAssertNil(profile.importedData)
        XCTAssertEqual(try store.load().filter { $0.origin != .system }, [profile])
        XCTAssertTrue(try String(contentsOf: f.paths.catalog, encoding: .utf8).contains("00000000-0000-0000"))
    }

    func testCodexHomeExactly60BytesAnd61BytesRejected() throws {
        for limit in [60, 61] {
            let f = try Fixture()
            let suffix = "/codex-12345678/home".utf8.count
            let component = String(repeating: "a", count: limit - suffix - f.root.path.utf8.count - 1)
            let paths = MultiRunPaths(support: f.paths.support, profiles: f.root.appendingPathComponent(component), userHome: f.paths.userHome)
            let store = ProfileStore(paths: paths, makeID: { UUID(uuidString: "12345678-1234-1234-1234-123456789abc")! })
            if limit == 60 {
                let p = try store.create(client: .codex, name: "边界")
                XCTAssertEqual(FileSafety.realPath(store.directories(for: p).home!).utf8.count, 60)
            } else { XCTAssertThrowsError(try store.create(client: .codex, name: "太长")) }
        }
    }

    func testCodexCountsRealPathAndUTF8Bytes() throws {
        let f = try Fixture()
        let real = try f.directory(String(repeating: "中", count: 20))
        let alias = f.root.appendingPathComponent("alias")
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: real)
        let store = ProfileStore(paths: MultiRunPaths(support: f.paths.support, profiles: alias.appendingPathComponent("p"), userHome: f.paths.userHome))
        XCTAssertThrowsError(try store.create(client: .codex, name: "拒绝"))
        let claude = try store.create(client: .claude, name: "不受限")
        XCTAssertGreaterThan(FileSafety.realPath(store.directories(for: claude).home!).utf8.count, 60)
    }

    func testExistingDirectoryGetsNewIDWithoutAdoption() throws {
        let f = try Fixture()
        let first = UUID(), second = UUID()
        let existing = try f.directory("profiles/\(Profile.folderName(client: .claude, id: first))")
        let sentinel = existing.appendingPathComponent("keep")
        try Data("原数据".utf8).write(to: sentinel)
        var ids = [first, second]
        let store = ProfileStore(paths: f.paths, makeID: { ids.removeFirst() })
        let profile = try store.create(client: .claude, name: "工作")
        XCTAssertEqual(profile.id, second)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("原数据".utf8))
        XCTAssertFalse(f.fm.fileExists(atPath: existing.appendingPathComponent("owner.json").path))
    }

    func testExistingSymlinkAndReservedIDAreSkipped() throws {
        let f = try Fixture()
        let reserved = Profile.system(.claude).id, occupied = UUID(), wanted = UUID()
        let outside = try f.directory("external")
        _ = try f.directory("profiles")
        let alias = f.paths.profiles.appendingPathComponent(Profile.folderName(client: .claude, id: occupied))
        try f.fm.createSymbolicLink(at: alias, withDestinationURL: outside)
        var ids = [reserved, occupied, wanted]
        let store = ProfileStore(paths: f.paths, makeID: { ids.removeFirst() })
        XCTAssertEqual(try store.create(client: .claude, name: "工作").id, wanted)
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: outside.path), [])
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: alias.path), outside.path)
    }

    func testTrashFailureKeepsCatalogAndDirectoryUnchanged() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        let catalog = try Data(contentsOf: f.paths.catalog), before = try tree(store.managedRoot(for: p))
        XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in false }, trash: { _ in throw MultiRunError("模拟废纸篓失败") }))
        XCTAssertEqual(try Data(contentsOf: f.paths.catalog), catalog)
        XCTAssertEqual(try tree(store.managedRoot(for: p)), before)
    }

    func testSupportRootAndLockFileSymlinksAreRejected() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        let lock = f.paths.support.appendingPathComponent("profiles.lock")
        try f.fm.removeItem(at: lock)
        let external = f.root.appendingPathComponent("external-lock")
        try Data("保留".utf8).write(to: external)
        try f.fm.createSymbolicLink(at: lock, withDestinationURL: external)
        XCTAssertThrowsError(try store.load())
        XCTAssertEqual(try Data(contentsOf: external), Data("保留".utf8))
        try f.fm.removeItem(at: lock)
        let moved = f.root.appendingPathComponent("moved-support")
        try f.fm.moveItem(at: f.paths.support, to: moved)
        try f.fm.createSymbolicLink(at: f.paths.support, withDestinationURL: moved)
        XCTAssertThrowsError(try store.validateForLaunch(p))
        XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in false }, trash: f.trash))
    }

    func testAlternatingStoresRereadCatalog() throws {
        let f = try Fixture(), a = f.store, b = f.store
        let first = try a.create(client: .claude, name: "一")
        let second = try b.create(client: .claude, name: "二")
        try a.rename(first, to: "新的名称")
        try b.setColor(second, to: 5)
        try b.setColor(first, to: 6)
        let loaded = try a.load()
        XCTAssertEqual(loaded.count, 4)
        XCTAssertEqual(loaded.first { $0.id == first.id }?.name, "新的名称")
        XCTAssertEqual(loaded.first { $0.id == first.id }?.color, 6)
        XCTAssertEqual(loaded.first { $0.id == second.id }?.color, 5)
    }

    func testEmptyDuplicateNamesAndPalette() throws {
        let f = try Fixture(), store = f.store
        XCTAssertThrowsError(try store.create(client: .claude, name: " \n "))
        let p = try store.create(client: .claude, name: " Work ")
        XCTAssertEqual(p.name, "Work")
        XCTAssertThrowsError(try store.create(client: .claude, name: "work"))
        XCTAssertThrowsError(try store.rename(p, to: ""))
        XCTAssertThrowsError(try store.create(client: .claude, name: "默认"))
        XCTAssertThrowsError(try store.create(client: .claude, name: "default"))
        let other = try store.create(client: .claude, name: "第二个")
        XCTAssertEqual(p.color, 1)
        XCTAssertEqual(other.color, 2)
        XCTAssertThrowsError(try store.rename(p, to: other.name))
        XCTAssertThrowsError(try store.setColor(p, to: 8))
        XCTAssertEqual(try store.create(client: .codex, name: "work").color, 1)
        let before = store.directories(for: p)
        try store.rename(p, to: "重命名")
        XCTAssertEqual(before, store.directories(for: try XCTUnwrap(store.load().first { $0.id == p.id })))
    }

    func testUnreadableCatalogBlocksEveryMutationAndCleanup() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "保留")
        let external = try f.directory("external")
        let imported = try store.importProfile(client: .claude, name: "导入", data: external)
        let orphan = try f.directory("support/Runtimes.noindex/\(UUID().uuidString)")
        let invalid = Data("损坏列表\u{0}不要覆盖".utf8)
        try invalid.write(to: f.paths.catalog)
        try f.fm.removeItem(at: f.paths.support.appendingPathComponent("profiles.lock"))
        let entireTree = try tree(f.root)
        let before = try tree(store.managedRoot(for: p))
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.create(client: .claude, name: "新"))
        XCTAssertThrowsError(try store.importProfile(client: .codex, name: "导入", data: external))
        XCTAssertThrowsError(try store.rename(p, to: "新名称"))
        XCTAssertThrowsError(try store.setColor(p, to: 2))
        XCTAssertThrowsError(try store.removeLocked(imported, isRunning: { _ in false }))
        XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in false }, trash: { _ in XCTFail("不应移走目录"); return external }))
        XCTAssertThrowsError(try RuntimeStore(root: f.paths.runtimes).cleanup(using: store, isRunning: { _ in false }))
        XCTAssertEqual(try Data(contentsOf: f.paths.catalog), invalid)
        XCTAssertEqual(try tree(store.managedRoot(for: p)), before)
        XCTAssertTrue(f.fm.fileExists(atPath: orphan.path))
        XCTAssertEqual(try tree(f.root), entireTree)
    }

    func testNoReadPermissionAndCatalogSymlinkAreNotEmptyCatalogs() throws {
        let f = try Fixture(), store = f.store
        _ = try store.create(client: .claude, name: "已有")
        let original = try Data(contentsOf: f.paths.catalog)
        try f.fm.setAttributes([.posixPermissions: 0], ofItemAtPath: f.paths.catalog.path)
        XCTAssertThrowsError(try store.create(client: .claude, name: "禁止"))
        try f.fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.paths.catalog.path)
        XCTAssertEqual(try Data(contentsOf: f.paths.catalog), original)
        let outside = f.root.appendingPathComponent("catalog-backup")
        try f.fm.moveItem(at: f.paths.catalog, to: outside)
        try f.fm.createSymbolicLink(at: f.paths.catalog, withDestinationURL: outside)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.create(client: .claude, name: "禁止"))
        XCTAssertEqual(try Data(contentsOf: outside), original)
    }

    func testUnknownCatalogVersionAndUnsafeMetadataAreRejected() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        let original = try Data(contentsOf: f.paths.catalog)
        for replacement in [String(decoding: original, as: UTF8.self).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 99"),
                            String(decoding: original, as: UTF8.self).replacingOccurrences(of: p.folder!, with: "../other")] {
            let bytes = Data(replacement.utf8)
            try bytes.write(to: f.paths.catalog)
            XCTAssertThrowsError(try store.create(client: .claude, name: "不能覆盖"))
            XCTAssertEqual(try Data(contentsOf: f.paths.catalog), bytes)
        }
    }

    func testEveryOwnedDirectorySymlinkRejectsLaunchAndDelete() throws {
        for component in ["root", "profile", "data", "home"] {
            let f = try Fixture(), store = f.store
            let p = try store.create(client: .claude, name: "工作")
            let profileRoot = store.managedRoot(for: p)
            let target = component == "root" ? f.paths.profiles : component == "profile" ? profileRoot : profileRoot.appendingPathComponent(component)
            let backup = f.root.appendingPathComponent("backup")
            try f.fm.moveItem(at: target, to: backup)
            try f.fm.createSymbolicLink(at: target, withDestinationURL: backup)
            let before = try tree(backup)
            XCTAssertThrowsError(try store.validateForLaunch(p), component)
            XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in false }, trash: f.trash), component)
            XCTAssertEqual(try tree(backup), before, component)
            XCTAssertEqual(try store.load().filter { $0.origin != .system }, [p])
        }
    }

    func testMissingSymlinkMalformedAndMismatchedOwnerRejectLaunchAndDelete() throws {
        for scenario in ["missing", "symlink", "malformed", "id", "client", "application", "directory"] {
            let f = try Fixture(), store = f.store
            let p = try store.create(client: .claude, name: "工作")
            let file = store.managedRoot(for: p).appendingPathComponent("owner.json")
            let original = try Data(contentsOf: file)
            try f.fm.removeItem(at: file)
            switch scenario {
            case "symlink":
                let backup = f.root.appendingPathComponent("owner-backup")
                try original.write(to: backup)
                try f.fm.createSymbolicLink(at: file, withDestinationURL: backup)
            case "malformed": try Data("{}".utf8).write(to: file)
            case "directory": try f.fm.createDirectory(at: file, withIntermediateDirectories: false)
            case "id", "client", "application":
                var value = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
                value[scenario == "id" ? "profileID" : scenario] = scenario == "id" ? UUID().uuidString : "other"
                try JSONSerialization.data(withJSONObject: value).write(to: file)
            default: break
            }
            let before = try tree(store.managedRoot(for: p))
            XCTAssertThrowsError(try store.validateForLaunch(p), scenario)
            XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in false }, trash: f.trash), scenario)
            XCTAssertEqual(try tree(store.managedRoot(for: p)), before)
        }
    }

    func testRunningAndSingletonLocksPreserveDirectory() throws {
        for scenario in ["running", "singleton", "malformedSingleton"] {
            let f = try Fixture(), store = f.store
            let p = try store.create(client: .claude, name: "工作")
            if scenario == "singleton" || scenario == "malformedSingleton" {
                let target = scenario == "singleton" ? "host-\(getpid())" : "unknown"
                try f.fm.createSymbolicLink(atPath: store.directories(for: p).data!.appendingPathComponent("SingletonLock").path, withDestinationPath: target)
            }
            let before = try tree(store.managedRoot(for: p))
            XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in scenario == "running" }, trash: f.trash), scenario)
            XCTAssertEqual(try tree(store.managedRoot(for: p)), before)
            XCTAssertEqual(try store.load().filter { $0.origin != .system }, [p])
        }
    }

    func testDeleteMovesToInjectedTrashAndStaleSingletonIsAllowed() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        try f.fm.createSymbolicLink(atPath: store.directories(for: p).data!.appendingPathComponent("SingletonLock").path, withDestinationPath: "host-2147483647")
        var moved: URL?
        _ = try store.deleteLocked(p, isRunning: { _ in false }, trash: { moved = try f.trash($0); return moved! })
        XCTAssertTrue(f.fm.fileExists(atPath: try XCTUnwrap(moved).path))
        XCTAssertFalse(f.fm.fileExists(atPath: store.managedRoot(for: p).path))
        XCTAssertTrue(try store.load().allSatisfy { $0.origin == .system })
    }

    func testSaveFailureMovesDirectoryBack() throws {
        let f = try Fixture(), original = f.store
        let p = try original.create(client: .claude, name: "工作")
        let catalog = try Data(contentsOf: f.paths.catalog)
        let before = try tree(original.managedRoot(for: p))
        let failing = ProfileStore(paths: f.paths, writeCatalog: { _, _ in throw MultiRunError("磁盘已满") }, directoryIsInUse: { _ in false })
        XCTAssertThrowsError(try failing.deleteLocked(p, isRunning: { _ in false }, trash: f.trash))
        XCTAssertEqual(try tree(original.managedRoot(for: p)), before)
        XCTAssertEqual(try Data(contentsOf: f.paths.catalog), catalog)
        XCTAssertEqual(try original.load().filter { $0.origin != .system }, [p])
    }

    func testFailedCreationRollsBackOnlyItsOwnDirectory() throws {
        let f = try Fixture()
        let store = ProfileStore(paths: f.paths, writeCatalog: { _, _ in throw MultiRunError("模拟失败") })
        XCTAssertThrowsError(try store.create(client: .claude, name: "失败"))
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: f.paths.profiles.path), [])
    }

    func testImportedRemovalNeverChangesExternalDataAndManagedCanBeRecovered() throws {
        let f = try Fixture(), store = f.store
        let data = try f.directory("external/data"), home = try f.directory("external/home")
        try Data("登录凭证".utf8).write(to: data.appendingPathComponent("auth"))
        let before = try tree(data.deletingLastPathComponent())
        let p = try store.importProfile(client: .codex, name: "导入", data: data, home: home)
        XCTAssertThrowsError(try store.deleteLocked(p, isRunning: { _ in false }, trash: f.trash))
        XCTAssertThrowsError(try store.importProfile(client: .codex, name: "重复", data: data, home: home))
        try store.rename(p, to: "改名")
        try store.setColor(p, to: 2)
        try store.removeLocked(p, isRunning: { _ in false })
        XCTAssertEqual(try tree(data.deletingLastPathComponent()), before)
        let managed = try store.create(client: .claude, name: "自建")
        try store.removeLocked(managed, isRunning: { _ in false })
        XCTAssertEqual(store.recoverableProfiles(existing: try store.load()).map(\.id), [managed.id])
        XCTAssertThrowsError(try store.deleteLocked(.system(.claude), isRunning: { _ in false }, trash: f.trash))
    }

    func testMissingManagedDirectoryRemovesOnlyCatalogEntry() throws {
        let f = try Fixture(), store = f.store
        let p = try store.create(client: .claude, name: "工作")
        try f.fm.removeItem(at: store.managedRoot(for: p))
        _ = try store.deleteLocked(p, isRunning: { _ in false }, trash: { _ in XCTFail("没有目录就不应移入废纸篓"); return f.root })
        XCTAssertTrue(try store.load().allSatisfy { $0.origin == .system })
    }

    func testManagerAndProfileLocksExcludeOtherStores() throws {
        let f = try Fixture(), a = f.store, b = f.store
        let p = try a.create(client: .claude, name: "工作")
        let manager = try a.acquireManagerLock(), profile = try a.acquireProfileLock(p.id)
        XCTAssertThrowsError(try b.acquireManagerLock())
        XCTAssertThrowsError(try b.acquireProfileLock(p.id))
        withExtendedLifetime((manager, profile)) {}
    }

    func testUnreadableCatalogStillAllowsManagerLockAndReadableErrorPanel() throws {
        let f = try Fixture(), store = f.store
        _ = try store.create(client: .claude, name: "保留")
        let bytes = Data("损坏列表".utf8)
        try bytes.write(to: f.paths.catalog)
        let lock = try store.acquireManagerLock()
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.acquireManagerLock()) { XCTAssertTrue($0 is FileLockFailure) }
        XCTAssertEqual(try Data(contentsOf: f.paths.catalog), bytes)
        withExtendedLifetime(lock) {}
    }

    func testOwnedDirectoriesCannotBeImportedAndRecoveryRejectsUsedData() throws {
        let f = try Fixture(), store = f.store, p = try store.create(client: .claude, name: "找回")
        try store.removeLocked(p, isRunning: { _ in false })
        let data = store.ownDirectories(for: p).data!
        XCTAssertThrowsError(try store.importProfile(client: .claude, name: "错误导入", data: data))
        let external = try f.directory("external")
        let imported = try store.importProfile(client: .claude, name: "引用", data: external)
        try f.fm.removeItem(at: external); try f.fm.createSymbolicLink(at: external, withDestinationURL: data)
        XCTAssertTrue(store.recoverableProfiles(existing: try store.load()).isEmpty)
        XCTAssertThrowsError(try store.recover(p))
        XCTAssertTrue(try store.load().contains { $0.id == imported.id })
    }
}

extension ProfileStoreTests {
    func testLauncherNamesRejectOfficialNamesWithOrWithoutAppExtensionAndAfterCleaning() throws {
        let f = try Fixture(), store = f.store, p = try store.create(client: .claude, name: "工作")
        for name in ["Claude", "cLaUdE.app", "ChatGPT", "ChatGPT.app", "Codex", "Codex.app", "Clau\nde."] {
            XCTAssertThrowsError(try store.apply(ProfileChanges(launcherName: .some(name)), to: p), name)
        }
        try store.apply(ProfileChanges(launcherName: .some("我的 Codex")), to: p)
        XCTAssertEqual(try store.load().first { $0.id == p.id }?.launcherName, "我的 Codex")
    }
}
