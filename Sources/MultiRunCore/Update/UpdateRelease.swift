import Foundation
import CryptoKit

public enum UpdateMode: String, Codable, CaseIterable, Sendable {
    case automatic, ask, off
    public var title: String {
        switch self {
        case .automatic: return L("自动", "Automatic")
        case .ask: return L("先询问", "Ask first")
        case .off: return L("关闭", "Off")
        }
    }
}

public struct UpdatePreferences: Codable, Equatable, Sendable {
    public var mode: UpdateMode = .ask
    public var skippedVersion: String?
    public var nextCheck: Date?
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case mode, skippedVersion, nextCheck
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decodeIfPresent(UpdateMode.self, forKey: .mode) ?? .ask
        skippedVersion = try values.decodeIfPresent(String.self, forKey: .skippedVersion)
        nextCheck = try values.decodeIfPresent(Date.self, forKey: .nextCheck)
    }
}

public struct UpdateConfiguration: Sendable {
    public static let repository = "TTsWorld/multi-run"
    public static let downloadPage = URL(string: "https://github.com/TTsWorld/multi-run/releases/latest")!
    public static let latestFeed = URL(string: "https://api.github.com/repos/TTsWorld/multi-run/releases/latest")!
    public let feed: URL
    public let publicKey: String?
    public let developmentRoot: URL?

    public init(publicKey: String?, target: URL, environment: [String: String] = [:]) {
        let root = environment["MULTIRUN_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        developmentRoot = root.flatMap { Self.contains(target, in: $0) ? $0.standardizedFileURL : nil }
        feed = developmentRoot.flatMap { _ in environment["MULTIRUN_UPDATE_FEED"].flatMap(URL.init(string:)) } ?? Self.latestFeed
        self.publicKey = (developmentRoot == nil ? publicKey : environment["MULTIRUN_UPDATE_KEY"] ?? publicKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func contains(_ target: URL, in root: URL) -> Bool {
        let parent = FileSafety.realPath(root), path = FileSafety.realPath(target)
        return path != parent && path.hasPrefix(parent == "/" ? "/" : parent + "/")
    }

    public var hasKey: Bool { publicKey.flatMap(UpdateSignature.key) != nil }
    public static func embeddedKey(in bundle: Bundle? = Bundle(url: ApplicationBundle.url)) -> String? {
        (bundle?.object(forInfoDictionaryKey: "MRUpdatePublicKey") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func trustsAsset(_ url: URL, name: String, version: String) -> Bool {
        guard UpdateVersion.valid(version), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return false }
        let encoded = parts.percentEncodedPath.lowercased()
        guard !encoded.contains("%2e"), !encoded.contains("%2f"), !encoded.contains("%5c"),
              !parts.path.contains("\\"), !parts.path.split(separator: "/").contains("..") else { return false }
        if developmentRoot != nil, feed.scheme == "http", ["localhost", "127.0.0.1", "::1", "[::1]"].contains(feed.host ?? "") {
            return url.scheme == feed.scheme && url.host == feed.host && url.port == feed.port &&
                !parts.path.hasSuffix("/") && parts.path.split(separator: "/").last.map(String.init) == name
        }
        guard url.scheme == "https", url.host == "github.com", url.port == nil else { return false }
        let prefix = "https://github.com/\(Self.repository)/releases/download/"
        return url.absoluteString == prefix + version + "/" + name || url.absoluteString == prefix + "v" + version + "/" + name
    }
}

public struct UpdateRelease: Equatable, Sendable {
    public let version: String
    public let archive: URL, signature: URL
    public let notes: String
    public let declaredSize: Int
    public init(version: String, archive: URL, signature: URL, notes: String = "", declaredSize: Int = 0) {
        self.version = version; self.archive = archive; self.signature = signature
        self.notes = notes; self.declaredSize = declaredSize
    }

    private struct Feed: Decodable {
        struct Asset: Decodable {
            let name: String, browser_download_url: URL, size: Int
        }
        let tag_name: String, body: String?, draft: Bool?, prerelease: Bool?, assets: [Asset]
    }

    public static func parse(_ data: Data, configuration: UpdateConfiguration) throws -> UpdateRelease? {
        guard let feed = try? JSONDecoder().decode(Feed.self, from: data) else {
            throw MultiRunError(L("更新信息格式无效，请稍后重试或打开下载页。", "The update information isn’t valid. Try again later or open the download page."))
        }
        guard feed.draft != true, feed.prerelease != true else { return nil }
        let version = feed.tag_name.hasPrefix("v") ? String(feed.tag_name.dropFirst()) : feed.tag_name
        guard UpdateVersion.valid(version), !version.contains("-") else {
            throw MultiRunError(L("更新的版本号无效，请打开下载页检查。", "The update’s version number isn’t valid. Check the download page."))
        }
        let name = "MultiRun-\(version).zip"
        guard let archive = feed.assets.first(where: { $0.name == name }),
              let signature = feed.assets.first(where: { $0.name == name + ".sig" }) else {
            throw MultiRunError(L("这个版本缺少更新包或签名，请打开下载页。", "This version is missing its update package or signature. Open the download page."))
        }
        guard configuration.trustsAsset(archive.browser_download_url, name: archive.name, version: version),
              configuration.trustsAsset(signature.browser_download_url, name: signature.name, version: version) else {
            throw MultiRunError(L("更新地址不属于 TTsWorld/multi-run，已停止下载。", "The update address doesn’t belong to TTsWorld/multi-run, so the download was stopped."))
        }
        guard archive.size > 0, archive.size <= Updater.maxArchiveSize else {
            throw MultiRunError(L("更新压缩包超过 128 MB 或大小无效，已停止下载。", "The update archive is over 128 MB or has an invalid size, so the download was stopped."))
        }
        return Self(version: version, archive: archive.browser_download_url, signature: signature.browser_download_url,
                    notes: feed.body ?? "", declaredSize: archive.size)
    }
}

public enum UpdateVersion {
    private struct Parsed {
        let numbers: [Int]
        let prerelease: Bool
    }
    private static func parse(_ value: String) -> Parsed? {
        guard value.range(of: #"\A[0-9]+(?:\.[0-9]+){0,3}(?:-[a-zA-Z0-9][a-zA-Z0-9.-]*)?\z"#, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: "-", maxSplits: 1)
        let digits = parts[0].split(separator: ".")
        let numbers = digits.compactMap { Int($0) }
        guard numbers.count == digits.count else { return nil }
        return Parsed(numbers: numbers + Array(repeating: 0, count: 4 - numbers.count), prerelease: parts.count == 2)
    }
    public static func valid(_ value: String) -> Bool { parse(value) != nil }
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = parse(candidate), let b = parse(current) else { return false }
        if a.numbers != b.numbers { return b.numbers.lexicographicallyPrecedes(a.numbers) }
        return !a.prerelease && b.prerelease
    }
}

public enum UpdateSignature {
    fileprivate static func key(_ text: String) -> Curve25519.Signing.PublicKey? {
        guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: data)
    }
    public static func verify(_ archive: Data, signature: Data, publicKey: String) -> Bool {
        guard let key = key(publicKey), let text = String(data: signature, encoding: .utf8),
              let bytes = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return key.isValidSignature(bytes, for: archive)
    }
}
