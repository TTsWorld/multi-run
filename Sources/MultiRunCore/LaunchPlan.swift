import Foundation

public struct LaunchPlan: Equatable, Sendable {
    public let applicationURL: URL
    public let arguments: [String]
    public let environment: [String: String]

    public init(profile: Profile, applicationURL: URL, directories: ProfileDirectories) throws {
        self.applicationURL = applicationURL
        guard profile.origin != .system else { arguments = []; environment = [:]; return }
        guard let data = directories.data else { throw MultiRunError(L("分身缺少数据目录，请恢复分身列表后重试。", "The profile has no data folder. Restore the profile list and try again.")) }
        arguments = ["--user-data-dir=\(data.path)"]
        switch profile.client {
        case .claude:
            environment = directories.home.map { ["CLAUDE_CONFIG_DIR": $0.path] } ?? [:]
        case .codex:
            var values = ["CODEX_ELECTRON_USER_DATA_PATH": data.path]
            if let home = directories.home {
                values["CODEX_HOME"] = home.path
                values["CODEX_SQLITE_HOME"] = home.path
            }
            environment = values
        }
    }
}
