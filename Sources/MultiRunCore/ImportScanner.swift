// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import Darwin

public enum ImportSource: Equatable, Sendable {
    case multiClaude, codexHelper, alias, directory(String), removed
    public var label: String {
        switch self {
        case .multiClaude: return L("来自 MultiClaude", "From MultiClaude")
        case .codexHelper: return L("来自 Codex 多开助手", "From Codex 多开助手")
        case .alias: return L("来自终端别名", "From a terminal alias")
        case .directory(let name): return L("来自目录 \(name)", "From the folder \(name)")
        case .removed: return L("之前从列表移除的", "Previously removed")
        }
    }
}

public struct ImportCandidate: Identifiable, Equatable, Sendable {
    public let client: ClientKind
    public let name: String
    public let data: URL
    public let home: URL?
    public let source: ImportSource
    public var recoveredProfile: Profile? = nil
    public var id: String { "\(client.rawValue):\(data.path)" }
}

public struct ImportScanner {
    private let paths: MultiRunPaths
    private var home: URL { paths.userHome }
    private let multiClaudeProfiles: () -> Data?

    public init(paths: MultiRunPaths = MultiRunPaths(), multiClaudeProfiles: (() -> Data?)? = nil) {
        self.paths = paths
        self.multiClaudeProfiles = multiClaudeProfiles ?? {
            if paths.isIsolated {
                let file = paths.userHome.appendingPathComponent("Library/Preferences/me.somalabs.multiclaude.plist")
                guard FileSafety.realPath(file).hasPrefix(FileSafety.realPath(paths.isolatedRoot!) + "/"), let data = try? Data(contentsOf: file),
                      let value = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
                return value["profiles"] as? Data
            }
            return UserDefaults(suiteName: "me.somalabs.multiclaude")?.data(forKey: "profiles")
        }
    }

