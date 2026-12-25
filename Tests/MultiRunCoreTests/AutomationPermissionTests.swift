import AppKit
import XCTest
@testable import MultiRunCore

@MainActor
final class AutomationPermissionTests: XCTestCase {
    func testConsentIsRequestedBeforeDeliveringAndRefusalNamesSystemAutomationSetting() async throws {
        for allowed in [true, false] {
            let f = try Fixture(), recorder = SystemCallRecorder(file: f.paths.systemCalls)
            let identity = ProcessIdentity(pid: 999, startedAt: Date(timeIntervalSince1970: 123))
            var requests: [Bool] = [], sent = false
            let system = SystemLinkRelaySystem(identify: { _ in identity }, permission: { _, ask in
                requests.append(ask); recorder.record("automation.permission", [String(ask)])
                return ask ? (allowed ? noErr : OSStatus(errAEEventNotPermitted)) : OSStatus(errAEEventWouldRequireUserConsent)
            }, deliver: { _, _, options in
                XCTAssertEqual(options, .noReply); sent = true; recorder.record("automation.deliver") })
            if allowed { try await system.send(URL(string: "claude://login/callback?token=never-log")!, to: identity) }
            else {
                do { try await system.send(URL(string: "claude://login/callback?token=never-log")!, to: identity); XCTFail("应拒绝未经授权的转交") }
                catch { XCTAssertTrue(error.localizedDescription.contains("系统设置")); XCTAssertTrue(error.localizedDescription.contains("自动化")) }
            }
            XCTAssertEqual(requests, [false, true]); XCTAssertEqual(sent, allowed)
            let effects = try recordedEffects(f.root)
            XCTAssertEqual(effects.map(\.name), allowed ? ["automation.permission", "automation.permission", "automation.deliver"] : ["automation.permission", "automation.permission"])
            XCTAssertFalse(try String(contentsOf: f.paths.systemCalls, encoding: .utf8).contains("never-log"))
        }
    }
    func testPIDReusedDuringPermissionPromptIsNotSentTheLoginLink() async throws {
        let identity = ProcessIdentity(pid: 999, startedAt: Date(timeIntervalSince1970: 123))
        var current = identity, delivered = false
        let system = SystemLinkRelaySystem(identify: { _ in current }, permission: { _, _ in
            current = ProcessIdentity(pid: identity.pid, startedAt: Date(timeIntervalSince1970: 124)); return noErr
        }, deliver: { _, _, options in
                XCTAssertEqual(options, .noReply); delivered = true })
        do { try await system.send(URL(string: "claude://login")!, to: identity); XCTFail("进程身份已改变") } catch {}
        XCTAssertFalse(delivered)
    }
}

extension AutomationPermissionTests {
    func testSystemConsentDoesNotBlockMainThreadAndDeliveryDoesNotWaitForReply() async throws {
        let identity = ProcessIdentity(pid: 999, startedAt: Date(timeIntervalSince1970: 123))
        let entered = expectation(description: "后台正在等待授权"), allowed = DispatchSemaphore(value: 0)
        let system = SystemLinkRelaySystem(identify: { _ in identity }, permission: { _, _ in
            XCTAssertFalse(Thread.isMainThread)
            entered.fulfill()
            guard allowed.wait(timeout: .now() + 2) == .success else { return OSStatus(errAEEventNotPermitted) }
            return noErr
        }, deliver: { _, _, options in XCTAssertTrue(Thread.isMainThread); XCTAssertEqual(options, .noReply) })
        let delivery = Task { try await system.send(URL(string: "claude://login")!, to: identity) }
        await fulfillment(of: [entered], timeout: 1)
        var mainTaskRan = false
        await Task { @MainActor in mainTaskRan = true }.value
        XCTAssertTrue(mainTaskRan)
        allowed.signal(); try await delivery.value
    }
}
