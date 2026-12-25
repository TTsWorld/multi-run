import Darwin
import XCTest
@testable import MultiRunCore

final class SignInTests: XCTestCase {
    func testCompletionMarkersAndBrowserOrdering() {
        for marker in ["[Auth] ASWebAuth completed", "claudeURLHandler: login"] {
            XCTAssertTrue(SignInLog.scan([marker], sawBrowser: false).done)
        }
        XCTAssertFalse(SignInLog.scan(["account active and logged in"], sawBrowser: false).done)
        for browser in ["[Auth] Using system browser", "[Auth] Starting ASWebAuth"] {
            XCTAssertTrue(SignInLog.scan([browser, "account active and logged in"], sawBrowser: false).done)
            XCTAssertFalse(SignInLog.scan(["account active and logged in", browser], sawBrowser: false).done)
        }
    }
    func testOnlyNewCompleteLinesAreReadAndSplitUTF8SurvivesPolling() throws {
        let f = try Fixture(), log = f.root.appendingPathComponent("main.log")
        try Data("[Auth] ASWebAuth completed\n旧日志\n".utf8).write(to: log)
        let reader = try SignInLog(file: log)
        XCTAssertFalse(try reader.poll())
        let handle = try FileHandle(forWritingTo: log); defer { try? handle.close() }
        try handle.seekToEnd()
        let bytes = Data("中文 [Auth] Starting ASWebAuth\naccount active and logged in".utf8)
        try handle.write(contentsOf: bytes.prefix(1))
        XCTAssertFalse(try reader.poll())
        try handle.write(contentsOf: bytes.dropFirst(1))
        XCTAssertFalse(try reader.poll()); XCTAssertTrue(reader.sawBrowser)
        try handle.write(contentsOf: Data("\n".utf8))
        XCTAssertTrue(try reader.poll()); XCTAssertTrue(try reader.poll())
    }
    func testLogCreationTruncationAndReplacement() throws {
        let f = try Fixture(), log = f.root.appendingPathComponent("main.log"), reader = try SignInLog(file: log)
        XCTAssertFalse(try reader.poll())
        try Data((String(repeating: "旧", count: 100) + "\n").utf8).write(to: log)
        XCTAssertFalse(try reader.poll())
        try Data("[Auth] Using system browser\n".utf8).write(to: log)
        XCTAssertFalse(try reader.poll()); XCTAssertTrue(reader.sawBrowser)
        try f.fm.moveItem(at: log, to: f.root.appendingPathComponent("rotated.log"))
        try Data("account active and logged in\n".utf8).write(to: log)
        XCTAssertTrue(try reader.poll())
    }

    func testSymlinkedLogStartsAtTargetEnd() throws {
        let f = try Fixture(), real = f.root.appendingPathComponent("real.log"), link = f.root.appendingPathComponent("main.log")
        try Data("旧登录 [Auth] ASWebAuth completed\n".utf8).write(to: real)
        try f.fm.createSymbolicLink(atPath: link.path, withDestinationPath: real.path)
        let reader = try SignInLog(file: link)
        XCTAssertFalse(try reader.poll())
    }
    func testLoginPortUsesInjectedPortAndRecordsChecksWithoutKeepingItOccupied() throws {
        let f = try Fixture(), system = RecordingLoginPortSystem(recorder: SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl")), occupied: [2455])
        let port = LoginPort(port: 2455, system: system)
        XCTAssertFalse(try port.isAvailable())
        system.occupied.remove(2455)
        XCTAssertTrue(try port.isAvailable()); XCTAssertTrue(try port.isAvailable())
        XCTAssertEqual(LoginPort(system: system).port, 1455)
        let log = try String(contentsOf: f.root.appendingPathComponent("calls.jsonl"), encoding: .utf8)
        XCTAssertEqual(log.components(separatedBy: "login-port.probe").count - 1, 3)
        XCTAssertTrue(log.contains("2455"))
    }

    func testLoginProbeSetsReuseBeforeBindAndClosesOnSuccessAndFailure() throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("calls.jsonl"))
        for occupied in [false, true] {
            var reused = false, closed = false
            let system = SocketLoginPortSystem(makeSocket: { 42 }, setOption: { fd, level, option, value in
                recorder.record("socket.option", [String(option)])
                XCTAssertEqual(fd, 42); XCTAssertEqual(level, SOL_SOCKET); XCTAssertEqual(option, SO_REUSEADDR); XCTAssertEqual(value, 1)
                reused = true; return 0
            }, bindAddress: { fd, address in
                XCTAssertEqual(fd, 42); XCTAssertTrue(reused, "TIME_WAIT 只有设置复用后才能重新绑定")
                XCTAssertEqual(address.sin_addr.s_addr, inet_addr("127.0.0.1")); XCTAssertEqual(UInt16(bigEndian: address.sin_port), 2455)
                if occupied { errno = EADDRINUSE; return -1 }; return 0
            }, closeSocket: { _ in closed = true; recorder.record("socket.close") })
            XCTAssertEqual(try system.isAvailable(2455), !occupied); XCTAssertTrue(closed)
        }
        var closed = false
        let failed = SocketLoginPortSystem(makeSocket: { 43 }, setOption: { _, _, _, _ in -1 }, bindAddress: { _, _ in XCTFail("设置失败不能绑定"); return 0 }, closeSocket: { _ in closed = true })
        XCTAssertThrowsError(try failed.isAvailable(2455)); XCTAssertTrue(closed)
    }
}
