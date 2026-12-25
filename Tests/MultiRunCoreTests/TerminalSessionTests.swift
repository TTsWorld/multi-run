import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore
@testable import multirun

@MainActor
final class TerminalSessionTests: XCTestCase {
    func testAccountVariableListIsSharedByTerminalScriptAndAlias() throws {
        let f = try Fixture(), p = try f.store.create(client: .codex, name: "带'和$空格")
        let directories = f.store.directories(for: p)
        let script = try TerminalSession.script(profile: p, directories: directories)
        let unset = try XCTUnwrap(script.split(separator: "\n").first { $0.hasPrefix("unset ") })
        let required: Set<String> = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                                     "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY", "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH",
                                     "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_API_KEY", "OPENAI_BASE_URL"]
        XCTAssertEqual(Set(unset.split(separator: " ").dropFirst().map(String.init)), required)
        let alias = try ShellAlias.terminal(profile: p, directories: directories)
        let assignment = try XCTUnwrap(ImportScanner.words(alias)?.last)
        let body = String(assignment.dropFirst((ShellAlias.name(client: p.client, displayName: p.name, desktop: false) + "=").count))
        let words = try XCTUnwrap(ImportScanner.words(body))
        for key in required { XCTAssertTrue(words.contains(key), key) }
        XCTAssertEqual(words.first, "/usr/bin/env")
        XCTAssertTrue(words.contains("CODEX_HOME=" + directories.home!.path))
        XCTAssertEqual(words.last, "codex")
        let defaultAlias = try ShellAlias.terminal(profile: .system(.codex), directories: ProfileDirectories(data: nil, home: nil))
        XCTAssertFalse(defaultAlias.contains("-u"))
    }

    func testCodexFallsBackToOfficialEmbeddedCLIAndScriptDoesNotStartLoginShell() throws {
        let f = try Fixture(), app = try f.app(bundle: ClientSpec(.codex).bundleIdentifier)
        let directory = app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS")
        try f.fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("codex")
        try Data("占位，不执行".utf8).write(to: executable)
        try f.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        XCTAssertEqual(try TerminalSession.executable(client: .codex, environment: ["PATH": f.root.path], application: app), executable)
        let p = try f.store.create(client: .codex, name: "工作")
        let script = try TerminalSession.script(profile: p, directories: f.store.directories(for: p), application: app)
        XCTAssertTrue(script.contains(SystemCommands.quote(executable.path)))
        XCTAssertTrue(script.contains("要继续使用这个账号，请从 Multi-run 重新打开"))
        XCTAssertFalse(script.contains("exec zsh"))
        XCTAssertTrue(script.contains("exit \"$client_status\""))
    }

    func testTerminalClearsExactlyAccountVariablesOnlyForNonDefaultProfiles() throws {
        let f = try Fixture()
        let expected: Set<String> = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                                     "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH", "OPENAI_API_KEY", "OPENAI_BASE_URL"]
        for client in ClientKind.allCases {
            let system = try TerminalSession.script(profile: .system(client), directories: ProfileDirectories(data: nil, home: nil))
            XCTAssertFalse(system.contains("unset "))
            for origin in [Profile.Origin.managed, .imported] {
                let profile = Profile(client: client, origin: origin, name: "终端")
                let script = try TerminalSession.script(profile: profile, directories: ProfileDirectories(data: f.root, home: f.root))
                let unset = script.split(separator: "\n").filter { $0.hasPrefix("unset ") }.flatMap { $0.split(separator: " ").dropFirst().map(String.init) }
                XCTAssertEqual(Set(unset), expected)
            }
        }
    }

    func testTerminalDoesNotEnterAnotherLoginShell() throws {
        for client in ClientKind.allCases {
            let script = try TerminalSession.script(profile: .system(client), directories: ProfileDirectories(data: nil, home: nil))
            XCTAssertFalse(script.contains("exec "))
            XCTAssertTrue(script.contains("要继续使用这个账号，请从 Multi-run 重新打开"))
            XCTAssertTrue(script.contains("exit "))
        }
    }

    func testTerminalQuotesPathsAndWritesPrivateExecutableScript() throws {
        let f = try Fixture(), store = f.store
        let data = try f.directory("data"), home = try f.directory("home ' \n$(touch bad)`bad`")
        for client in ClientKind.allCases {
            let p = try store.importProfile(client: client, name: "终端", data: client == .claude ? data : f.directory("other"), home: client == .claude ? home : f.directory("codex-terminal-home"))
            let script = try TerminalSession.script(profile: p, directories: store.directories(for: p))
            XCTAssertTrue(script.contains("export \(ClientSpec(client).homeVariable)=\(SystemCommands.quote(store.directories(for: p).home!.path))"))
            XCTAssertTrue(script.contains("\n\(client.rawValue)\n"))
            let file = try TerminalSession.write(profile: p, store: store, directory: f.root.appendingPathComponent("commands"))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), script)
            XCTAssertEqual(try f.fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o700)
        }
        let script = try TerminalSession.script(profile: .system(.claude), directories: ProfileDirectories(data: nil, home: nil))
        XCTAssertFalse(script.contains("export CLAUDE_CONFIG_DIR"))
    }
}
