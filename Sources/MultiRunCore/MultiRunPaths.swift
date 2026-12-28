import Foundation

public struct MultiRunPaths: Sendable {
    public let support: URL
    public let profiles: URL
    public let userHome: URL
    public let launchers: URL
    public let logs: URL
    public let isolatedRoot: URL?
    public var isIsolated: Bool { isolatedRoot != nil }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, override: URL? = nil) {
        isolatedRoot = override?.standardizedFileURL
        userHome = (override?.appendingPathComponent("user") ?? home).standardizedFileURL
        support = (override?.appendingPathComponent("support") ?? home.appendingPathComponent("Library/Application Support/MultiRun")).standardizedFileURL
        profiles = (override?.appendingPathComponent("profiles") ?? home.appendingPathComponent(".multi-run")).standardizedFileURL
        launchers = (override?.appendingPathComponent("Applications") ?? home.appendingPathComponent("Applications/Multi-run")).standardizedFileURL
        logs = (override?.appendingPathComponent("Logs") ?? home.appendingPathComponent("Library/Logs")).standardizedFileURL
    }

    public init(support: URL, profiles: URL, userHome: URL) {
        self.support = support.standardizedFileURL
        self.profiles = profiles.standardizedFileURL
        self.userHome = userHome.standardizedFileURL
        launchers = userHome.appendingPathComponent("Applications/Multi-run")
        logs = userHome.appendingPathComponent("Library/Logs")
        isolatedRoot = nil
    }

    public var catalog: URL { support.appendingPathComponent("profiles.json") }
    public var settings: URL { support.appendingPathComponent("settings.json") }
    public var lastLaunched: URL { support.appendingPathComponent("last-launched.json") }
    public var updates: URL { support.appendingPathComponent("Updates") }
    public var updateLock: URL { support.appendingPathComponent("update.lock") }
    public var runtimes: URL { support.appendingPathComponent("Runtimes.noindex") }
    public var locks: URL { support.appendingPathComponent("locks") }
    public var log: URL { logs.appendingPathComponent("MultiRun.log") }
    public var systemCalls: URL { (isolatedRoot ?? support).appendingPathComponent("system-calls.jsonl") }
    public func defaultDirectories(for client: ClientKind) -> ProfileDirectories {
        ProfileDirectories(data: userHome.appendingPathComponent(client == .claude ? "Library/Application Support/Claude" : "Library/Application Support/Codex"),
                           home: userHome.appendingPathComponent(client == .claude ? ".claude" : ".codex"))
    }
}
