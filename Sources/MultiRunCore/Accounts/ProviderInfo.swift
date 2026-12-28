import Foundation
import Darwin

// 分身设置里的服务商三项，从设置目录的配置文件读，只读不写，不碰凭证文件。
// 结果里只有名称、地址和变量名，不带任何密钥的值。
public struct ProviderInfo: Equatable, Sendable {
    public enum Service: Equatable, Sendable {
        // 客户端自家的服务：OpenAI 或 Anthropic。
        case official
        case bedrock, vertex
        // Codex 带名称，Claude 只知道改过地址。
        case custom(String?)
        case unreadable
    }
    public enum Address: Equatable, Sendable { case official, url(String), notSet, unreadable }
    public enum Key: Equatable, Sendable { case notNeeded, notSet, variable(String), unreadable }

    public let service: Service
    public let address: Address
    public let key: Key

    init(service: Service, address: Address, key: Key) {
        self.service = service; self.address = address; self.key = key
    }
    public static let unreadable = ProviderInfo(service: .unreadable, address: .unreadable, key: .unreadable)

    static let sizeLimit = 1 << 20

    public static func read(client: ClientKind, home: URL) -> ProviderInfo {
        let file = home.appendingPathComponent(client == .claude ? "settings.json" : "config.toml")
        switch contents(of: file) {
        case .missing: return client == .claude ? claude([:]) : codex("")
        case .unreadable: return .unreadable
        case .data(let data):
            if client == .codex { return String(data: data, encoding: .utf8).map(codex) ?? .unreadable }
            guard let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreadable }
            return claude(settings)
        }
    }

    private enum Contents { case missing, unreadable, data(Data) }
    private static func contents(of file: URL) -> Contents {
        // 不阻塞地打开，碰上管道之类的不会卡住。链接照客户端的读法跟过去。
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ENOENT ? .missing : .unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= sizeLimit,
              let data = try? handle.read(upToCount: sizeLimit + 1) ?? Data(), data.count <= sizeLimit else { return .unreadable }
        return .data(data)
    }

    private static func codex(_ text: String) -> ProviderInfo {
        guard let toml = TOMLTables(text) else { return .unreadable }
        // 键不在是 .some(nil)；在但不是字符串，或者上一级不是表，说明读不懂，是 nil。
        func string(_ path: [String]) -> String?? {
            guard (1..<path.count).allSatisfy({ [nil, .table].contains(toml.values[Array(path.prefix($0))]) }) else { return nil }
            switch toml.values[path] {
            case .string(let value): return .some(value)
            case nil: return toml.contains(path) ? nil : .some(nil)
            case .table, .other: return nil
            }
        }
        guard let profile = string(["profile"]), var id = string(["model_provider"]) else { return .unreadable }
        if let profile {
            guard let override = string(["profiles", profile, "model_provider"]) else { return .unreadable }
            id = override ?? id
        }
        let provider = id ?? "openai"
        // 内置的 openai 不能用 [model_providers.openai] 改写，只认 openai_base_url。
        if provider == "openai" {
            guard let base = string(["openai_base_url"]) else { return .unreadable }
            guard let base, !base.isEmpty else { return ProviderInfo(service: .official, address: .official, key: .notNeeded) }
            return ProviderInfo(service: .official, address: sanitized(base), key: .notSet)
        }
        let table = ["model_providers", provider]
        guard let name = string(table + ["name"]), let base = string(table + ["base_url"]),
              let variable = string(table + ["env_key"]) else { return .unreadable }
        let key: Key
        if let variable, !variable.isEmpty {
            // 不像变量名的多半是把密钥直接填进来了，不能显示。
            key = variable.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil ? .variable(variable) : .unreadable
        } else { key = .notSet }
        return ProviderInfo(service: .custom(name.flatMap { $0.isEmpty ? nil : $0 } ?? provider),
                            address: base.flatMap { $0.isEmpty ? nil : sanitized($0) } ?? .notSet, key: key)
    }

    private static func claude(_ settings: [String: Any]) -> ProviderInfo {
        var environment: [String: Any] = [:]
        if let value = settings["env"] {
            guard let object = value as? [String: Any] else { return .unreadable }
            environment = object
        }
        func text(_ name: String) -> String? { (environment[name] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        // 和 Claude Code 判断开关的写法一致。
        func enabled(_ name: String) -> Bool {
            if let value = environment[name] as? String { return ["1", "true", "yes", "on"].contains(value.lowercased()) }
            return (environment[name] as? NSNumber)?.boolValue == true
        }
        let service: Service, override: String?
        if enabled("CLAUDE_CODE_USE_BEDROCK") { service = .bedrock; override = text("ANTHROPIC_BEDROCK_BASE_URL") }
        else if enabled("CLAUDE_CODE_USE_VERTEX") { service = .vertex; override = text("ANTHROPIC_VERTEX_BASE_URL") }
        else {
            override = text("ANTHROPIC_BASE_URL")
            service = override == nil ? .official : .custom(nil)
        }
        let key: Key
        if let name = ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY"].first(where: { text($0) != nil }) { key = .variable(name) }
        else if (settings["apiKeyHelper"] as? String)?.isEmpty == false { key = .variable("apiKeyHelper") }
        else { key = service == .official ? .notNeeded : .notSet }
        return ProviderInfo(service: service, address: override.map(sanitized) ?? .official, key: key)
    }

    // 地址里的用户名、密码、查询参数和片段可能带密钥，去掉；认不出主机的整个不显示。
    static func sanitized(_ text: String) -> Address {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme != nil, parts.host?.isEmpty == false else { return .unreadable }
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        return parts.string.map(Address.url) ?? .unreadable
    }
}
