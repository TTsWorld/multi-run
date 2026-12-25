// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import AppKit

@MainActor
public protocol InstanceWorkspace: AnyObject {
    var applications: [ApplicationProcess] { get }
    var frontmost: ProcessIdentity? { get }
    func launch(_ plan: LaunchPlan) async throws -> ApplicationProcess
    func activate(_ process: ProcessIdentity)
    func terminate(_ process: ProcessIdentity) -> Bool
    func isAlive(_ process: ProcessIdentity) -> Bool
    func observeChanges(_ changed: @escaping (ApplicationProcess?) -> Void) -> () -> Void
}

public extension InstanceWorkspace {
    func observeChanges(_ changed: @escaping (ApplicationProcess?) -> Void) -> () -> Void { {} }
    func isAlive(_ process: ProcessIdentity) -> Bool {
        process.startedAt != nil && ProcessInspector.identity(pid: process.pid) == process
    }
}

@MainActor
public final class SystemInstanceWorkspace: InstanceWorkspace {
    public init() {}
    public var applications: [ApplicationProcess] { NSWorkspace.shared.runningApplications.map(Self.snapshot) }
    public var frontmost: ProcessIdentity? { NSWorkspace.shared.frontmostApplication.map { Self.snapshot($0).identity } }

    static func snapshot(_ app: NSRunningApplication) -> ApplicationProcess {
        ApplicationProcess(pid: app.processIdentifier, startedAt: ProcessInspector.identity(pid: app.processIdentifier)?.startedAt,
                           bundleIdentifier: app.bundleIdentifier ?? "", bundleURL: app.bundleURL, isTerminated: app.isTerminated)
    }

    public func observeChanges(_ changed: @escaping (ApplicationProcess?) -> Void) -> () -> Void {
        let center = NSWorkspace.shared.notificationCenter
        let tokens = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didActivateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    changed(name == NSWorkspace.didLaunchApplicationNotification ? app.map(Self.snapshot) : nil)
                }
            }
        }
        return { for token in tokens { center.removeObserver(token) } }
    }

    public func launch(_ plan: LaunchPlan) async throws -> ApplicationProcess {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = plan.arguments
        configuration.environment = plan.environment
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: plan.applicationURL, configuration: configuration) { app, error in
                if let error { continuation.resume(throwing: error) }
                else if let app { continuation.resume(returning: app) }
                else { continuation.resume(throwing: MultiRunError(L("系统没有返回客户端进程，请稍后重试。", "macOS didn’t return the client’s process. Try again in a moment."))) }
            }
        }
        return Self.snapshot(app)
    }

    private func application(_ identity: ProcessIdentity) -> NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated,
              isAlive(identity) else { return nil }
        return app
    }

    public func activate(_ process: ProcessIdentity) {
        guard let app = application(process) else { return }
        app.unhide()
        NSApp?.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }

    public func terminate(_ process: ProcessIdentity) -> Bool { application(process)?.terminate() ?? false }
}
