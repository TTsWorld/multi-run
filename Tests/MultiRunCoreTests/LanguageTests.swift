import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore
@testable import multirun

@MainActor
final class LanguageTests: XCTestCase {
    private func recorded(_ f: AppModelFixture) throws -> String { try String(contentsOf: f.files.paths.systemCalls, encoding: .utf8) }
    private func dialogs(_ f: AppModelFixture) throws -> RecordingDialogs { try XCTUnwrap(f.model.dialogs as? RecordingDialogs) }
    // 确认框排在下一轮 run loop。
    private func runLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

    func testSystemPicksOneOfTheTwoLanguagesAndFallsBackToEnglish() {
        for (preferences, language) in [(["zh-Hans-CN", "en-US"], AppLanguage.chinese), (["en-US", "zh-Hans-CN"], .english),
                                        (["ja-JP", "zh-Hans-CN"], .chinese), (["fr-FR"], .english), (["zh-Hant-TW"], .english), ([], .english)] {
            XCTAssertEqual(AppLanguage.matching(preferences), language, "\(preferences)")
        }
    }

    func testStartupLanguageComesFromTheSystemOrTheIsolatedChoice() throws {
        let f = try Fixture(), stored = RecordingLanguagePreferences(paths: f.paths)
        func start(_ environment: [String: String], system: [String] = ["en"]) -> AppLanguage {
            AppLanguage.atLaunch(options: DevelopmentOptions(environment: environment), preferences: stored) { system }
        }
        let isolated = ["MULTIRUN_HOME": f.root.path]
        XCTAssertEqual(start([:]), .english)
        XCTAssertEqual(start([:], system: ["zh-Hans"]), .chinese)
        // 没设 MULTIRUN_HOME 时测试开关无效。
        XCTAssertEqual(start(["MULTIRUN_LANGUAGE": "zh-Hans"]), .english)
        XCTAssertEqual(start(isolated), .chinese)
        try stored.setChoice(.english)
        XCTAssertEqual(start(isolated, system: ["zh-Hans"]), .english)
        XCTAssertEqual(start(isolated.merging(["MULTIRUN_LANGUAGE": "zh-Hans"]) { $1 }), .chinese)
        XCTAssertEqual(start(isolated.merging(["MULTIRUN_LANGUAGE": "fr"]) { $1 }), .english)
        // 重新打开和自更新重启要把开关带给新进程。
        let options = DevelopmentOptions(environment: isolated.merging(["MULTIRUN_LANGUAGE": "en", "OTHER": "x"]) { $1 })
        XCTAssertEqual(options.environment, isolated.merging(["MULTIRUN_LANGUAGE": "en"]) { $1 })
        XCTAssertEqual(options.updateEnvironment["MULTIRUN_LANGUAGE"], "en")
    }

    func testIsolatedChoiceIsStoredUnderTheTestHomeAndCanBeRemoved() throws {
        let f = try AppModelFixture()
        let paths = MultiRunPaths(override: f.files.root)
        XCTAssertTrue(paths.languagePreferences is RecordingLanguagePreferences)
        XCTAssertTrue(MultiRunPaths(home: f.files.root).languagePreferences is SystemLanguagePreferences)
        XCTAssertNil(paths.languagePreferences.choice)
        for choice in [AppLanguage.english, .chinese, nil] {
            try paths.languagePreferences.setChoice(choice)
            XCTAssertEqual(paths.languagePreferences.choice, choice)
        }
        XCTAssertFalse(f.files.fm.fileExists(atPath: f.files.root.appendingPathComponent("language").path))
        let calls = try String(contentsOf: paths.systemCalls, encoding: .utf8)
        XCTAssertTrue(calls.contains("language.set") && calls.contains("system"))
    }

    func testChangingTheLanguageAsksToReopenAndLaterOnlyKeepsTheChoice() throws {
        let f = try AppModelFixture(), dialogs = try dialogs(f)
        var buttons: [[String]] = [], quits = 0
        dialogs.inspect = { buttons.append($0.buttons.map(\.title)) }
        f.model.onQuitApplication = { quits += 1; return true }
        f.model.chooseLanguage(nil)
        runLoop()
        XCTAssertTrue(buttons.isEmpty, "没有改就不问")
        dialogs.response = .alertSecondButtonReturn
        f.model.chooseLanguage(.english)
        runLoop()
        XCTAssertEqual(buttons, [["重新打开", "以后"]])
        XCTAssertEqual(f.model.languageChoice, .english)
        XCTAssertEqual(f.model.languagePreferences.choice, .english)
        // 重新打开前界面语言不变。
        XCTAssertEqual(AppLanguage.current, .chinese)
        XCTAssertEqual(quits, 0)
        XCTAssertFalse(try recorded(f).contains("application.reopen"))
    }

