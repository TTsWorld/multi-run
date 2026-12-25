import Foundation

public enum ClientKind: String, Codable, CaseIterable, Sendable {
    case claude, codex
}

public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public enum Origin: String, Codable, Sendable { case system, managed, imported }
    public let id: UUID
    public let client: ClientKind
    public let origin: Origin
    private var storedName: String
    // 默认那一项没改过名时存的还是叫法本身，显示时跟着语言。
    public var name: String {
        get { origin == .system && Self.isDefaultName(storedName) ? L("默认", "Default") : storedName }
        set { storedName = newValue }
    }
    public var color: Int
    public let folder: String?
    public let importedData: String?
    public let importedHome: String?
    public var opensAtLaunch: Bool
    public var launcherName: String?
    public var group: GroupReference?
    // 要不要启动器，nil 跟随设置里的总开关。
    public var launcher: Bool?

    public init(id: UUID = UUID(), client: ClientKind, origin: Origin, name: String,
                color: Int = 0, folder: String? = nil, importedData: String? = nil, importedHome: String? = nil,
                opensAtLaunch: Bool = false, launcherName: String? = nil, group: GroupReference? = nil, launcher: Bool? = nil) {
        self.id = id
        self.client = client
        self.origin = origin
        self.storedName = name
        self.color = color
        self.folder = folder
        self.importedData = importedData
        self.importedHome = importedHome
        self.opensAtLaunch = opensAtLaunch
        self.launcherName = launcherName
        self.group = group
        self.launcher = launcher
    }

    private enum CodingKeys: String, CodingKey {
        case id, client, origin, storedName = "name", color, folder, importedData, importedHome, opensAtLaunch, launcherName, group, launcher
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        client = try c.decode(ClientKind.self, forKey: .client)
        origin = try c.decode(Origin.self, forKey: .origin)
        storedName = try c.decode(String.self, forKey: .storedName)
        color = try c.decodeIfPresent(Int.self, forKey: .color) ?? 0
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        importedData = try c.decodeIfPresent(String.self, forKey: .importedData)
        importedHome = try c.decodeIfPresent(String.self, forKey: .importedHome)
        opensAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .opensAtLaunch) ?? false
        launcherName = try c.decodeIfPresent(String.self, forKey: .launcherName)
        group = try c.decodeIfPresent(GroupReference.self, forKey: .group)
        launcher = try c.decodeIfPresent(Bool.self, forKey: .launcher)
    }

    public static func system(_ client: ClientKind) -> Profile {
        Profile(id: UUID(uuidString: client == .claude
                         ? "00000000-0000-0000-0000-000000000001"
                         : "00000000-0000-0000-0000-000000000002")!,
                client: client, origin: .system, name: L("默认", "Default", in: .chinese))
    }

    // 两种语言的叫法都要认得，换语言后仍然有效。
    public static func isDefaultName(_ name: String) -> Bool {
        AppLanguage.allCases.contains { name.caseInsensitiveCompare(L("默认", "Default", in: $0)) == .orderedSame }
    }
    public static func isReservedName(_ name: String) -> Bool {
        isDefaultName(name) || AppLanguage.allCases.contains { name.caseInsensitiveCompare(L("默认账号", "Default account", in: $0)) == .orderedSame }
    }

    public var initial: String { String(name.prefix(1)).uppercased() }
    public var qualifiedName: String { "\(client.rawValue)/\(origin == .system ? "default" : name)" }
    // 界面、面板和命令行的同一个顺序：先按客户端，再按分组归到一起（没分组、默认账号、自建分组按创建先后），同组按列表里存的先后。
    public static func panelOrder(_ profiles: [Profile], groups: [ProfileGroup]) -> [Profile] {
        let references: [GroupReference?] = [nil, .defaultAccount] + groups.map { .group($0.id) }
        return ClientKind.allCases.flatMap { client in
            references.flatMap { reference in profiles.filter { $0.client == client && $0.group == reference } }
        }
    }
    public static func folderName(client: ClientKind, id: UUID) -> String {
        "\(client.rawValue)-\(id.uuidString.prefix(8).lowercased())"
    }
}

public struct ProfileDirectories: Equatable, Sendable {
    public let data: URL?
    public let home: URL?
    public init(data: URL?, home: URL?) { self.data = data; self.home = home }
}

public struct MultiRunError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum GroupReference: Codable, Hashable, Sendable {
    case defaultAccount, group(UUID)
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let value = try c.decode(String.self)
        if value == "default" { self = .defaultAccount }
        else if let id = UUID(uuidString: value) { self = .group(id) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: L("分组 ID 无效", "Invalid group ID")) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .defaultAccount: try c.encode("default")
        case .group(let id): try c.encode(id.uuidString)
        }
    }
}

public struct ProfileGroup: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let client: ClientKind
    public var name: String
    public init(id: UUID = UUID(), client: ClientKind, name: String) {
        self.id = id; self.client = client; self.name = name
    }
}
