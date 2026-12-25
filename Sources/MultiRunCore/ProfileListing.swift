import Foundation

public struct ProfileListing: Encodable, Sendable {
    public let profile: Profile
    public let state: InstanceState
    public let pid: pid_t?
    public let dataDirectory: String?
    public let application: ClientApplication?
    public let homeDirectory: String?

    public init(profile: Profile, state: InstanceState, pid: pid_t?, dataDirectory: String?, application: ClientApplication?, homeDirectory: String? = nil) {
        self.profile = profile
        self.state = state
        self.pid = pid
        self.dataDirectory = dataDirectory
        self.application = application
        self.homeDirectory = homeDirectory
    }

    private enum CodingKeys: String, CodingKey { case name, state, pid, dataDirectory, homeDirectory, applicationPath, bundleIdentifier }
    public func encode(to encoder: Encoder) throws {
        try profile.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        // 盖掉存盘用的名字，输出显示的名字。
        try container.encode(profile.name, forKey: .name)
        try container.encode(state, forKey: .state)
        try container.encode(pid, forKey: .pid)
        try container.encode(dataDirectory, forKey: .dataDirectory)
        try container.encode(homeDirectory, forKey: .homeDirectory)
        try container.encode(application?.url.path, forKey: .applicationPath)
        try container.encode(application?.bundleIdentifier, forKey: .bundleIdentifier)
    }
}
