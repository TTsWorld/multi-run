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
        if !cache.checked.contains(client) {
            cache.applications[client] = locate(client)
            cache.checked.insert(client)
        }
        return cache.applications[client]
    }
    private func locate(_ client: ClientKind) -> ClientApplication? {
        let spec = ClientSpec(client)
        func inspect(_ url: URL, override: Bool = false) -> ClientApplication? {
            guard Self.isApplication(url), let id = Self.info(url)?["CFBundleIdentifier"] as? String,
                  !id.isEmpty, override || id == spec.bundleIdentifier else { return nil }
            return ClientApplication(url: url, bundleIdentifier: id)
        }
        if let url = options.applications[client] { return inspect(url, override: true) }
        let names = client == .codex ? [spec.applicationName, "Codex.app"] : [spec.applicationName]
        for directory in [applications, home.appendingPathComponent("Applications")] {
            let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for name in names {
                if let found = inspect(directory.appendingPathComponent(name)) { return found }
                for url in children.sorted(by: { $0.path < $1.path }) where url.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame {
                    if let found = inspect(url) { return found }
                }
            }
        }
        guard let url = registered(spec.bundleIdentifier) else { return nil }
        let support = FileSafety.realPath(home.appendingPathComponent("Library/Application Support"))
        let path = FileSafety.realPath(url)
        guard path != support, !path.hasPrefix(support + "/") else { return nil }
        return inspect(url)
    }

    static func info(_ app: URL) -> [String: Any]? {
        // 不用 Bundle：它会缓存，客户端更新后还读到旧版本。
        let plist = app.appendingPathComponent("Contents", isDirectory: true).appendingPathComponent("Info.plist")
        return (try? NSDictionary(contentsOf: plist, error: ())) as? [String: Any]
    }
    static func versionStamp(_ info: [String: Any]) -> String {
        ["CFBundleShortVersionString", "CFBundleVersion"].map { key in info[key].map { "\($0)" } ?? "" }.joined(separator: "-")
    }

    private static func isApplication(_ app: URL) -> Bool {
        guard app.pathExtension.lowercased() == "app",
              let executable = info(app)?["CFBundleExecutable"] as? String,
              !executable.isEmpty, !executable.contains("/"), executable != ".", executable != ".." else { return false }
        let file = app.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable)
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: file.path, isDirectory: &directory)
            && !directory.boolValue && FileManager.default.isExecutableFile(atPath: file.path)
    }
}
