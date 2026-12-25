import Foundation
import XCTest
@testable import MultiRunCore

struct AccountsNoOpenFiles: OpenFilesInspecting {
    var users: (URL) throws -> [OpenFileProcess] = { _ in [] }
    func processes(using directory: URL) throws -> [OpenFileProcess] { try users(directory) }
}

final class AccountsShell {
    let fixture: Fixture
    let bin: URL
    let output: URL
    let environmentOutput: URL
    init(_ fixture: Fixture) throws {
        self.fixture = fixture; bin = try fixture.directory("bin")
        output = fixture.root.appendingPathComponent("arguments")
        environmentOutput = fixture.root.appendingPathComponent("environment")
    }
    @discardableResult
    func stub(_ name: String) throws -> URL {
        let url = bin.appendingPathComponent(name)
        let content = #"""
        #!/bin/sh
        printf '%s\0' "$#" "$@" >> "$ACCOUNTS_OUTPUT"
        printf '%s\0' "${CLAUDE_CONFIG_DIR-<unset>}" "${CODEX_HOME-<unset>}" "${CODEX_SQLITE_HOME-<unset>}" "${CODEX_ELECTRON_USER_DATA_PATH-<unset>}" "${OPENAI_API_KEY-<unset>}" "${ANTHROPIC_API_KEY-<unset>}" > "$ACCOUNTS_ENV"
        if [ "$1" = -g ]; then exit "${ACCOUNTS_LINK_STATUS:-0}"; fi
        exit 0
        """#
        try Data((content + "\n").utf8).write(to: url)
        try fixture.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    func run(_ code: String, extra: [String: String] = [:], includeSystemPath: Bool = true) throws -> [[String]] {
        try? fixture.fm.removeItem(at: output)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", includeSystemPath ? code : "PATH=" + SystemCommands.quote(bin.path) + "\n" + code]
        var env = ["HOME": fixture.root.path, "ZDOTDIR": fixture.root.path, "PATH": bin.path + (includeSystemPath ? ":/usr/bin:/bin" : ""),
                   "ACCOUNTS_OUTPUT": output.path, "ACCOUNTS_ENV": environmentOutput.path]
        env.merge(extra) { _, new in new }
        process.environment = env
        let pipe = Pipe(); process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let errors = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: errors, as: UTF8.self))
        guard fixture.fm.fileExists(atPath: output.path) else { return [] }
        var values = try strings(output)[...], result: [[String]] = []
        while let first = values.first, let count = Int(first) {
            values = values.dropFirst()
            result.append(Array(values.prefix(count))); values = values.dropFirst(count)
        }
        XCTAssertTrue(values.isEmpty)
        return result
    }
    func strings(_ file: URL) throws -> [String] {
        try Data(contentsOf: file).split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
    }
}
