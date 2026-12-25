import XCTest
@testable import MultiRunCore

final class ShellAliasTests: XCTestCase {
    func testAliasesExecuteOnlySyntheticCommandsWithExactQuotingAndAccountEnvironment() throws {
        let f = try Fixture(), shell = try AccountsShell(f)
        for command in ["claude", "codex", "open"] { _ = try shell.stub(command) }
        let app = f.root.appendingPathComponent("App ' \" $HOME\n.app"), home = f.root.appendingPathComponent("home ' \" $HOME\n"), data = f.root.appendingPathComponent("data ' \" $HOME\n")
        for client in ClientKind.allCases {
            let p = Profile(client: client, origin: .managed, name: "工作 ' $HOME\n")
            let directories = ProfileDirectories(data: data, home: home)
            let terminal = try ShellAlias.terminal(profile: p, directories: directories, application: app)
            let name = ShellAlias.name(client: client, displayName: p.name, desktop: false)
            let calls = try shell.run(terminal + "\neval " + SystemCommands.quote(name), extra: ["OPENAI_API_KEY": "wrong", "CLAUDE_CONFIG_DIR": "wrong", "CODEX_HOME": "wrong"], includeSystemPath: false)
            XCTAssertEqual(calls, [[]])
            let environment = try shell.strings(shell.environmentOutput)
            XCTAssertEqual(environment[client == .claude ? 0 : 1], home.path)
            XCTAssertEqual(environment.suffix(2), ["<unset>", "<unset>"])
            let desktop = try ShellAlias.open(profile: p, application: app, directories: directories)
            let opened = try shell.run(desktop + "\neval " + SystemCommands.quote(ShellAlias.name(client: client, displayName: p.name, desktop: true)), includeSystemPath: false)
            XCTAssertEqual(opened.first?.prefix(3), ["-n", "-a", app.path])
            XCTAssertEqual(opened.first?.suffix(2), ["--args", "--user-data-dir=" + data.path])
        }
    }
    func testCodexAliasUsesEmbeddedFallbackWhenPATHHasNoCodex() throws {
        let f = try Fixture(), shell = try AccountsShell(f), app = f.root.appendingPathComponent("App ' $\n.app")
        let embedded = TerminalSession.codexFallback(in: app)
        try f.fm.createDirectory(at: embedded.deletingLastPathComponent(), withIntermediateDirectories: true)
        try f.fm.copyItem(at: shell.stub("embedded"), to: embedded)
        let p = Profile(client: .codex, origin: .managed, name: "工作")
        let alias = try ShellAlias.terminal(profile: p, directories: ProfileDirectories(data: f.root, home: f.root), application: app)
        XCTAssertEqual(try shell.run(alias + "\neval 'codex-工作'", includeSystemPath: false), [[]])
    }

    private func body(_ alias: String, profile: Profile, desktop: Bool) throws -> String {
        let words = try XCTUnwrap(ImportScanner.words(alias))
        XCTAssertEqual(words.first, "alias")
        let assignment = try XCTUnwrap(words.last)
        let name = ShellAlias.name(client: profile.client, displayName: profile.name, desktop: desktop)
        XCTAssertTrue(assignment.hasPrefix(name + "="))
        return String(assignment.dropFirst(name.count + 1))
    }
    func testDesktopAliasesUseLaunchPlanAndPreserveQuotedPathsForBothClients() throws {
        let f = try Fixture(), app = f.root.appendingPathComponent("App ' \" $HOME\nName.app")
        let home = f.root.appendingPathComponent("home ' \" $HOME\nname"), data = f.root.appendingPathComponent("data ' \" $HOME\nname")
        for client in ClientKind.allCases {
            let p = Profile(client: client, origin: .managed, name: "工作 ' \" $HOME\n换行")
            let alias = try ShellAlias.open(profile: p, application: app, directories: ProfileDirectories(data: data, home: home))
            let words = try XCTUnwrap(ImportScanner.words(body(alias, profile: p, desktop: true)))
            XCTAssertEqual(words.first, "/usr/bin/env")
            let start = try XCTUnwrap(words.firstIndex(of: "open"))
            var expected = ["open", "-n", "-a", app.path]
            if client == .claude { expected += ["--env", "CLAUDE_CONFIG_DIR=" + home.path] }
            else { expected += ["--env", "CODEX_ELECTRON_USER_DATA_PATH=" + data.path, "--env", "CODEX_HOME=" + home.path, "--env", "CODEX_SQLITE_HOME=" + home.path] }
            expected += ["--args", "--user-data-dir=" + data.path]
            XCTAssertEqual(Array(words[start...]), expected)
        }
    }
    func testTerminalAliasClearsSharedAccountListAndUsesCodexFallback() throws {
        let f = try Fixture(), home = f.root.appendingPathComponent("账号 ' \" $HOME\npath"), app = f.root.appendingPathComponent("App ' \" $HOME.app")
        for client in ClientKind.allCases {
            let p = Profile(client: client, origin: .managed, name: "账号")
            let text = try body(ShellAlias.terminal(profile: p, directories: ProfileDirectories(data: f.root, home: home), application: app), profile: p, desktop: false)
            for key in TerminalSession.accountVariables { XCTAssertTrue(text.contains("-u " + SystemCommands.quote(key))) }
            XCTAssertTrue(text.contains(SystemCommands.quote(ClientSpec(client).homeVariable + "=" + home.path)))
            if client == .codex { XCTAssertTrue(text.contains(SystemCommands.quote(TerminalSession.codexFallback(in: app).path))) }
        }
    }
    func testDefaultAliasPreservesEnvironmentAndMissingImportedHomeIsRefused() throws {
        for client in ClientKind.allCases {
            let p = Profile.system(client)
            let text = try body(ShellAlias.terminal(profile: p, directories: ProfileDirectories(data: nil, home: nil)), profile: p, desktop: false)
            XCTAssertEqual(text, client.rawValue)
            let imported = Profile(client: client, origin: .imported, name: "导入", importedData: "/synthetic")
            XCTAssertThrowsError(try ShellAlias.terminal(profile: imported, directories: ProfileDirectories(data: nil, home: nil)))
        }
    }
    func testDefaultAccountGroupNaturallyOmitsClaudeVariableAndAllowsTerminal() throws {
        let p = Profile(client: .claude, origin: .imported, name: "工作", importedData: "/synthetic", group: .defaultAccount)
        let directories = ProfileDirectories(data: URL(fileURLWithPath: "/synthetic"), home: nil)
        let desktop = try body(ShellAlias.open(profile: p, application: URL(fileURLWithPath: "/synthetic.app"), directories: directories), profile: p, desktop: true)
        XCTAssertFalse(desktop.contains("--env"))
        let terminal = try body(ShellAlias.terminal(profile: p, directories: directories), profile: p, desktop: false)
        XCTAssertTrue(terminal.hasSuffix(" claude")); XCTAssertFalse(terminal.contains("CLAUDE_CONFIG_DIR="))
        XCTAssertEqual(ShellAlias.name(client: .codex, displayName: " ' $ ", desktop: false), "codex-分身")
    }
}
