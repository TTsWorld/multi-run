import AppKit
import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
private final class FakeMainWindow: MainWindow {
    let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    var isOpen = false
    var isOnScreen = false
    var calls: [String] = []
    init() { window.isReleasedWhenClosed = false }
    func show() { calls.append("show") }
    func showBehind() { calls.append("showBehind") }
    func present(_ presentation: NoticePresentation) { calls.append("present \(presentation)") }
    func hide() { calls.append("hide") }
}

private final class TerminationReplies: NSObject {
    var replies: [Bool] = []
    @objc(replyToApplicationShouldTerminate:) func reply(_ value: Bool) { replies.append(value) }
}

// 只接线，不启动应用，所以没有状态栏图标和真实窗口。
@MainActor
final class AppDelegateTests: XCTestCase {
    private func connected(_ f: AppModelFixture, model: AppModel? = nil, active: @escaping () -> Bool = { false }) throws -> (AppDelegate, FakeMainWindow) {
        let delegate = AppDelegate(store: f.store, options: DevelopmentOptions(environment: ["MULTIRUN_HOME": f.files.root.path]),
                                   managerLock: try f.store.acquireManagerLock())
        let window = FakeMainWindow()
        delegate.connect(model ?? f.model, window: window, isActive: active)
        return (delegate, window)
    }

    func testEachLaunchOutcomeAndTheDockIconReachTheWindow() throws {
        let f = try AppModelFixture(), (delegate, window) = try connected(f)
        delegate.showInitialWindow(.hidden)
        XCTAssertEqual(window.calls, [])
        delegate.showInitialWindow(.front)
        delegate.showInitialWindow(.behind)
        XCTAssertFalse(delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: false))
        XCTAssertEqual(window.calls, ["show", "showBehind", "show"])
    }

    func testNoticesReachTheWindowWithTheCurrentState() async throws {
        let f = try AppModelFixture()
        var active = false
        let (delegate, window) = try connected(f, active: { active })
        func report(_ text: String) async {
            f.model.report(text)
            for _ in 0..<20 { await Task.yield() }
        }
        await report("一")
        active = true
        await report("二")
        window.isOnScreen = true
        await report("三")
        window.isOnScreen = false
        f.model.setPanelOpen(true)
        await report("四")
        XCTAssertEqual(window.calls, ["present orderFront", "present activate", "present none", "present none"])
        withExtendedLifetime(delegate) {}
    }

    func testModelSeesTheWindowThatIsOnScreenEvenWhenItIsNotMain() throws {
        let f = try AppModelFixture()
        var active = false
        let (delegate, window) = try connected(f, active: { active })
        XCTAssertNil(f.model.visibleWindow())
        window.isOpen = true; window.isOnScreen = true
        XCTAssertFalse(window.window.isMainWindow)
        XCTAssertTrue(f.model.visibleWindow() === window.window)
        XCTAssertTrue(f.model.windowStatus() == (true, false))
        active = true
        XCTAssertTrue(f.model.windowStatus() == (true, true))
        withExtendedLifetime(delegate) {}
    }

    func testLosingAndGainingActivationRechecksTheRestart() async throws {
        let f = try AppModelFixture(), r = try UpdateTestRig()
        let model = AppModel(store: f.store, controller: f.controller, relay: nil, locator: f.locator, accountLaunchers: f.launchers, updater: r.updater)
        var active = true
        let (delegate, window) = try connected(f, model: model, active: { active })
        window.isOpen = true
        var terminated = false
        model.onTerminateForUpdate = { terminated = true }
        model.start()
        _ = await r.updater.install(r.release)
        XCTAssertFalse(terminated)
        model.activation = Task {}
        delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        XCTAssertNil(model.activation)
        // 先让刚才排队的那次判断跑完，否则下面的重启可能是它触发的。
        for _ in 0..<50 { await Task.yield() }
        active = false
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(terminated)
        delegate.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
        let deadline = ContinuousClock.now + .seconds(2)
        while !terminated && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(terminated)
        await model.prepareForTermination(isUpdateRestart: true)
    }

    func testQuittingDismissesTheWindowAtOnceAndNothingReopensIt() async throws {
        let f = try AppModelFixture(), (delegate, window) = try connected(f)
        // 只借一个能收回复的对象：真的 NSApplication 收到回复可能让测试进程退出。
        let sender = TerminationReplies()
        XCTAssertEqual(delegate.applicationShouldTerminate(unsafeBitCast(sender, to: NSApplication.self)), .terminateLater)
        XCTAssertEqual(window.calls, ["hide"])
        XCTAssertEqual(sender.replies, [])
        f.model.showWindow()
        XCTAssertFalse(delegate.applicationShouldHandleReopen(.shared, hasVisibleWindows: false))
        XCTAssertEqual(window.calls, ["hide"])
        XCTAssertTrue(f.model.terminating)
        let deadline = ContinuousClock.now + .seconds(10)
        while sender.replies.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(sender.replies, [true])
    }
}
