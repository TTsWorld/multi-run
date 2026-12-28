import Foundation
import Darwin

public enum ImportSource: Equatable, Sendable {
    case alias, directory(String), removed
    public var label: String {
        switch self {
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
    public var id: String { client.rawValue + ":" + data.path }
    init(client: ClientKind, name: String, data: URL, home: URL?, source: ImportSource, recoveredProfile: Profile? = nil) {
        self.client = client; self.name = name; self.data = data; self.home = home
        self.source = source; self.recoveredProfile = recoveredProfile
    }
}

public struct ImportScanner {
    private let paths: MultiRunPaths
    private let fm = FileManager.default

    public init(paths: MultiRunPaths = MultiRunPaths()) { self.paths = paths }

    public func scan(existing: [Profile], store: ProfileStore) -> [ImportCandidate] {
        var result: [ImportCandidate] = []
        let usedData = existing.compactMap { store.actualDirectories(for: $0).data }
        let usedHomes = existing.compactMap { store.actualDirectories(for: $0).home }
            + [paths.defaultDirectories(for: .codex).home!]
        func directoryExists(_ url: URL) -> Bool {
            var directory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
        }
        func accept(_ candidate: ImportCandidate) {
            guard directoryExists(candidate.data),
                  candidate.recoveredProfile != nil || !store.isManagedPath(candidate.data),
                  !(usedData + result.map(\.data)).contains(where: { FileSafety.samePath($0, candidate.data) }) else { return }
            if candidate.client == .codex {
                guard let home = candidate.home, directoryExists(home),
                      !(usedHomes + result.filter({ $0.client == .codex }).compactMap(\.home))
                        .contains(where: { FileSafety.samePath($0, home) }) else { return }
            }
            let trimmed = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let used = existing.filter { $0.client == candidate.client }.map(\.name)
                + result.filter { $0.client == candidate.client }.map(\.name)
            let name = ProfileStore.availableName(trimmed.isEmpty ? candidate.data.lastPathComponent : trimmed, usedNames: used)
            result.append(ImportCandidate(client: candidate.client, name: name, data: candidate.data,
                                          home: candidate.home, source: candidate.source, recoveredProfile: candidate.recoveredProfile))
        }
        let support = paths.userHome.appendingPathComponent("Library/Application Support")
        let children = (try? fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? []
        for url in children.sorted(by: { $0.path < $1.path }) {
            let name = url.lastPathComponent
            guard name.hasPrefix("Claude-"), name != "Claude-3p", name.count > 7,
                  FileSafety.info(url).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else { continue }
            accept(ImportCandidate(client: .claude, name: String(name.dropFirst(7)), data: url, home: nil, source: .directory(name)))
        }
        if let source = try? String(contentsOf: paths.userHome.appendingPathComponent(".zshrc"), encoding: .utf8) {
            for line in source.components(separatedBy: .newlines) {
                if let candidate = alias(line) { accept(candidate) }
            }
        }
        for profile in store.recoverableProfiles(existing: existing) {
            let directories = store.ownDirectories(for: profile)
            guard let data = directories.data else { continue }
            accept(ImportCandidate(client: profile.client, name: profile.name, data: data, home: directories.home,
                                   source: .removed, recoveredProfile: profile))
        }
        return result
    }

    private func alias(_ line: String) -> ImportCandidate? {
        guard let declaration = Self.words(line), declaration.count == 2, declaration[0] == "alias",
              let separator = declaration[1].firstIndex(of: "=") else { return nil }
        let name = String(declaration[1][..<separator])
        let script = String(declaration[1][declaration[1].index(after: separator)...])
        guard !name.isEmpty, let arguments = Self.words(script, home: paths.userHome),
              let command = arguments.first, (command as NSString).lastPathComponent == "open" else { return nil }
        var application: String?
        var data: String?
        var environment: [String: String] = [:]
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            switch argument {
            case "-a":
                guard application == nil, index < arguments.count else { return nil }
                application = arguments[index]; index += 1
            case "--user-data-dir":
                guard data == nil, index < arguments.count else { return nil }
                data = arguments[index]; index += 1
            case "--env":
                guard index < arguments.count, let equal = arguments[index].firstIndex(of: "=") else { return nil }
                let value = arguments[index]
                environment[String(value[..<equal])] = String(value[value.index(after: equal)...])
                index += 1
            default:
                if argument.hasPrefix("--user-data-dir=") {
                    guard data == nil else { return nil }
                    data = String(argument.dropFirst("--user-data-dir=".count))
                }
            }
        }
        guard var app = application.map({ ($0 as NSString).lastPathComponent.lowercased() }),
              let data, data.hasPrefix("/") else { return nil }
        if app.hasSuffix(".app") { app.removeLast(4) }
        let client: ClientKind
        switch app {
        case "claude": client = .claude
        case "codex", "chatgpt": client = .codex
        default: return nil
        }
        let home = environment[ClientSpec(client).homeVariable]
        guard home == nil || home!.hasPrefix("/") else { return nil }
        let prefix = ["open-claude-", "open-codex-"].first { name.hasPrefix($0) }
        return ImportCandidate(client: client, name: prefix.map { String(name.dropFirst($0.count)) } ?? name,
                               data: URL(fileURLWithPath: data), home: home.map { URL(fileURLWithPath: $0) }, source: .alias)
    }

    private enum Quote { case single, double }

    static func words(_ source: String, home: URL? = nil) -> [String]? {
        let chars = Array(source)
        var index = 0
        var quote: Quote?
        var word = ""
        var started = false
        var result: [String] = []
        while index < chars.count {
            let character = chars[index]
            index += 1
            if quote == .single {
                if character == "'" { quote = nil } else { word.append(character) }
                continue
            }
            if character == "\\" {
                guard index < chars.count else { return nil }
                let next = chars[index]
                if quote == .double && !["$", "`", "\"", "\\", "\n"].contains(next) { word.append("\\") }
                if next != "\n" { word.append(next); started = true }
                index += 1
                continue
            }
            if character == "\"" {
                quote = quote == .double ? nil : .double; started = true
                continue
            }
            if quote == nil {
                if character == "'" { quote = .single; started = true; continue }
                if character.isWhitespace {
                    if started { result.append(word); word = ""; started = false }
                    continue
                }
                if character == "#" && !started { break }
                if [";", "|", "&", "<", ">"].contains(character) { return nil }
            }
            if character == "`" || (character == "$" && index < chars.count && chars[index] == "(") { return nil }
            if let home, character == "$" {
                let rest = chars[index...]
                if rest.starts(with: Array("{HOME}")) {
                    word += home.path; index += 6; started = true; continue
                }
                if rest.starts(with: Array("HOME")) {
                    let end = index + 4
                    if end == chars.count || !(chars[end].isLetter || chars[end].isNumber || chars[end] == "_") {
                        word += home.path; index = end; started = true; continue
                    }
                }
            }
            if let home, quote == nil, character == "~", (!started || word.hasSuffix("=")),
               index == chars.count || chars[index] == "/" || chars[index].isWhitespace {
                word += home.path
            } else { word.append(character) }
            started = true
        }
        guard quote == nil else { return nil }
        if started { result.append(word) }
        return result
    }
}
