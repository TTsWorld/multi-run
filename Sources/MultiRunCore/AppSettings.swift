import Foundation

public enum PanelSection: String, Codable, CaseIterable, Sendable { case claude, codex }

public struct AppSettings: Codable, Equatable, Sendable {
    public var loginInOwnWindow: Bool = true
    public var reopenAfterClientUpdate: Bool = true
    public var quitClientsOnExit: Bool = false
    public var launcherApps: Bool = false
    public var launchAtLogin: Bool = false
    public var showCurrentAccount: Bool = true
    public var showRunningCount: Bool = true
    public var colorfulIcon: Bool = true
    public var updateMode: UpdateMode = .ask
    public var skippedUpdateVersion: String? = nil
    public var lastUpdateCheck: Date? = nil
    public var collapsedSections: Set<PanelSection> = []
    public var nextUpdateCheck: Date?
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case nextUpdateCheck, loginInOwnWindow, reopenAfterClientUpdate, quitClientsOnExit, launcherApps, launchAtLogin, showCurrentAccount, showRunningCount, colorfulIcon, updateMode, skippedUpdateVersion, lastUpdateCheck, collapsedSections
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        loginInOwnWindow = try c.decodeIfPresent(Bool.self, forKey: .loginInOwnWindow) ?? true
        reopenAfterClientUpdate = try c.decodeIfPresent(Bool.self, forKey: .reopenAfterClientUpdate) ?? true
        quitClientsOnExit = try c.decodeIfPresent(Bool.self, forKey: .quitClientsOnExit) ?? false
        launcherApps = try c.decodeIfPresent(Bool.self, forKey: .launcherApps) ?? false
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        showCurrentAccount = try c.decodeIfPresent(Bool.self, forKey: .showCurrentAccount) ?? true
        showRunningCount = try c.decodeIfPresent(Bool.self, forKey: .showRunningCount) ?? true
        colorfulIcon = try c.decodeIfPresent(Bool.self, forKey: .colorfulIcon) ?? true
        updateMode = try c.decodeIfPresent(UpdateMode.self, forKey: .updateMode) ?? .ask
        skippedUpdateVersion = try c.decodeIfPresent(String.self, forKey: .skippedUpdateVersion)
        lastUpdateCheck = try c.decodeIfPresent(Date.self, forKey: .lastUpdateCheck)
        // 旧构建记过现在没有的段落名，跳过它们，不能因此把整份设置当成损坏。
        collapsedSections = try c.decodeIfPresent([String].self, forKey: .collapsedSections).map { Set($0.compactMap(PanelSection.init)) } ?? []
        nextUpdateCheck = try c.decodeIfPresent(Date.self, forKey: .nextUpdateCheck)
    }
}
