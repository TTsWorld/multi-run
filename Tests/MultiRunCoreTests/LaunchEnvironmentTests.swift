import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore
@testable import multirun

@MainActor
final class LaunchEnvironmentTests: XCTestCase {
    func testCommandEnvironmentCleaningDependsOnSubcommand() {
        let original = ["HOME": "/tmp", "PATH": "/bin", "CUSTOM": "保留", "OPENAI_API_KEY": "不能继承", "MULTIRUN_HOME": "/tmp/mr"]
        for command in ["open", "login", "signin", "duplicate", "dup", "code", "env", "list", "ls", "new", "close", "rm", "mv", "upgrade", "version", "help"] {
            var values = original
            let options = LaunchEnvironment.prepareCommand(command, environment: { values }, unset: { values[$0] = nil })
            XCTAssertTrue(options.isIsolated)
            if ["open", "login", "signin", "duplicate", "dup"].contains(command) { XCTAssertEqual(values, ["HOME": "/tmp", "PATH": "/bin"]) }
            else { XCTAssertEqual(values, original) }
        }
    }

    func testPrepareProcessCapturesSwitchesBeforeUnsettingAndPreservesWhitelist() {
        var environment = ["HOME": "/tmp", "PATH": "/bin", "LC_CTYPE": "UTF-8", "MULTIRUN_HOME": "/tmp/mr", "MULTIRUN_CLAUDE_APP": "/tmp/C.app", "MULTIRUN_CODEX_APP": "/tmp/X.app", "CODEX_HOME": "bad", "ANTHROPIC_API_KEY": "bad"]
        let before = environment
        var deleted: [String] = []
        let options = LaunchEnvironment.prepareProcess(environment: { environment }, unset: { deleted.append($0); environment[$0] = nil })
        XCTAssertEqual(Set(deleted), Set(before.keys.filter { !LaunchEnvironment.isAllowed($0) }))
        XCTAssertEqual(Set(environment.keys), ["HOME", "PATH", "LC_CTYPE"])
        XCTAssertEqual(options.root?.path, "/tmp/mr")
        XCTAssertEqual(options.applications[.claude]?.path, "/tmp/C.app")
        XCTAssertEqual(options.applications[.codex]?.path, "/tmp/X.app")
        XCTAssertEqual(ProcessInspector.identity(pid: getpid()), ProcessInspector.identity(pid: getpid()))
        XCTAssertNil(ProcessInspector.identity(pid: -1))
    }

    func testEnvironmentWhitelistAndDevelopmentSwitchesAreReadBeforeCleaning() {
        let allowed = ["HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SSH_AUTH_SOCK", "COMMAND_MODE", "__CF_USER_TEXT_ENCODING"]
        let blocked = ["CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "DYLD_INSERT_LIBRARIES", "MULTIRUN_HOME", "MULTIRUN_CLAUDE_APP", "LCBAD", "OTHER"]
        let source = Dictionary(uniqueKeysWithValues: (allowed + blocked).map { ($0, "value") })
        var removed = Set<String>()
        LaunchEnvironment.prepareProcess(environment: { source }, unset: { removed.insert($0) })
        XCTAssertEqual(Set(source.keys).subtracting(removed), Set(allowed))
        let options = DevelopmentOptions(environment: ["MULTIRUN_HOME": "/tmp/mr", "MULTIRUN_CLAUDE_APP": "/tmp/Claude.app", "MULTIRUN_CODEX_APP": "/tmp/Codex.app"])
        XCTAssertTrue(options.disablesLinkRelay)
        XCTAssertEqual(options.applications[.codex]?.path, "/tmp/Codex.app")
        let paths = MultiRunPaths(override: options.root)
        XCTAssertEqual(paths.support.path, "/tmp/mr/support")
        XCTAssertEqual(paths.profiles.path, "/tmp/mr/profiles")
        XCTAssertFalse(DevelopmentOptions().disablesLinkRelay)
    }
}
