import AppKit

public struct ClientSpec: Sendable {
    public static let officialApplicationNames: Set<String> = ["claude.app", "chatgpt.app", "codex.app"]
    public static func isOfficialApplicationName(_ name: String) -> Bool {
        let name = name.lowercased()
        return officialApplicationNames.contains(name.hasSuffix(".app") ? name : name + ".app")
    }
    public let kind: ClientKind
    public var title: String { kind == .claude ? "Claude" : "Codex" }
    public var bundleIdentifier: String { kind == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex" }
    public var applicationName: String { kind == .claude ? "Claude.app" : "ChatGPT.app" }
    public var command: String { kind.rawValue }
    public var homeVariable: String { kind == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME" }
    public init(_ kind: ClientKind) { self.kind = kind }
}

public struct ClientApplication: Equatable, Sendable {
    public let url: URL
    public let bundleIdentifier: String
    public init(url: URL, bundleIdentifier: String) { self.url = url; self.bundleIdentifier = bundleIdentifier }
}

public struct ClientLocator {
    private let options: DevelopmentOptions
    private let home: URL
    private let applications: URL
    private let registered: (String) -> URL?

    private final class Cache {
        var checked: Set<ClientKind> = []
        var applications: [ClientKind: ClientApplication] = [:]
    }
    private let cache = Cache()
    public func refresh() { cache.checked.removeAll(); cache.applications.removeAll() }

    public init(options: DevelopmentOptions = DevelopmentOptions(),
                home: URL? = nil,
                applications: URL = URL(fileURLWithPath: "/Applications"),
                registered: @escaping (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) {
        self.options = options
        self.home = home ?? MultiRunPaths(override: options.root).userHome
        self.applications = applications
        self.registered = registered
    }

    public func find(_ client: ClientKind) -> ClientApplication? {
        if cache.checked.insert(client).inserted { cache.applications[client] = locate(client) }
        return cache.applications[client]
    }
    private func locate(_ client: ClientKind) -> ClientApplication? {
        let spec = ClientSpec(client)
        if let override = options.applications[client] {
            guard let id = Self.info(override)?["CFBundleIdentifier"] as? String, !id.isEmpty,
                  Self.isApplication(override) else { return nil }
            return ClientApplication(url: override, bundleIdentifier: id)
        }
        let candidates = [applications.appendingPathComponent(spec.applicationName),
                          home.appendingPathComponent("Applications/\(spec.applicationName)")]
        for url in candidates where Self.isApplication(url) {
            if Self.info(url)?["CFBundleIdentifier"] as? String == spec.bundleIdentifier {
                return ClientApplication(url: url, bundleIdentifier: spec.bundleIdentifier)
            }
        }
        if let url = registered(spec.bundleIdentifier), Self.isApplication(url),
           Self.info(url)?["CFBundleIdentifier"] as? String == spec.bundleIdentifier {
            let support = home.appendingPathComponent("Library/Application Support")
            var parent = url.deletingLastPathComponent()
            while parent.path != "/" {
                if FileSafety.samePath(parent, support) { return nil }
                let next = parent.deletingLastPathComponent()
                if next.path == parent.path { break }
                parent = next
            }
            return ClientApplication(url: url, bundleIdentifier: spec.bundleIdentifier)
        }
        return nil
    }

    static func info(_ app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
    static func versionStamp(_ info: [String: Any]) -> String { "\(info["CFBundleShortVersionString"] ?? "")-\(info["CFBundleVersion"] ?? "")" }

    private static func isApplication(_ app: URL) -> Bool {
        guard app.pathExtension.lowercased() == "app", let name = info(app)?["CFBundleExecutable"] as? String,
              !name.contains("/"), !name.isEmpty else { return false }
        return FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(name)").path)
    }
}
