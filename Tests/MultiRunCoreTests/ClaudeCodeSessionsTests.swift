import XCTest
@testable import MultiRunCore

final class ClaudeCodeSessionsTests: XCTestCase {
    func testOnlyMatchingExecutablesAreCheckedAndWarningsClearAfterCorrection() throws {
        let f = try Fixture(), data = try f.directory("data"), wanted = try f.directory("home"), defaults = try f.directory("user/.claude")
        let suffix = "/claude-code/1/hash/claude.app/Contents/MacOS/claude"
        var seen: [Int32] = [], scans = 0, corrected = false
        let scanner = ClaudeCodeSessions(processes: {
            scans += 1
            return [.init(pid: 1, executable: URL(fileURLWithPath: data.path + suffix)),
                    .init(pid: 2, executable: URL(fileURLWithPath: data.path + suffix)),
                    .init(pid: 3, executable: URL(fileURLWithPath: data.path + "-other" + suffix)),
                    .init(pid: 4, executable: data.appendingPathComponent("claude-code/other"))]
        }, environment: { pid in
            seen.append(pid)
            if pid == 2 { return nil }
            return .init(configDirectory: corrected ? wanted.path : nil)
        })
        let account = ClaudeCodeAccount(id: "work", name: "工作", data: data, expectedHome: wanted), start = Date(timeIntervalSince1970: 100)
        let issues = scanner.check([account], defaultHome: defaults, now: start)
        XCTAssertEqual(issues.count, 1); XCTAssertEqual(issues.first?.pids, [1])
        XCTAssertTrue(issues.first!.message.contains("CLAUDE_CONFIG_DIR=" + wanted.path))
        XCTAssertEqual(seen, [1, 2])
        corrected = true
        XCTAssertEqual(scanner.check([account], defaultHome: defaults, now: start.addingTimeInterval(59)), issues)
        XCTAssertEqual(scans, 1)
        XCTAssertEqual(scanner.check([account], defaultHome: defaults, now: start.addingTimeInterval(60)), [])
        XCTAssertEqual(scans, 2)
        XCTAssertEqual(scanner.check([], defaultHome: defaults, now: start.addingTimeInterval(61)), [])
    }

    func testDefaultGroupMissingVariableAndSymlinkAreEquivalent() throws {
        let f = try Fixture(), data = try f.directory("data"), defaults = try f.directory("user/.claude")
        let alias = f.root.appendingPathComponent("alias")
        try f.fm.createSymbolicLink(atPath: alias.path, withDestinationPath: defaults.path)
        let scanner = ClaudeCodeSessions(processes: {
            (1...3).map { .init(pid: Int32($0), executable: data.appendingPathComponent("claude-code/claude.app/Contents/MacOS/claude")) }
        }, environment: { .init(configDirectory: $0 == 1 ? nil : $0 == 2 ? alias.path : "~/.claude/") })
        XCTAssertEqual(scanner.check([.init(id: "default-group", name: "工作", data: data, expectedHome: nil)], defaultHome: defaults), [])
    }

    func testEnvironmentParserReturnsOnlyAllowedVariableAndRejectsTruncation() {
        var argc: Int32 = 2
        var data = withUnsafeBytes(of: &argc) { Data($0) }
        data.append(Data("/bin/claude\0\0claude\0--argument\0API_KEY=绝不能返回\0CLAUDE_CONFIG_DIR=/tmp/账号=a\0OTHER=value\0\0".utf8))
        XCTAssertEqual(ClaudeCodeSessions.parseEnvironment(data), .init(configDirectory: "/tmp/账号=a"))
        XCTAssertNil(ClaudeCodeSessions.parseEnvironment(Data(data.dropLast(4))))
        XCTAssertNil(ClaudeCodeSessions.parseEnvironment(Data([255, 255, 255, 255, 0])))
        var none = withUnsafeBytes(of: &argc) { Data($0) }
        none.append(Data("exe\0\0claude\0arg\0KEY=synthetic\0\0".utf8))
        XCTAssertEqual(ClaudeCodeSessions.parseEnvironment(none), .init(configDirectory: nil))
    }
}
