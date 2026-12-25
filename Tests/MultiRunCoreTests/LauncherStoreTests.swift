import Darwin
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class LauncherStoreTests: XCTestCase {
    func testLauncherCleanupIsStableAcrossDifferentCLIEnvironments() async throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.settingsChanged { $0.launcherApps = true }
        let first = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: ["ONE_PROCESS_ONLY": "secret"], output: { _ in })
        try await first.run(["rename", p.id.uuidString, p.name])
        let app = try XCTUnwrap(first.accountLaunchers.applications[p.id]), executable = app.appendingPathComponent("Contents/MacOS/launch")
        let before = try Data(contentsOf: executable)
        let second = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: ["OTHER_PROCESS_ONLY": "secret"], output: { _ in })
        try await second.run(["move", p.id.uuidString, "1"])
        XCTAssertEqual(try Data(contentsOf: executable), before)
        let text = String(decoding: before, as: UTF8.self)
        let cleanup = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.hasPrefix("unset ") })
        XCTAssertEqual(Set(ImportScanner.words(cleanup)!.dropFirst()), Set(TerminalSession.accountVariables))
        XCTAssertFalse(text.contains("ONE_PROCESS_ONLY")); XCTAssertFalse(text.contains("OTHER_PROCESS_ONLY"))
    }

    private func definition(id: UUID = UUID(), name: String, launcherName: String? = nil, application: URL, icon: String = "synthetic icns") -> LauncherDefinition {
        LauncherDefinition(id: id, client: .codex, name: name, launcherName: launcherName, application: application,
                           arguments: ["--user-data-dir=" + application.path + "/data ' \" $\n"], environment: ["CODEX_HOME": application.path + "/home ' \" $\n", "CODEX_SQLITE_HOME": application.path + "/home ' \" $\n", "CODEX_ELECTRON_USER_DATA_PATH": application.path + "/data ' \" $\n"], icon: Data(icon.utf8))
    }

    func testGeneratedLauncherScriptTriesLinkThenExactFallbackAndEscapesPaths() throws {
        let f = try Fixture(), shell = try AccountsShell(f), fakeOpen = try shell.stub("record-open ' $ \"\n"), root = f.root.appendingPathComponent("Launchers")
        let recorder = SystemCallRecorder(file: f.root.appendingPathComponent("system-calls.jsonl"))
        let store = LauncherStore(root: root, system: RecordingLauncherSystem(recorder: recorder), openCommand: fakeOpen)
        let definition = definition(name: "名字 ' \" $HOME\n换行", application: f.root.appendingPathComponent("Client ' \" $HOME\nApp.app"))
        let sync = try store.sync([definition]), app = try XCTUnwrap(sync.applications[definition.id])
        let script = app.appendingPathComponent("Contents/MacOS/launch")
        let invoke = SystemCommands.quote(script.path)
        let link = ["-g", "multirun://open?profile=" + definition.id.uuidString]
        XCTAssertEqual(try shell.run(invoke), [link])
        let calls = try shell.run(invoke, extra: ["ACCOUNTS_LINK_STATUS": "1", "OPENAI_API_KEY": "synthetic"])
        var expected = ["-n", "-a", definition.application.path]
        for key in definition.environment.keys.sorted() { expected += ["--env", key + "=" + definition.environment[key]!] }
        expected += ["--args"] + definition.arguments
        XCTAssertEqual(calls, [link, expected])
        XCTAssertEqual(try shell.strings(shell.environmentOutput).suffix(2), ["<unset>", "<unset>"])
        let info = try XCTUnwrap(ClientLocator.info(app))
        XCTAssertEqual(info["LSUIElement"] as? Bool, true)
        XCTAssertEqual(info["MRProfileID"] as? String, definition.id.uuidString)
        XCTAssertEqual(LauncherStore.profileID(at: app), definition.id)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/icon.icns")), definition.icon)
    }

    func testSyncSwapsNamesDisambiguatesAndRewritesOnlyWhenNeeded() throws {
        let f = try Fixture(), root = f.root.appendingPathComponent("Launchers"), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))
        let store = LauncherStore(root: root, system: RecordingLauncherSystem(recorder: recorder)), app = f.root.appendingPathComponent("Client.app")
        let a = UUID(), b = UUID()
        let first = try store.sync([definition(id: a, name: "甲", launcherName: "A", application: app), definition(id: b, name: "乙", launcherName: "B", application: app)])
        XCTAssertEqual(first.applications.count, 2)
        let swapped = [definition(id: a, name: "甲", launcherName: "B", application: app), definition(id: b, name: "乙", launcherName: "A", application: app)]
        let second = try store.sync(swapped)
        XCTAssertEqual(second.moved.count, 2); XCTAssertEqual(second.rewritten.count, 2)
        XCTAssertEqual(LauncherStore.profileID(at: root.appendingPathComponent("B.app")), a)
        XCTAssertEqual(LauncherStore.profileID(at: root.appendingPathComponent("A.app")), b)
        let unchanged = try store.sync(swapped)
        XCTAssertTrue(unchanged.rewritten.isEmpty); XCTAssertTrue(unchanged.moved.isEmpty)
        let duplicate = try store.sync([definition(id: a, name: "甲", launcherName: "相同", application: app), definition(id: b, name: "乙", launcherName: "相同", application: app)])
        XCTAssertEqual(duplicate.applications[a]?.lastPathComponent, "相同.app")
        XCTAssertEqual(duplicate.applications[b]?.lastPathComponent, "相同 2.app")
        let updatedIcon = try store.sync([definition(id: a, name: "甲", launcherName: "相同", application: app, icon: "changed"), definition(id: b, name: "乙", launcherName: "相同", application: app)])
        XCTAssertEqual(updatedIcon.rewritten, [root.appendingPathComponent("相同.app")])
    }

    func testUnknownFilesOfficialNamesDisableAndEnvironmentFactory() throws {
        let f = try Fixture(), root = try f.directory("Launchers"), app = f.root.appendingPathComponent("Client.app")
        let stranger = try f.directory("Launchers/占用.app")
        try Data("保留".utf8).write(to: stranger.appendingPathComponent("user-data"))
        let store = LauncherStore(root: root, system: RecordingLauncherSystem(recorder: SystemCallRecorder(file: f.root.appendingPathComponent("system-calls.jsonl"))))
        let good = definition(name: "账号", application: app)
        let result = try store.sync([definition(name: "冲突", launcherName: "占用", application: app), definition(name: "官方", launcherName: "ChatGPT", application: app), good])
        XCTAssertEqual(result.notices.count, 2)
        XCTAssertEqual(result.applications.count, 1)
        let disabled = try store.sync([])
        XCTAssertEqual(disabled.removed.count, 1)
        XCTAssertEqual(try f.fm.contentsOfDirectory(atPath: root.path), ["占用.app"])
        XCTAssertEqual(try String(contentsOf: stranger.appendingPathComponent("user-data"), encoding: .utf8), "保留")
        let events = try String(contentsOf: f.root.appendingPathComponent("system-calls.jsonl"), encoding: .utf8)
        XCTAssertTrue(events.contains("launcher.register"))
    }

    func testLongMultibyteDuplicateNamesKeepNumberAndFitFilename() throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))
        let store = LauncherStore(root: f.root.appendingPathComponent("Launchers"), system: RecordingLauncherSystem(recorder: recorder))
        let name = String(repeating: "长", count: 100) + " ' \" $\n/:"
        let a = definition(name: "a", launcherName: name, application: f.root.appendingPathComponent("Client.app"))
        let b = definition(name: "b", launcherName: name, application: a.application)
        let result = try store.sync([a, b])
        XCTAssertEqual(result.applications.count, 2)
        let first = try XCTUnwrap(result.applications[a.id]), second = try XCTUnwrap(result.applications[b.id])
        XCTAssertNotEqual(first.lastPathComponent, second.lastPathComponent)
        XCTAssertTrue(second.lastPathComponent.hasSuffix(" 2.app"))
        XCTAssertLessThanOrEqual(second.lastPathComponent.utf8.count, 200)
        XCTAssertFalse(first.lastPathComponent.contains("\n"))
    }

    func testDefaultLauncherFallbackClearsAccountVariables() throws {
        let f = try Fixture(), shell = try AccountsShell(f), stub = try shell.stub("record-open")
        let definition = LauncherDefinition(id: UUID(), client: .claude, name: "默认", application: f.root.appendingPathComponent("Client.app"), arguments: [], environment: [:], icon: Data())
        let script = LauncherStore(root: f.root, system: RecordingLauncherSystem(recorder: SystemCallRecorder(file: f.paths.systemCalls)), openCommand: stub).script(for: definition)
        _ = try shell.run(script, extra: ["ACCOUNTS_LINK_STATUS": "1", "CLAUDE_CONFIG_DIR": "wrong", "OPENAI_API_KEY": "wrong", "CODEX_ELECTRON_USER_DATA_PATH": "wrong"])
        XCTAssertTrue(try shell.strings(shell.environmentOutput).allSatisfy { $0 == "<unset>" })
    }

    func testTemporarilyMissingClientPreservesLaunchersAndDock() throws {
        let f = try AppModelFixture(), p = try f.profile()
        f.model.toggleDock(p)
        let app = try XCTUnwrap(f.launchers.applications[p.id]), original = try tree(app)
        try f.files.fm.removeItem(at: f.locator.find(.claude)!.url)
        _ = try f.launchers.synchronize(enabled: true)
        XCTAssertEqual(try tree(app), original)
        XCTAssertEqual(f.launchers.applications[p.id], app)
        XCTAssertTrue(f.dockSystem.entries!.contains { DockTiles.path(of: $0).map { FileSafety.samePath(URL(fileURLWithPath: $0), app) } == true })
    }

    func testLauncherAndDockRequireExplicitSystemsAtCompileTime() throws {
        let f = try Fixture()
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let source = f.root.appendingPathComponent("contract.swift"), cache = try f.directory("cache")
        #if arch(arm64)
        let target = "arm64-apple-macosx14.0"
        #else
        let target = "x86_64-apple-macosx14.0"
        #endif
        func compile(_ body: String) throws -> (Int32, String) {
            try Data(("import Foundation\nimport MultiRunCore\n" + body).utf8).write(to: source)
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc")
            process.arguments = ["-j", "3", "-swift-version", "5", "-typecheck", "-target", target, "-sdk", "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk", "-module-cache-path", cache.path, "-I", products.path, source.path]
            process.environment = ["HOME": f.root.path, "PATH": "/usr/bin:/bin", "DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer", "CLANG_MODULE_CACHE_PATH": cache.path]
            process.standardError = output; process.standardOutput = FileHandle.nullDevice
            try process.run()
            let errors = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
            return (process.terminationStatus, String(decoding: errors, as: UTF8.self))
        }
        let explicit = try compile("func use(_ launcher: LauncherSystem, _ dock: DockSystem) { _ = LauncherStore(root: URL(fileURLWithPath: \"/tmp/test\"), system: launcher); _ = DockTiles(ownedApplications: [], system: dock) }")
        XCTAssertEqual(explicit.0, 0, explicit.1)
        for body in ["let store = LauncherStore(root: URL(fileURLWithPath: \"/tmp/test\"))", "let tiles = DockTiles(ownedApplications: [])"] {
            let missing = try compile(body)
            XCTAssertNotEqual(missing.0, 0, "缺少 system 时必须编译失败")
            XCTAssertTrue(missing.1.contains("system"), missing.1)
        }
    }

    func testLauncherResolvesRenamedRuntimeAtExecutionAndFallsBackToOfficialApp() throws {
        let f = try Fixture(), shell = try AccountsShell(f), fakeOpen = try shell.stub("record-open"), id = UUID()
        let runtime = try f.directory("Runtimes ' $\n/\(id.uuidString)"), old = runtime.appendingPathComponent("Old.app"), renamed = runtime.appendingPathComponent("New ' $\n.app")
        try f.fm.createDirectory(at: old, withIntermediateDirectories: false)
        let official = f.root.appendingPathComponent("Official.app")
        let definition = LauncherDefinition(id: id, client: .codex, name: "工作", application: official, arguments: ["--user-data-dir=/synthetic/data"], environment: ["CODEX_HOME": "/synthetic/home"], icon: Data(), copyDirectory: runtime)
        let store = LauncherStore(root: f.root.appendingPathComponent("Launchers"), system: RecordingLauncherSystem(recorder: SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))), openCommand: fakeOpen)
        let script = f.root.appendingPathComponent("launcher.sh")
        try Data(store.script(for: definition).utf8).write(to: script)
        try f.fm.moveItem(at: old, to: renamed)
        let invocation = "/bin/sh " + SystemCommands.quote(script.path)
        let first = try shell.run(invocation, extra: ["ACCOUNTS_LINK_STATUS": "1"])
        XCTAssertEqual(first.last, ["-n", "-a", renamed.path, "--env", "CODEX_HOME=/synthetic/home", "--args", "--user-data-dir=/synthetic/data"])
        try f.fm.removeItem(at: renamed)
        let second = try shell.run(invocation, extra: ["ACCOUNTS_LINK_STATUS": "1"])
        XCTAssertEqual(second.last?[2], official.path)
    }
}
