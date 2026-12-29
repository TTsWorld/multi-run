import AppKit

public enum InstanceWorkspaceChange {
    case launched(ApplicationProcess)
    case terminated(ApplicationProcess)
    case other
}

@MainActor
public protocol InstanceWorkspace: AnyObject {
    var applications: [ApplicationProcess] { get }
    var frontmost: ProcessIdentity? { get }
    func launch(_ plan: LaunchPlan) async throws -> ApplicationProcess
    func activate(_ process: ProcessIdentity)
    func terminate(_ process: ProcessIdentity) -> Bool
    func isAlive(_ process: ProcessIdentity) -> Bool
    func hasVisibleWindow(pid: pid_t) -> Bool
    func observeChanges(_ changed: @escaping (InstanceWorkspaceChange) -> Void) -> () -> Void
}

public extension InstanceWorkspace {
    func observeChanges(_ changed: @escaping (InstanceWorkspaceChange) -> Void) -> () -> Void { {} }
    func hasVisibleWindow(pid: pid_t) -> Bool { true }
    func isAlive(_ process: ProcessIdentity) -> Bool {
        process.startedAt != nil && ProcessInspector.identity(pid: process.pid) == process
    }
}

@MainActor
public final class SystemInstanceWorkspace: InstanceWorkspace {
    public init() {}
    public var applications: [ApplicationProcess] { NSWorkspace.shared.runningApplications.map(Self.snapshot) }
    public var frontmost: ProcessIdentity? {
        NSWorkspace.shared.frontmostApplication.flatMap { ProcessInspector.identity(pid: $0.processIdentifier) }
    }
    static func snapshot(_ app: NSRunningApplication) -> ApplicationProcess {
        ApplicationProcess(pid: app.processIdentifier, startedAt: ProcessInspector.identity(pid: app.processIdentifier)?.startedAt,
                           bundleIdentifier: app.bundleIdentifier ?? "", bundleURL: app.bundleURL, isTerminated: app.isTerminated)
    }
    public func observeChanges(_ changed: @escaping (InstanceWorkspaceChange) -> Void) -> () -> Void {
        let center = NSWorkspace.shared.notificationCenter
        let tokens = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didActivateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    switch name {
                    case NSWorkspace.didLaunchApplicationNotification:
                        changed(app.map { .launched(Self.snapshot($0)) } ?? .other)
                    case NSWorkspace.didTerminateApplicationNotification:
                        changed(app.map {
                            .terminated(ApplicationProcess(pid: $0.processIdentifier, startedAt: nil,
                                                           bundleIdentifier: $0.bundleIdentifier ?? "", bundleURL: $0.bundleURL,
                                                           isTerminated: true))
                        } ?? .other)
                    default: changed(.other)
                    }
                }
            }
        }
        return { tokens.forEach(center.removeObserver) }
    }
    public func launch(_ plan: LaunchPlan) async throws -> ApplicationProcess {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = plan.arguments
        configuration.environment = plan.environment
        return try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: plan.applicationURL, configuration: configuration) { app, error in
                DispatchQueue.main.async {
                    if let error { continuation.resume(throwing: error) }
                    else if let app { continuation.resume(returning: Self.snapshot(app)) }
                    else { continuation.resume(throwing: MultiRunError(L("系统没有返回客户端进程，请稍后重试。", "macOS didn’t return the client’s process. Try again in a moment."))) }
                }
            }
        }
    }
    public func hasVisibleWindow(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Double],
                  let width = bounds["Width"], let height = bounds["Height"] else { return false }
            return width > 200 && height > 200
        }
    }
    public func activate(_ process: ProcessIdentity) {
        guard isAlive(process), let app = NSRunningApplication(processIdentifier: process.pid) else { return }
        app.unhide()
        NSApp?.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }
    public func terminate(_ process: ProcessIdentity) -> Bool {
        guard isAlive(process), let app = NSRunningApplication(processIdentifier: process.pid) else { return false }
        return app.terminate()
    }
}
