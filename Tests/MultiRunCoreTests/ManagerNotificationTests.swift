import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class ManagerNotificationTests: XCTestCase {
    func testControlRequestAndReplyUseSameRootIDAndArguments() async throws {
        let f = try Fixture(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.paths.systemCalls))
        var received: [ManagerControlRequest] = []
        let stop = bus.observeRequests(root: f.paths.support) { request in
            received.append(request)
            return ManagerControlReply(request: request, result: "已受理")
        }
        let result = try await bus.request(root: f.paths.support, command: .login, arguments: ["30"])
        XCTAssertEqual(result, "已受理")
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.arguments, ["30"])
        XCTAssertEqual(received.first?.root, f.paths.support.path)
        XCTAssertEqual(ManagerControlRequest(try XCTUnwrap(received.first).userInfo), received.first)
        stop()
        XCTAssertEqual(bus.observerCount, 0)
        let rows = try String(contentsOf: f.paths.systemCalls, encoding: .utf8)
        XCTAssertTrue(rows.contains("manager.control")); XCTAssertTrue(rows.contains("manager.reply"))
    }

    func testControlErrorsPropagateAndConcurrentRequestsCannotTakeEachOthersReply() async throws {
        let f = try Fixture(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.paths.systemCalls))
        let stop = bus.observeRequests(root: f.paths.support) { request in
            if request.command == .login { return ManagerControlReply(request: request, error: "模拟的控制请求失败。") }
            if request.arguments == ["慢"] { try? await Task.sleep(nanoseconds: 20_000_000) }
            return ManagerControlReply(request: request, result: request.arguments.joined())
        }
        defer { stop() }
        async let slow = bus.request(root: f.paths.support, command: .update, arguments: ["慢"])
        async let fast = bus.request(root: f.paths.support, command: .update, arguments: ["快"])
        let values = try await [slow, fast]
        XCTAssertEqual(values, ["慢", "快"])
        do { _ = try await bus.request(root: f.paths.support, command: .login); XCTFail("应返回内部错误") }
        catch { XCTAssertEqual(error.localizedDescription, "模拟的控制请求失败。") }
        XCTAssertEqual(bus.observerCount, 1)
    }

    func testDifferentRootsAndMissingManagerTimeOutAndReleaseObservers() async throws {
        let f = try Fixture(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.paths.systemCalls))
        var called = 0
        let stop = bus.observeRequests(root: f.root.appendingPathComponent("other")) { request in called += 1; return ManagerControlReply(request: request) }
        do { _ = try await bus.request(root: f.paths.support, command: .show, timeout: 0.02); XCTFail("应超时") }
        catch { XCTAssertTrue(error.localizedDescription.contains("5 秒")) }
        XCTAssertEqual(called, 0)
        XCTAssertEqual(bus.observerCount, 1)
        stop()
        XCTAssertEqual(bus.observerCount, 0)
    }

    func testSecondLaunchShowUsesTheControlChannelAndCorrectRoot() async throws {
        let f = try Fixture(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.paths.systemCalls))
        var shown = 0
        let stop = bus.observeRequests(root: f.paths.support) { request in
            XCTAssertEqual(request.command, .show); XCTAssertTrue(request.arguments.isEmpty)
            shown += 1; return ManagerControlReply(request: request)
        }
        bus.showWindow(root: f.paths.support)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(shown, 1)
        stop()
    }

    func testWrongReplyIDIsIgnoredAndCancellationRemovesReplyObserver() async throws {
        let f = try Fixture(), bus = RecordingManagerNotifications(recorder: SystemCallRecorder(file: f.paths.systemCalls))
        let stop = bus.observeRequests(root: f.paths.support) { request in
            let unrelated = ManagerControlRequest(root: f.paths.support, command: .show)
            bus.reply(ManagerControlReply(request: unrelated, result: "错误的回复"))
            return ManagerControlReply(request: request, result: "正确的回复")
        }
        let result = try await bus.request(root: f.paths.support, command: .show)
        XCTAssertEqual(result, "正确的回复")
        stop()
        let waiting = Task { try await bus.request(root: f.paths.support, command: .login) }
        for _ in 0..<30 { await Task.yield() }
        waiting.cancel()
        do { _ = try await waiting.value; XCTFail("应取消等待") } catch is CancellationError {} catch { XCTFail(error.localizedDescription) }
        XCTAssertEqual(bus.observerCount, 0)
    }
}
