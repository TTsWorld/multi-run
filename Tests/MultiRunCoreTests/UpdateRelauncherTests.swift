import XCTest
@testable import MultiRunCore

@MainActor final class UpdateRelauncherTests: XCTestCase {
    func testCancelledExitStopsWatcherAndAllowsAnotherUpdate() async throws {
        let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
        _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
        let update = try XCTUnwrap(PreparedUpdate.load(support: r.support)), bin = try r.fixture.directory("commands"), opened = r.fixture.root.appendingPathComponent("opened")
        try writeExecutable(bin.appendingPathComponent("kill"), "exit 0")
        try writeExecutable(bin.appendingPathComponent("sleep"), "exit 99")
        try writeExecutable(bin.appendingPathComponent("open"), "touch '\(opened.path)'")
        try r.updater.cancelRelaunch()
        let script = update.script
        try Data(SystemUpdateRelauncher.script(update, support: r.support, parentPID: 9000, commands: bin, confirmationSeconds: 0).utf8).write(to: script)
        let result = try runTestScript(script); XCTAssertEqual(result.0, 0, result.1)
        XCTAssertFalse(r.fixture.fm.fileExists(atPath: opened.path)); XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.folder.path))
        XCTAssertEqual(try r.version(at: r.current), "1.0.0")
        let retry = await r.updater.install(r.release); XCTAssertEqual(retry, .ready("2.0.0"))
    }
    func testPostRollbackWaitStopsOnCancellationOrAfterFiveMinutes() async throws {
        for cancel in [false, true] {
            let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
            _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
            let update = try XCTUnwrap(PreparedUpdate.load(support: r.support)), bin = try r.fixture.directory("commands")
            let count = r.fixture.root.appendingPathComponent("wait-count"), opened = r.fixture.root.appendingPathComponent("opened")
            try writeExecutable(bin.appendingPathComponent("kill"), "exit 0")
            try writeExecutable(bin.appendingPathComponent("open"), "touch '\(opened.path)'")
            try writeExecutable(bin.appendingPathComponent("sleep"), """
            [ "$1" = 1 ] || exit 0
            n=$(cat '\(count.path)' 2>/dev/null || echo 0)
            n=$((n+1)); printf '%s' "$n" > '\(count.path)'
            [ "$n" -le \(cancel ? 1 : 300) ] || exit 99
            \(cancel ? "touch " + SystemCommands.quote(update.cancellation.path) : ":")
            """)
            try Data(SystemUpdateRelauncher.script(update, support: r.support, parentPID: 9000, commands: bin, confirmationSeconds: 0).utf8).write(to: update.script)
            let result = try runTestScript(update.script); XCTAssertEqual(result.0, 0, result.1)
            XCTAssertFalse(r.fixture.fm.fileExists(atPath: opened.path)); XCTAssertNil(try PreparedUpdate.load(support: r.support))
            XCTAssertFalse(r.fixture.fm.fileExists(atPath: update.folder.path))
            XCTAssertEqual(try String(contentsOf: count, encoding: .utf8), cancel ? "1" : "300")
        }
    }
    func testScriptRestoresWhenParentNeverExitsAndTheRegisteredProcessIsGone() async throws {
        for parentStays in [false, true] {
            let r = try UpdateTestRig(); _ = await r.updater.install(r.release)
            _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
            let update = try XCTUnwrap(PreparedUpdate.load(support: r.support)), bin = try r.fixture.directory("commands")
            // 超出系统 pid 上限，这个进程一定不存在。
            try PreparedUpdate.beginLaunch(support: r.support, app: r.current, version: "2.0.0", process: ProcessIdentity(pid: 999_999, startedAt: Date(timeIntervalSince1970: 200)))
            let opens = r.fixture.root.appendingPathComponent("opens")
            try writeExecutable(bin.appendingPathComponent("open"), "printf '%s\\n' \"$*\" >> '\(opens.path)'")
            let count = r.fixture.root.appendingPathComponent("kill-count"), waited = r.fixture.root.appendingPathComponent("waited-with-old-version")
            let signals = r.fixture.root.appendingPathComponent("signals.log")
            try writeExecutable(bin.appendingPathComponent("kill"), "[ \"$1\" = -0 ] || touch '\(signals.path)'\n" + (parentStays ? """
            n=$(cat '\(count.path)' 2>/dev/null || echo 0)
            n=$((n+1)); printf '%s' "$n" > '\(count.path)'
            if [ "$n" = 302 ]; then /usr/bin/plutil -extract CFBundleShortVersionString raw -o '\(waited.path)' '\(r.current.path)/Contents/Info.plist'; fi
            [ "$n" -lt 303 ]
            """ : "exit 1"))
            try writeExecutable(bin.appendingPathComponent("sleep"), ":")
            let script = update.folder.appendingPathComponent("test.sh")
            try Data(SystemUpdateRelauncher.script(update, support: r.support, parentPID: parentStays ? 9999 : 0, commands: bin, confirmationSeconds: 0).utf8).write(to: script)
            let result = try runTestScript(script); XCTAssertEqual(result.0, 0, result.1)
            XCTAssertEqual(try r.version(at: r.current), "1.0.0"); XCTAssertNil(try PreparedUpdate.load(support: r.support))
            XCTAssertFalse(r.fixture.fm.fileExists(atPath: signals.path))
            if parentStays {
                XCTAssertEqual(try String(contentsOf: waited, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "1.0.0")
                XCTAssertTrue(r.fixture.fm.fileExists(atPath: opens.path))
                XCTAssertTrue(try String(contentsOf: r.support.appendingPathComponent("update-recovery.log"), encoding: .utf8).contains("旧进程在 30 秒内没有退出"))
                let retry = await r.updater.install(r.release); XCTAssertEqual(retry, .ready("2.0.0"))
                XCTAssertEqual(r.updater.preferences.nextCheck, r.clock.date.addingTimeInterval(10800))
            }
        }
    }
    func testRestartScriptActuallyRunsWithFakeOpenForConfirmationAndRollback() async throws {
        for confirms in [true, false] {
            let r = try UpdateTestRig(), original = try tree(r.current)
            _ = await r.updater.install(r.release)
            _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
            let plan = try XCTUnwrap(PreparedUpdate.load(support: r.support)), bin = try r.fixture.directory("commands")
            let log = r.fixture.root.appendingPathComponent("fake-open.log")
            try writeExecutable(bin.appendingPathComponent("open"), """
            printf '%s\\n' "$1" >> '\(log.path)'
            \(confirms ? "printf '%s' '\(plan.token.uuidString)' > '\(plan.confirmation.path)'" : ":")
            """)
            try writeExecutable(bin.appendingPathComponent("sleep"), ":")
            let script = plan.folder.appendingPathComponent("test-restart.sh")
            try Data(SystemUpdateRelauncher.script(plan, support: r.support, parentPID: 0, commands: bin, confirmationSeconds: confirms ? 1 : 0).utf8).write(to: script)
            let result = try runTestScript(script); XCTAssertEqual(result.0, 0, result.1)
            XCTAssertEqual(try r.version(at: r.current), confirms ? "2.0.0" : "1.0.0")
            if !confirms { XCTAssertEqual(try tree(r.current), original); XCTAssertTrue(try String(contentsOf: r.support.appendingPathComponent("update-recovery.log"), encoding: .utf8).contains("已恢复上一个版本")) }
            XCTAssertNil(try PreparedUpdate.load(support: r.support)); XCTAssertFalse(r.fixture.fm.fileExists(atPath: plan.folder.path))
            XCTAssertEqual(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count, confirms ? 1 : 2)
        }
    }
    func testRollbackTerminatesOnlyTheRegisteredProcessWithTheSameStartSecond() async throws {
        for scenario in ["same", "reused", "gone"] {
            let r = try UpdateTestRig(), original = try tree(r.current)
            _ = await r.updater.install(r.release)
            _ = try r.updater.relaunchIfReady(.init(interfaceInUse: false, signingIn: false))
            let plan = try XCTUnwrap(PreparedUpdate.load(support: r.support)), bin = try r.fixture.directory("commands")
            // 经 shell 放到后台，退出后由系统回收，不会留下仍能读到启动时间的僵尸进程。
            let spawned = try runFileTool("/bin/sh", ["-c", "/bin/sleep 60 >/dev/null 2>&1 & echo $!"])
            let pid = try XCTUnwrap(pid_t(spawned.1.trimmingCharacters(in: .whitespacesAndNewlines)))
            let instance = try XCTUnwrap(ProcessInspector.identity(pid: pid))
            defer { if ProcessInspector.identity(pid: pid) == instance { kill(pid, SIGKILL) } }
            let recorded = scenario == "reused" ? ProcessIdentity(pid: pid, startedAt: try XCTUnwrap(instance.startedAt).addingTimeInterval(-1)) : instance
            try PreparedUpdate.beginLaunch(support: r.support, app: r.current, version: "2.0.0", process: recorded)
            if scenario == "gone" {
                kill(pid, SIGKILL)
                for _ in 0..<200 where ProcessInspector.identity(pid: pid) != nil { try await Task.sleep(nanoseconds: 10_000_000) }
                XCTAssertNil(ProcessInspector.identity(pid: pid))
            }
            let signals = r.fixture.root.appendingPathComponent("signals.log")
            try writeExecutable(bin.appendingPathComponent("kill"), "printf '%s|%s\\n' \"$1\" \"$2\" >> '\(signals.path)'\nexec /bin/kill \"$@\"")
            try writeExecutable(bin.appendingPathComponent("open"), ":")
            try writeExecutable(bin.appendingPathComponent("sleep"), "exec /bin/sleep \"$@\"")
            let script = plan.folder.appendingPathComponent("rollback.sh")
            try Data(SystemUpdateRelauncher.script(plan, support: r.support, parentPID: 0, commands: bin, confirmationSeconds: 0).utf8).write(to: script)
            let result = try runTestScript(script); XCTAssertEqual(result.0, 0, result.1)
            XCTAssertEqual(try tree(r.current), original, scenario)
            XCTAssertNil(try PreparedUpdate.load(support: r.support))
            if scenario == "same" {
                XCTAssertEqual(try String(contentsOf: signals, encoding: .utf8), "-TERM|\(pid)\n")
                XCTAssertNil(ProcessInspector.identity(pid: pid))
            } else {
                XCTAssertFalse(r.fixture.fm.fileExists(atPath: signals.path), scenario)
                XCTAssertEqual(ProcessInspector.identity(pid: pid), scenario == "reused" ? instance : nil)
            }
        }
    }

}

