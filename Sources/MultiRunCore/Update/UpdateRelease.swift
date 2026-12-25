// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import CryptoKit

public enum UpdateMode: String, Codable, CaseIterable, Sendable {
    case automatic, ask, off
    public var title: String { switch self { case .automatic: return L("自动", "Automatic"); case .ask: return L("先询问", "Ask first"); case .off: return L("关闭", "Off") } }
}
public struct UpdatePreferences: Codable, Equatable, Sendable {
    public var mode: UpdateMode = .ask
    public var skippedVersion: String?
    public var nextCheck: Date?
    public init() {}
    private enum CodingKeys: String, CodingKey { case mode, skippedVersion, nextCheck }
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
        if let root, FileSafety.realPath(target).hasPrefix(FileSafety.realPath(root) + "/") { developmentRoot = root }
        else { developmentRoot = nil }
        if developmentRoot != nil {
            feed = environment["MULTIRUN_UPDATE_FEED"].flatMap(URL.init(string:)) ?? Self.latestFeed
            self.publicKey = environment["MULTIRUN_UPDATE_KEY"] ?? publicKey
        } else { feed = Self.latestFeed; self.publicKey = publicKey }
    }
    public var hasKey: Bool {
        guard let publicKey, let raw = Data(base64Encoded: publicKey.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return (try? Curve25519.Signing.PublicKey(rawRepresentation: raw)) != nil
    }
    public static func embeddedKey(in bundle: Bundle? = Bundle(url: ApplicationBundle.url)) -> String? { bundle?.object(forInfoDictionaryKey: "MRUpdatePublicKey") as? String }
    public func trustsAsset(_ url: URL, name: String, version: String) -> Bool {
        guard url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else { return false }
        let components = url.pathComponents
        guard !components.contains(".."), !url.absoluteString.lowercased().contains("%2e"), !url.absoluteString.lowercased().contains("%2f") else { return false }
        if developmentRoot != nil, feed.scheme == "http", ["localhost", "127.0.0.1", "::1"].contains(feed.host ?? ""),
           url.scheme == "http", url.host == feed.host, url.port == feed.port { return url.lastPathComponent == name }
        guard url.scheme == "https", url.host == "github.com", url.port == nil,
              components.count == 7, Array(components.prefix(5)) == ["/", "TTsWorld", "multi-run", "releases", "download"],
              components[5] == version || components[5] == "v" + version, components[6] == name else { return false }
        return true
    }
}
public struct UpdateRelease: Equatable, Sendable {
    public let version: String
    public let archive: URL, signature: URL
    public let notes: String
    public let declaredSize: Int
    public init(version: String, archive: URL, signature: URL, notes: String = "", declaredSize: Int = 0) {
        self.version = version; self.archive = archive; self.signature = signature; self.notes = notes; self.declaredSize = declaredSize
    }
    public static func parse(_ data: Data, configuration: UpdateConfiguration) throws -> UpdateRelease? {
        struct Asset: Decodable { let name: String; let browser_download_url: URL; let size: Int }
        struct Release: Decodable { let tag_name: String; let body: String?; let draft: Bool?; let prerelease: Bool?; let assets: [Asset] }
        let release: Release
        do { release = try JSONDecoder().decode(Release.self, from: data) }
        catch { throw MultiRunError(L("更新信息格式无效，请稍后重试或打开下载页。", "The update information isn’t valid. Try again later or open the download page.")) }
        if release.draft == true || release.prerelease == true { return nil }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        guard UpdateVersion.valid(version), !version.contains("-") else { throw MultiRunError(L("更新的版本号无效，请打开下载页检查。", "The update’s version number isn’t valid. Check the download page.")) }
        let name = "MultiRun-\(version).zip"
        guard let archive = release.assets.first(where: { $0.name == name }),
              let signature = release.assets.first(where: { $0.name == name + ".sig" }) else { throw MultiRunError(L("这个版本缺少更新包或签名，请打开下载页。", "This version is missing its update package or signature. Open the download page.")) }
        guard configuration.trustsAsset(archive.browser_download_url, name: name, version: version),
              configuration.trustsAsset(signature.browser_download_url, name: name + ".sig", version: version) else {
            throw MultiRunError(L("更新地址不属于 TTsWorld/multi-run，已停止下载。", "The update address doesn’t belong to TTsWorld/multi-run, so the download was stopped."))
        }
        guard archive.size > 0 && archive.size <= Updater.maxArchiveSize else { throw MultiRunError(L("更新压缩包超过 128 MB 或大小无效，已停止下载。", "The update archive is over 128 MB or has an invalid size, so the download was stopped.")) }
        return UpdateRelease(version: version, archive: archive.browser_download_url, signature: signature.browser_download_url,
                             notes: release.body ?? "", declaredSize: archive.size)
    }
}
public enum UpdateVersion {
    public static func valid(_ value: String) -> Bool {
        value.range(of: #"\A[0-9]+(\.[0-9]+){0,3}(-[A-Za-z0-9][A-Za-z0-9.-]*)?\z"#, options: .regularExpression) != nil
            && value.split(separator: "-", maxSplits: 1)[0].split(separator: ".").allSatisfy { Int($0) != nil }
    }
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard valid(candidate), valid(current) else { return false }
        let a = candidate.split(separator: "-", maxSplits: 1), b = current.split(separator: "-", maxSplits: 1)
        let lhs = a[0].split(separator: ".").compactMap { Int($0) }, rhs = b[0].split(separator: ".").compactMap { Int($0) }
        for index in 0..<max(lhs.count, rhs.count) {
            let x = index < lhs.count ? lhs[index] : 0, y = index < rhs.count ? rhs[index] : 0
            if x != y { return x > y }
        }
        return a.count == 1 && b.count > 1
    }
}
public enum UpdateSignature {
    public static func verify(_ archive: Data, signature: Data, publicKey: String) -> Bool {
        guard let bytes = Data(base64Encoded: publicKey.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes),
              let signed = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return key.isValidSignature(signed, for: archive)
    }
}
