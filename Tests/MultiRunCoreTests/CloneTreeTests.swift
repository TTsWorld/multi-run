import Darwin
import XCTest
@testable import MultiRunCore

final class CloneTreeTests: XCTestCase {
    func testCopiesPermissionsTimesAndOriginalLinksWithoutFollowingThem() throws {
        let f = try Fixture(), source = try f.directory("source"), nested = try f.directory("source/nested")
        let file = nested.appendingPathComponent("file")
        try Data("原始内容".utf8).write(to: file)
        try f.fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        try f.fm.createSymbolicLink(atPath: nested.appendingPathComponent("relative").path, withDestinationPath: "file")
        try f.fm.createSymbolicLink(atPath: nested.appendingPathComponent("dangling").path, withDestinationPath: "missing")
        try f.fm.createSymbolicLink(atPath: nested.appendingPathComponent("cycle").path, withDestinationPath: ".")
        let time = Date(timeIntervalSince1970: 1_600_000_001)
        for url in [file, nested, source] { try f.fm.setAttributes([.modificationDate: time], ofItemAtPath: url.path) }
        let target = f.root.appendingPathComponent("target")
        try CloneTree().copy(from: source, to: target)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("nested/file")), try Data(contentsOf: file))
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("nested/relative").path), target.path + "/nested/file")
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("nested/dangling").path), target.path + "/nested/missing")
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("nested/cycle").path), target.path + "/nested")
        for suffix in ["", "nested", "nested/file"] {
            let a = try XCTUnwrap(FileSafety.info(source.appendingPathComponent(suffix)))
            let b = try XCTUnwrap(FileSafety.info(target.appendingPathComponent(suffix)))
            XCTAssertEqual(a.st_mode & 0o7777, b.st_mode & 0o7777)
            XCTAssertEqual(a.st_mtimespec.tv_sec, b.st_mtimespec.tv_sec)
            XCTAssertEqual(a.st_mtimespec.tv_nsec, b.st_mtimespec.tv_nsec)
        }
        try Data("新内容".utf8).write(to: target.appendingPathComponent("nested/file"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "原始内容")
    }

    func testFallbackSelectionAndSpecialFiles() throws {
        let f = try Fixture(), source = try f.directory("source"), nested = try f.directory("source/keep")
        for name in ["value", "excluded", "SingletonCookie"] { try Data(name.utf8).write(to: nested.appendingPathComponent(name)) }
        try Data().write(to: source.appendingPathComponent("other"))
        XCTAssertEqual(mkfifo(nested.appendingPathComponent("pipe").path, 0o600), 0)
        try Data("合成 socket".utf8).write(to: nested.appendingPathComponent("socket"))
        var cloned: [String] = []
        let copier = CloneTree(clone: { source, _ in cloned.append(source.lastPathComponent); return false }, fileInfo: { url in
            guard var info = FileSafety.info(url) else { return nil }
            if url.lastPathComponent == "socket" { info.st_mode = S_IFSOCK | 0o600 }
            return info
        })
        let target = f.root.appendingPathComponent("copy")
        try copier.copy(from: source, to: target, includingTopLevel: ["keep"], excludingNames: ["excluded"])
        XCTAssertEqual(Set(try f.fm.contentsOfDirectory(atPath: target.path)), ["keep"])
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: target.appendingPathComponent("keep").path), ["value"])
        XCTAssertEqual(cloned, ["value"])
        XCTAssertThrowsError(try copier.copy(from: source, to: target))
    }

    func testRewriteOnlyFullPrefixInNamedRealFiles() throws {
        let f = try Fixture(), root = try f.directory("copy"), old = f.root.appendingPathComponent("old"), new = f.root.appendingPathComponent("new")
        let text = old.path + "/one " + old.path + "-other/two " + old.path + " " + old.path + "/three"
        let file = root.appendingPathComponent("settings.json")
        try Data(text.utf8).write(to: file)
        try f.fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let external = f.root.appendingPathComponent("external")
        try Data(text.utf8).write(to: external)
        try f.fm.createSymbolicLink(atPath: root.appendingPathComponent("linked").path, withDestinationPath: external.path)
        XCTAssertEqual(try PathRewriter.rewrite(in: root, files: ["settings.json", "linked", "missing"], from: old, to: new), 1)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), new.path + "/one " + old.path + "-other/two " + old.path + " " + new.path + "/three")
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), text)
        XCTAssertEqual(FileSafety.info(file)!.st_mode & 0o777, 0o640)
        XCTAssertThrowsError(try PathRewriter.rewrite(in: root, files: ["../external"], from: old, to: new))
    }

    func testOutermostLinksCopyContentsAndNestedExternalLinksRemainUnchanged() throws {
        let f = try Fixture(), source = try f.directory("source"), external = try f.directory("repository"), nested = try f.directory("source/nested")
        let file = external.appendingPathComponent("instructions.md")
        try Data("原始指令".utf8).write(to: file)
        try f.fm.createSymbolicLink(atPath: source.appendingPathComponent("AGENTS.md").path, withDestinationPath: file.path)
        try f.fm.createSymbolicLink(atPath: nested.appendingPathComponent("external").path, withDestinationPath: file.path)
        try f.fm.createSymbolicLink(atPath: nested.appendingPathComponent("internal").path, withDestinationPath: source.appendingPathComponent("AGENTS.md").path)
        let target = f.root.appendingPathComponent("copy")
        try CloneTree().copy(from: source, to: target)
        XCTAssertEqual(FileSafety.info(target.appendingPathComponent("AGENTS.md"))!.st_mode & S_IFMT, S_IFREG)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("nested/external").path), file.path)
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("nested/internal").path), target.appendingPathComponent("AGENTS.md").path)
        try Data("副本指令".utf8).write(to: target.appendingPathComponent("AGENTS.md"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "原始指令")
    }

    func testOutermostDanglingSharedLinksAreSkippedAndOtherLinksPreserved() throws {
        let f = try Fixture(), home = try f.directory("source"), target = f.root.appendingPathComponent("copy")
        for name in ["config.toml", "AGENTS.md", "AGENTS.override.md", "rules", "prompts", "other"] { try f.fm.createSymbolicLink(atPath: home.appendingPathComponent(name).path, withDestinationPath: "missing") }
        try CloneTree().copy(from: home, to: target)
        for name in ["config.toml", "AGENTS.md", "AGENTS.override.md", "rules", "prompts"] { XCTAssertFalse(try FileSafety.exists(target.appendingPathComponent(name))) }
        XCTAssertEqual(try f.fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("other").path), "missing")
    }
}
