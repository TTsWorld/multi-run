import Foundation
import Darwin

public struct DevelopmentOptions: Sendable {
    public let applicationURL: URL
    public let updateEnvironment: [String: String]
    // 换语言后重新打开时原样带给新进程。
    public let environment: [String: String]
    public let language: AppLanguage?
    public let realUpdateTesting: Bool
    public let root: URL?
    public let quiet: Bool
    public let applications: [ClientKind: URL]
    public var isIsolated: Bool { root != nil }
    public let updateFeed: URL
    public let updatePublicKey: String?
    public var disablesLinkRelay: Bool { applications[.claude] != nil }

    public init(environment: [String: String] = [:], publicKey: String? = nil, applicationURL: URL = ApplicationBundle.url) {
        self.applicationURL = applicationURL
        updateEnvironment = environment.filter { ["MULTIRUN_HOME", "MULTIRUN_QUIET", "MULTIRUN_LANGUAGE", "MULTIRUN_UPDATE_FEED", "MULTIRUN_UPDATE_KEY"].contains($0.key) }
        root = environment["MULTIRUN_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        quiet = root != nil && environment["MULTIRUN_QUIET"] == "1"
        language = root == nil ? nil : environment["MULTIRUN_LANGUAGE"].flatMap(AppLanguage.init)
        self.environment = environment.filter { $0.key.hasPrefix("MULTIRUN_") }
        var apps: [ClientKind: URL] = [:]
        for client in ClientKind.allCases {
            if let value = environment["MULTIRUN_\(client.rawValue.uppercased())_APP"], !value.isEmpty {
                apps[client] = URL(fileURLWithPath: value)
            }
        }
        applications = apps
        let configuration = UpdateConfiguration(publicKey: publicKey ?? UpdateConfiguration.embeddedKey(in: Bundle(url: applicationURL)), target: applicationURL, environment: updateEnvironment)
        updateFeed = configuration.feed
        let key = configuration.publicKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        updatePublicKey = key?.isEmpty == false ? key : nil
        realUpdateTesting = configuration.developmentRoot != nil && configuration.hasKey
            && environment["MULTIRUN_UPDATE_KEY"] != nil && environment["MULTIRUN_UPDATE_FEED"] != nil
            && ["http", "https"].contains(configuration.feed.scheme ?? "") && configuration.feed.host != nil

    }
}

public enum LaunchEnvironment {
    public static func isAllowed(_ key: String) -> Bool {
        ["HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "LANG", "SSH_AUTH_SOCK",
         "COMMAND_MODE", "__CF_USER_TEXT_ENCODING"].contains(key) || key.hasPrefix("LC_")
    }

    @discardableResult
    public static func prepareCommand(_ command: String?, environment: () -> [String: String] = { ProcessInfo.processInfo.environment },
                                      unset: (String) -> Void = { unsetenv($0) }) -> DevelopmentOptions {
        if ["open", "login", "signin", "duplicate", "dup"].contains(command ?? "") { return prepareProcess(environment: environment, unset: unset) }
        return DevelopmentOptions(environment: environment())
    }

    @discardableResult
    public static func prepareProcess(environment: () -> [String: String] = { ProcessInfo.processInfo.environment },
                                      unset: (String) -> Void = { unsetenv($0) }) -> DevelopmentOptions {
        let environment = environment()
        let options = DevelopmentOptions(environment: environment)
        for key in environment.keys where !isAllowed(key) { unset(key) }
        return options
    }
}