    func testReopeningSchedulesAFreshInstanceAndKeepsProfilesRunning() async throws {
        let f = try AppModelFixture(), p = try f.profile(), dialogs = try dialogs(f)
        _ = f.running(p); f.workspace.removeOnTerminate = true
        f.model.settingsChanged { $0.quitClientsOnExit = true }
        var quits = 0
        f.model.onQuitApplication = { quits += 1; return true }
        dialogs.response = .alertFirstButtonReturn
        f.model.chooseLanguage(.english)
        runLoop()
        XCTAssertEqual(quits, 1)
        XCTAssertTrue(try recorded(f).contains("application.reopen"))
        XCTAssertTrue(try recorded(f).contains("--language-restart"))
        await f.model.prepareForTermination()
        XCTAssertTrue(f.workspace.terminations.isEmpty, "换语言重开不能退出分身")
    }

    func testARefusedQuitOrAFailedScheduleLeavesTheAppRunning() throws {
        let f = try AppModelFixture(), dialogs = try dialogs(f)
        dialogs.response = .alertFirstButtonReturn
        f.model.onQuitApplication = { false }
        f.model.chooseLanguage(.english)
        runLoop()
        XCTAssertTrue(try recorded(f).contains("application.reopen.cancel"))
        XCTAssertFalse(f.model.reopening)
        XCTAssertFalse(f.model.terminating)

        let reopener = RecordingApplicationReopener(recorder: SystemCallRecorder(file: f.files.paths.systemCalls))
        reopener.failure = MultiRunError("合成失败")
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers,
                             dialogs: dialogs, reopener: reopener)
        var quits = 0
        model.onQuitApplication = { quits += 1; return true }
        model.chooseLanguage(.chinese)
        runLoop()
        XCTAssertEqual(quits, 0)
        XCTAssertTrue(model.notices.contains("无法重新打开 Multi-run：合成失败"), "\(model.notices)")
    }

    func testTheNewInstanceStartsOnlyAfterTheOldOneExits() throws {
        let f = try Fixture(), bin = try f.directory("bin")
        let checks = f.root.appendingPathComponent("checks"), opened = f.root.appendingPathComponent("opened")
        try writeExecutable(bin.appendingPathComponent("sleep"), ":")
        // 前两次查到旧进程还在，之后没有了。
        try writeExecutable(bin.appendingPathComponent("kill"), "echo . >> '\(checks.path)'; [ $(wc -l < '\(checks.path)') -le 2 ]")
        try writeExecutable(bin.appendingPathComponent("open"), "printf '%s\\n' \"$@\" > '\(opened.path)'")
        let script = f.root.appendingPathComponent("reopen.sh")
        let body = SystemApplicationReopener.script(application: f.root.appendingPathComponent("Multi Run.app"),
                                                    environment: ["MULTIRUN_HOME": "/tmp/a b"], parentPID: 4242, commands: bin)
        try Data(body.utf8).write(to: script)
        XCTAssertEqual(try runTestScript(script).0, 0)
        XCTAssertEqual(try String(contentsOf: checks, encoding: .utf8).split(separator: "\n").count, 3)
        XCTAssertEqual(try String(contentsOf: opened, encoding: .utf8).split(separator: "\n").map(String.init),
                       ["-n", f.root.appendingPathComponent("Multi Run.app").path, "--env", "MULTIRUN_HOME=/tmp/a b", "--args", "--language-restart"])
        // 旧进程一直不退出时放弃，不能再开一个拿不到锁的。
        try f.fm.removeItem(at: opened)
        try writeExecutable(bin.appendingPathComponent("kill"), ":")
        XCTAssertEqual(try runTestScript(script).0, 1)
        XCTAssertFalse(f.fm.fileExists(atPath: opened.path))
    }

    func testAnAppReopenedForTheLanguageShowsSettingsAndOpensNoProfiles() async throws {
        let launch = try XCTUnwrap(LaunchArguments(["--language-restart"]))
        XCTAssertNil(LaunchArguments(["--language-restart", "--show-window"]))
        XCTAssertEqual(LaunchWindow.initial(arguments: launch, quiet: false, loginItem: false, openedByLink: false), .front)
        XCTAssertEqual(LaunchWindow.initial(arguments: launch, quiet: true, loginItem: false, openedByLink: false), .hidden)
        let f = try AppModelFixture(), p = try f.profile()
        try f.store.apply(ProfileChanges(opensAtLaunch: true), to: p); f.model.refresh()
        let delegate = AppDelegate(store: f.store, options: DevelopmentOptions(environment: ["MULTIRUN_HOME": f.files.root.path]),
                                   managerLock: try f.store.acquireManagerLock(), launch: launch)
        var shown = 0
        f.model.onShowWindow = { shown += 1 }
        delegate.connect(f.model, window: ReopenWindow(), isActive: { false })
        f.model.onShowWindow = { shown += 1 }
        delegate.startModel(showing: .front)
        XCTAssertEqual(f.model.page, .settings)
        XCTAssertEqual(shown, 1)
        f.clock.step = 1
        await f.drain()
        XCTAssertEqual(f.workspace.launches, 0)
        f.controller.stopMonitoring()
    }

    func testDefaultNameFollowsTheLanguageUntilItIsRenamed() async throws {
        let f = try AppModelFixture()
        func system() throws -> Profile { try XCTUnwrap(f.store.load().first { $0.id == Profile.system(.claude).id }) }
        XCTAssertEqual(try system().name, "默认")
        try speaking(.english) {
            XCTAssertEqual(try system().name, "Default")
            XCTAssertEqual(f.model.suggestedDuplicateName(try system()), "Default Copy")
            // 存盘的还是原来的叫法，换回中文仍认得。
            try f.store.rename(try system(), to: "Default")
        }
        XCTAssertEqual(try system().name, "默认")
        try f.store.rename(try system(), to: "平时用的")
        XCTAssertEqual(try speaking(.english) { try system().name }, "平时用的")
        let listing = ProfileListing(profile: .system(.codex), state: .stopped, pid: nil, dataDirectory: nil, application: nil)
        let json = try speaking(.english) { String(decoding: try JSONEncoder().encode(listing), as: UTF8.self) }
        XCTAssertTrue(json.contains("\"name\":\"Default\""), json)
    }

    func testReservedNamesCountInBothLanguages() async throws {
        let f = try AppModelFixture()
        for language in AppLanguage.allCases {
            try await speaking(language) {
                for name in ["默认", "default", "默认账号", "DEFAULT account"] {
                    XCTAssertThrowsError(try f.store.create(client: .claude, name: name), name)
                    do { _ = try await f.controller.createGroup(client: .codex, name: name, seed: .empty); XCTFail("应拒绝 \(name)") } catch {}
                    XCTAssertNotEqual(ProfileStore.availableName(name, usedNames: []), name)
                }
            }
        }
        // 以前允许过的名字仍能读出整份列表。
        let p = try f.profile(.claude, "占位")
        let text = try String(contentsOf: f.store.paths.catalog, encoding: .utf8).replacingOccurrences(of: "占位", with: "默认账号")
        try Data(text.utf8).write(to: f.store.paths.catalog)
        XCTAssertEqual(try f.store.load().first { $0.id == p.id }?.name, "默认账号")
    }

    func testEnglishCountsAndColorNames() {
        speaking(.english) {
            XCTAssertEqual(WindowController.titles(page: .accounts(.claude), running: 2).subtitle, "2 running")
            XCTAssertEqual(WindowController.titles(page: .accounts(.claude), running: 0).subtitle, "None running")
            XCTAssertEqual(ProfileIcon.colorNames.first, "Orange")
            XCTAssertEqual(ImportSource.directory("Claude-工作").label, "From the folder Claude-工作")
        }
    }

    func testCommandLineSpeaksTheChosenLanguage() async throws {
        let f = try AppModelFixture()
        var lines: [String] = []
        let cli = CLICommands(store: f.store, locator: f.locator, controller: f.controller, environment: [:], output: { lines.append($0) }, accountLaunchers: f.launchers)
        func run(_ arguments: [String]) async -> String {
            lines = []
            do { try await cli.run(arguments) } catch { lines.append(error.localizedDescription) }
            return lines.joined(separator: "\n")
        }
        await speaking(.english) {
            let added = await run(["add", "claude", "Work"])
            XCTAssertTrue(added.hasPrefix("claude/Work\t"), added)
            var output = [added]
            for arguments in [["list"], ["list", "--json"], ["add", "claude", "Work"], ["help"], ["open", "nobody"],
                              ["color", "Work", "青"], ["color", "Work", "mauve"], ["group", "set", "Work", "default"], ["quit", "--all"]] {
                output.append(await run(arguments))
            }
            XCTAssertTrue(output[1].contains("Orange\tNot running\tNo Group") || output[1].contains("Not running\tNo Group"), output[1])
            XCTAssertTrue(output[3].contains("already has a profile with this name"), output[3])
            XCTAssertTrue(output[4].hasPrefix("Usage:"), output[4])
            XCTAssertTrue(output[6].contains("to “Teal”"), output[6])
            for text in output { XCTAssertFalse(WordingTests.containsChinese(text), text) }
        }
        // 中文下仍认中英文颜色名，输出中文。
        let blue = await run(["color", "Work", "blue"])
        XCTAssertTrue(blue.contains("改为“蓝”"), blue)
        for name in ["石墨", "青色", "cyan", "Graphite"] {
            let reply = await run(["color", "Work", name])
            XCTAssertTrue(reply.contains("颜色改为"), reply)
        }
    }

    func testDialogTextIsNotCutOffInEitherLanguage() throws {
        let f = try AppModelFixture(), p = try f.profile(.codex), dialogs = try dialogs(f)
        var labels = 0
        dialogs.inspect = { alert in
            for label in alert.accessoryView?.subviews.compactMap({ $0 as? NSTextField }).filter({ !$0.isEditable }) ?? [] {
                labels += 1
                let needed = label.sizeThatFits(NSSize(width: label.frame.width, height: CGFloat.greatestFiniteMagnitude)).height
                XCTAssertGreaterThanOrEqual(label.frame.height, needed, label.stringValue)
            }
        }
        for language in AppLanguage.allCases { speaking(language) { f.model.confirmDuplicate(p) } }
        XCTAssertEqual(labels, 2)
    }

    func testGeneratedShellScriptsParseInBothLanguages() throws {
        let f = try Fixture(), app = try f.directory("MultiRun.app")
        let update = PreparedUpdate(token: UUID(), version: "2.0.0", target: app, folder: f.root.appendingPathComponent("Updates"))
        for language in AppLanguage.allCases {
            try speaking(language) {
                let script = f.root.appendingPathComponent("\(language.rawValue).sh")
                try Data(SystemUpdateRelauncher.script(update, support: f.paths.support, parentPID: 2).utf8).write(to: script)
                let checked = try runFileTool("/bin/sh", ["-n", script.path])
                XCTAssertEqual(checked.0, 0, checked.1)
                let terminal = try TerminalSession.script(profile: .system(.claude), directories: f.paths.defaultDirectories(for: .claude))
                try Data(terminal.utf8).write(to: script)
                XCTAssertEqual(try runFileTool("/bin/zsh", ["-n", script.path]).0, 0)
                XCTAssertEqual(WordingTests.containsChinese(terminal), language == .chinese)
            }
        }
    }

    func testSystemTextHasBothLanguagesForEveryDeclaredKey() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        func plist(_ path: String) throws -> [String: Any] {
            try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: resources.appendingPathComponent(path)), format: nil) as? [String: Any])
        }
        let info = try plist("Info.plist")
        let english = try plist("en.lproj/InfoPlist.strings"), chinese = try plist("zh-Hans.lproj/InfoPlist.strings")
        XCTAssertEqual(info["CFBundleDevelopmentRegion"] as? String, "en")
        XCTAssertEqual(info["CFBundleLocalizations"] as? [String], AppLanguage.allCases.map(\.rawValue))
        let declared = info.keys.filter { $0.hasSuffix("UsageDescription") }
        XCTAssertEqual(Set(english.keys), Set(declared)); XCTAssertEqual(Set(chinese.keys), Set(declared))
        for key in declared { XCTAssertEqual(english[key] as? String, info[key] as? String) }
        XCTAssertFalse(WordingTests.containsChinese(try String(contentsOf: resources.appendingPathComponent("Info.plist"), encoding: .utf8)))
    }
}

@MainActor
private final class ReopenWindow: MainWindow {
    let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    var isOpen = false
    var isOnScreen = false
    init() { window.isReleasedWhenClosed = false }
    func show() {}
    func showBehind() {}
    func present(_ presentation: NoticePresentation) {}
    func hide() {}
}