    // 仅在用户请求导入后调用；构造扫描器不会访问任何来源。
    public func scan(existing: [Profile], store: ProfileStore) -> [ImportCandidate] {
        let fm = FileManager.default
        let support = home.appendingPathComponent("Library/Application Support")
        var result: [ImportCandidate] = []
        func append(client: ClientKind, name: String, data: String, configHome: String?, source: ImportSource) {
            guard data.hasPrefix("/"), configHome == nil || configHome!.hasPrefix("/") else { return }
            let url = URL(fileURLWithPath: data)
            guard !store.isManagedPath(url) else { return }
            var directory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue,
                  !existing.contains(where: { store.actualDirectories(for: $0).data.map { FileSafety.samePath($0, url) } ?? false }),
                  !result.contains(where: { FileSafety.samePath($0.data, url) }) else { return }
            if client == .codex {
                guard let configHome, fm.fileExists(atPath: configHome, isDirectory: &directory), directory.boolValue else { return }
                let home = URL(fileURLWithPath: configHome)
                guard !FileSafety.samePath(home, paths.defaultDirectories(for: .codex).home!),
                      !existing.contains(where: { store.actualDirectories(for: $0).home.map { FileSafety.samePath($0, home) } ?? false }),
                      !result.contains(where: { $0.client == .codex && $0.home.map { FileSafety.samePath($0, home) } == true }) else { return }
            }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let used = existing.filter { $0.client == client }.map(\.name) + result.filter { $0.client == client }.map(\.name)
            let available = ProfileStore.availableName(trimmed.isEmpty ? url.lastPathComponent : trimmed, usedNames: used)
            result.append(ImportCandidate(client: client, name: available,
                                          data: url, home: configHome.map { URL(fileURLWithPath: $0) }, source: source))
        }
        if let bytes = multiClaudeProfiles(), let rows = (try? JSONSerialization.jsonObject(with: bytes)) as? [[String: Any]] {
            for row in rows {
                guard let data = row["dir"] as? String, !data.isEmpty else { continue }
                var configHome: String?
                if let group = row["group"] as? String, !group.trimmingCharacters(in: .whitespaces).isEmpty {
                    let slug = Self.groupSlug(group)
                    configHome = home.appendingPathComponent(slug == "personal" ? ".claude" : ".claude-\(slug)").path
                }
                append(client: .claude, name: row["name"] as? String ?? "", data: data, configHome: configHome, source: .multiClaude)
            }
        }
        for directory in ((try? fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) {
            let name = directory.lastPathComponent
            guard name.hasPrefix("Claude-"), name != "Claude-3p", name.count > 7,
                  FileSafety.info(directory).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else { continue }
            append(client: .claude, name: String(name.dropFirst(7)), data: directory.path, configHome: nil, source: .directory(name))
        }
        let catalog = support.appendingPathComponent("codex-profile-manager/profiles.json")
        if let bytes = try? Data(contentsOf: catalog), let value = try? JSONSerialization.jsonObject(with: bytes) {
            let rows = (value as? [[String: Any]]) ?? ((value as? [String: Any])?["profiles"] as? [[String: Any]]) ?? []
            for row in rows where row["status"] as? String == "active" {
                guard let paths = row["paths"] as? [String: Any], let data = paths["userDataDir"] as? String,
                      let configHome = paths["codexHome"] as? String else { continue }
                append(client: .codex, name: row["name"] as? String ?? "", data: data, configHome: configHome, source: .codexHelper)
            }
        }
        if let aliases = try? String(contentsOf: home.appendingPathComponent(".zshrc"), encoding: .utf8) {
            for line in aliases.components(separatedBy: .newlines) {
                guard let assignment = Self.words(line)?.dropFirst().first,
                      Self.words(line)?.first == "alias", let equals = assignment.firstIndex(of: "="),
                      let words = Self.words(String(assignment[assignment.index(after: equals)...]), home: home),
                      words.first.map({ URL(fileURLWithPath: $0).lastPathComponent == "open" }) == true,
                      let appFlag = words.firstIndex(of: "-a"), words.indices.contains(appFlag + 1) else { continue }
                let app = URL(fileURLWithPath: words[appFlag + 1]).deletingPathExtension().lastPathComponent
                let client: ClientKind
                if app.caseInsensitiveCompare("Claude") == .orderedSame { client = .claude }
                else if ["Codex", "ChatGPT"].contains(where: { app.caseInsensitiveCompare($0) == .orderedSame }) { client = .codex }
                else { continue }
                guard case .path(let data) = InstanceMatcher.directoryArgument(words) else { continue }
                var configHome: String?
                for i in words.indices where words[i] == "--env" && words.indices.contains(i + 1) {
                    let value = words[i + 1]
                    let key = ClientSpec(client).homeVariable + "="
                    if value.hasPrefix(key) { configHome = String(value.dropFirst(key.count)) }
                }
                let alias = String(assignment[..<equals])
                let prefix = "open-\(client.rawValue)-"
                append(client: client, name: alias.hasPrefix(prefix) ? String(alias.dropFirst(prefix.count)) : alias,
                       data: data, configHome: configHome, source: .alias)
            }
        }
        for recovered in store.recoverableProfiles(existing: existing) {
            let directories = store.ownDirectories(for: recovered)
            guard let data = directories.data, !result.contains(where: { FileSafety.samePath($0.data, data) }) else { continue }
            let used = existing.filter { $0.client == recovered.client }.map(\.name) + result.filter { $0.client == recovered.client }.map(\.name)
            result.append(ImportCandidate(client: recovered.client, name: ProfileStore.availableName(recovered.name, usedNames: used),
                                          data: data, home: directories.home, source: .removed, recoveredProfile: recovered))
        }
        return result
    }

    static func words(_ source: String, home: URL? = nil) -> [String]? {
        var words: [String] = [], word = "", quote: Character?, escaped = false, started = false
        let characters = Array(source)
        var i = 0
        while i < characters.count {
            let c = characters[i]
            defer { i += 1 }
            if escaped { word.append(c); escaped = false; started = true; continue }
            if c == "\\", quote != "'" { escaped = true; started = true; continue }
            if let current = quote, c == current { quote = nil; continue }
            if quote == nil, c == "'" || c == "\"" { quote = c; started = true; continue }
            if quote == nil, c.isWhitespace {
                if started { words.append(word); word = ""; started = false }
                continue
            }
            if quote == nil, c == "#", !started { break }
            if home != nil, quote != "'", c == "`" || (c == "$" && i + 1 < characters.count && characters[i + 1] == "(") { return nil }
            if quote == nil, ";|&<>".contains(c) { return nil }
            if let home, quote != "'" {
                let rest = String(characters[i...])
                let variable = rest.hasPrefix("${HOME}") ? "${HOME}" : (rest.hasPrefix("$HOME") ? "$HOME" : nil)
                if let variable {
                    let next = i + variable.count
                    if variable == "${HOME}" || next == characters.count || !characters[next].isLetter && !characters[next].isNumber && characters[next] != "_" {
                        word += home.path; i += variable.count - 1; started = true; continue
                    }
                }
                if c == "~", (word.isEmpty || word.hasSuffix("=")), i + 1 == characters.count || characters[i + 1] == "/" {
                    word += home.path; started = true; continue
                }
            }
            word.append(c); started = true
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(word) }
        return words
    }

    static func groupSlug(_ name: String) -> String {
        let from = Array("àáâãäåāăąçćčďèéêëēėęěğìíîïīįıłñńňòóôõöøōőŕřśšşșťțùúûüūůűųýÿźżžÀÁÂÃÄÅĀĂĄÇĆČĎÈÉÊËĒĖĘĚĞÌÍÎÏĪĮIŁÑŃŇÒÓÔÕÖØŌŐŔŘŚŠŞȘŤȚÙÚÛÜŪŮŰŲÝŸŹŻŽ".unicodeScalars)
        let to = Array("aaaaaaaaacccdeeeeeeeegiiiiiiilnnnoooooooorrssssttuuuuuuuuyyzzzAAAAAAAAACCCDEEEEEEEEGIIIIIIILNNNOOOOOOOORRSSSSTTUUUUUUUUYYZZZ".unicodeScalars)
        var result = ""
        var dash = false
        for var scalar in name.unicodeScalars {
            if let index = from.firstIndex(of: scalar), index < to.count { scalar = to[index] }
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if dash && !result.isEmpty { result += "-" }
                result += String(scalar).lowercased()
                dash = false
            } else { dash = true }
        }
        return result.isEmpty ? "group" : result
    }
}
