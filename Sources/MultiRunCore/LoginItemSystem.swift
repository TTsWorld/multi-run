import Foundation
import ServiceManagement

@MainActor
public protocol LoginItemSystem: AnyObject {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

@MainActor
public final class SystemLoginItem: LoginItemSystem {
    public init() {}
    public var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    public func setEnabled(_ enabled: Bool) throws {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { throw MultiRunError(L("无法修改登录时启动：\(error.localizedDescription) 请检查系统设置的“登录项”。", "Couldn’t change Open at login: \(error.localizedDescription) Check Login Items in System Settings.")) }
        if enabled && SMAppService.mainApp.status == .requiresApproval {
            throw MultiRunError(L("请在系统设置的“通用 → 登录项”中允许 Multi-run。", "Allow Multi-run in System Settings → General → Login Items."))
        }
    }
}

@MainActor
public final class RecordingLoginItem: LoginItemSystem {
    public private(set) var isEnabled = false
    private let recorder: SystemCallRecorder
    public init(recorder: SystemCallRecorder) { self.recorder = recorder }
    public func setEnabled(_ enabled: Bool) throws { recorder.record("loginItem.setEnabled", [String(enabled)]); isEnabled = enabled }
}
