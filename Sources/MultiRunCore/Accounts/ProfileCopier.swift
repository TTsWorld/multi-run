import Foundation
import Darwin

public struct ProfileCopySource {
    public let client: ClientKind
    public let data: URL?
    public let home: URL?
    public let grouped: Bool
    public let own: URL?
    public let groupHomes: [URL]
    public let defaultClaudeJSON: URL?
    public init(client: ClientKind, data: URL?, home: URL?, grouped: Bool = false, own: URL? = nil,
                groupHomes: [URL] = [], defaultClaudeJSON: URL? = nil) {
        self.client = client; self.data = data; self.home = home; self.grouped = grouped
        self.own = own; self.groupHomes = groupHomes; self.defaultClaudeJSON = defaultClaudeJSON
    }
}

public struct ProfileCopier {
    public static let codexItems: Set<String> = ["config.toml", "AGENTS.md", "AGENTS.override.md", "skills", "rules", "prompts", "agents", "plugins"]
    public static let codexHistoryItems: Set<String> = ["sessions", "archived_sessions", "session_index.jsonl", "history.jsonl", "attachments", "generated_images", "rollout-images"]
    private let tree: CloneTree
    private let openFiles: OpenFilesInspecting
    private let move: (URL, URL) throws -> Void
    private let fm = FileManager.default

    public init(tree: CloneTree = CloneTree(), openFiles: OpenFilesInspecting = OpenFiles(),
                move: @escaping (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) {
        self.tree = tree; self.openFiles = openFiles; self.move = move
    }

    // 调用方持有来源配置锁，并在 prepare 里写好归属证明；成功后才更新列表及继承分组。
    public func copy(_ source: ProfileCopySource, to root: URL, folderName: String, withHistory: Bool = false,
                     prepare: (URL) throws -> Void) throws -> URL {
        guard !folderName.isEmpty, !folderName.hasPrefix("."), !folderName.contains("/"), !folderName.contains("\0") else {
            throw MultiRunError(L("复制目标必须是分身根目录下的新目录名。", "The copy must go into a new folder inside the profiles folder."))
        }
        try FileSafety.require(root, type: S_IFDIR)
        guard source.client != .codex || !source.grouped || !source.groupHomes.isEmpty else {
            throw MultiRunError(L("复制分组成员时需要提供分组目录，才能排除共享链接。", "Copying a group member needs the group folder, to leave out shared links."))
        }
        let target = root.appendingPathComponent(folderName)
        guard !(try FileSafety.exists(target)) else { throw MultiRunError(L("目标目录已经存在，请换一个分身 ID。", "The destination folder already exists. Use another profile ID.")) }
        for directory in [source.data, source.home, source.own].compactMap({ $0 }) {
            let path = FileSafety.realPath(directory), destinationRoot = FileSafety.realPath(root)
            guard destinationRoot != path, !destinationRoot.hasPrefix(path + "/") else { throw MultiRunError(L("目标根目录不能放在来源目录内。", "The destination can’t be inside the source folder.")) }
        }
        let database = source.client == .claude ? source.data : (withHistory ? source.home : nil)
        if let database { try openFiles.requireUnused(database) }
        let partial = root.appendingPathComponent(".partial-\(UUID().uuidString)")
        let lock = try AccountsPartialDirectory.withRootLock(root) {
            try fm.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do { return try FileLock(url: partial.appendingPathComponent(AccountsPartialDirectory.lockName)) }
            catch { try? AccountsPartialDirectory.remove(partial); throw error }
        }
        defer {
            withExtendedLifetime(lock) {
                do { try AccountsPartialDirectory.withRootLock(root) { try AccountsPartialDirectory.remove(partial) } }
                catch { AccountsDiagnostics.write(L("复制临时目录清理失败：\(partial.path)。\(error.localizedDescription)", "Couldn’t clean up a temporary copy: \(partial.path). \(error.localizedDescription)")) }
            }
        }
        let home = partial.appendingPathComponent("home"), finalHome = target.appendingPathComponent("home")
        let data = partial.appendingPathComponent("data")
        if source.client == .claude, let origin = source.data, try FileSafety.exists(origin) {
            try tree.copy(from: origin, to: data, finalDestination: target.appendingPathComponent("data"))
        } else { try fm.createDirectory(at: data, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        if let origin = source.home, try FileSafety.exists(origin), source.client == .codex || !source.grouped {
            var exclude: Set<String> = [], items: Set<String>?
            if source.client == .codex {
                items = Self.codexItems.union(withHistory ? Self.codexHistoryItems : [])
                exclude = ["plugins/data", "skills/.system"]
                if source.grouped { exclude.formUnion(try groupLinkPaths(in: origin, roots: source.groupHomes)) }
            }
            try tree.copy(from: origin, to: home, includingTopLevel: items, excludingPaths: exclude,
                          rewritingLinksFrom: origin, to: finalHome, finalDestination: finalHome,
                          shouldCopy: { path, url in
                              if source.client == .claude { return ![".credentials.json", ".credentials.json.lock"].contains(url.lastPathComponent) }
                              return Self.codexFileAllowed(path, file: url, withHistory: withHistory)
                          })
            if source.client == .codex { try copyReferences(from: origin, to: home, finalHome: finalHome, withHistory: withHistory, excluding: exclude) }
        } else { try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        if source.client == .codex, source.grouped, let own = source.own, try FileSafety.exists(own) {
            try tree.copy(from: own, to: partial.appendingPathComponent("own"), rewritingLinksFrom: source.home,
                          to: finalHome, finalDestination: target.appendingPathComponent("own"),
                          shouldCopy: { Self.codexFileAllowed($0, file: $1, withHistory: false) })
        }
        if source.client == .claude, !source.grouped, let json = source.defaultClaudeJSON, try FileSafety.exists(json) {
            let destination = home.appendingPathComponent(".claude.json")
            if try FileSafety.exists(destination) { try fm.removeItem(at: destination) }
            try tree.copy(from: json, to: destination)
        }
        if let old = source.home, !(source.client == .claude && source.grouped) {
            let files = source.client == .codex ? ["config.toml"] : [".claude.json", "settings.json", "settings.local.json", "plugins/known_marketplaces.json", "plugins/installed_plugins.json"]
            try PathRewriter.rewrite(in: home, files: files, from: old, to: finalHome)
        }
        for directory in [partial, data, home] {
            guard chmod(directory.path, 0o700) == 0 else { throw MultiRunError(L("无法限制新分身的目录权限。", "Couldn’t restrict the new profile’s folder permissions.")) }
        }
        try prepare(partial)
        try AccountsPartialDirectory.withRootLock(root) {
            try fm.removeItem(at: partial.appendingPathComponent(AccountsPartialDirectory.lockName))
            try move(partial, target)
        }
        return target
    }

    private static func codexFileAllowed(_ path: String, file: URL, withHistory: Bool) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        let credentials: Set<String> = ["auth.json", "auth.json.lock", "credentials.json", ".credentials.json", ".credentials.json.lock", "mcp-auth.json", "mcp-oauth"]
        let resolved = (FileSafety.realPath(file) as NSString).pathComponents
        guard !parts.contains(where: { credentials.contains($0.lowercased()) }), !resolved.contains(where: { credentials.contains($0.lowercased()) }),
              !path.hasPrefix("plugins/data/"), path != "plugins/data", parts.first != "memories",
              !path.hasPrefix("skills/.system/"), path != "skills/.system",
              !(parts.first.map { codexHistoryItems.contains($0) } == true && !withHistory) else { return false }
        return parts.count > 1 || !databaseOrCredentials(file.lastPathComponent)
    }

    private static func databaseOrCredentials(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == "credentials" || name.contains(".sqlite") || name.hasSuffix(".db") || name.hasSuffix(".db-wal") || name.hasSuffix(".db-shm")
    }

    private static func referenceAllowed(_ file: URL) -> Bool {
        let forbidden: Set<String> = ["auth.json", "auth.json.lock", "credentials", "credentials.json", ".credentials.json", ".credentials.json.lock", "mcp-auth.json", "mcp-oauth"]
        for path in [file.path, FileSafety.realPath(file)] {
            let parts = (path as NSString).pathComponents
            guard !parts.contains(where: { forbidden.contains($0.lowercased()) }), !databaseOrCredentials(parts.last ?? "") else { return false }
        }
        return true
    }

    private func groupLinkPaths(in home: URL, roots: [URL]) throws -> Set<String> {
        var result: Set<String> = []
        let candidates = SharedLinks.items + ((try? fm.contentsOfDirectory(atPath: home.appendingPathComponent("skills").path)) ?? []).map { "skills/" + $0 }
        for item in candidates {
            let url = home.appendingPathComponent(item)
            guard FileSafety.info(url).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true else { continue }
            if roots.contains(where: { AccountsPath.points(url, to: $0, item: item) }) { result.insert(item) }
        }
        return result
    }

    private func copyReferences(from origin: URL, to home: URL, finalHome: URL, withHistory: Bool, excluding: Set<String>) throws {
        let config = home.appendingPathComponent("config.toml")
        guard try FileSafety.exists(config) else { return }
        let strings = TOMLStrings.scan(String(decoding: try Data(contentsOf: config), as: UTF8.self))
        let prefix = AccountsPath.lexical(origin.path) + "/"
        for string in strings {
            let file = URL(fileURLWithPath: AccountsPath.lexical(string.hasPrefix("/") ? string : origin.path + "/" + string))
            guard file.path.hasPrefix(prefix) else { continue }
            let relative = String(file.path.dropFirst(prefix.count)), destination = home.appendingPathComponent(String(file.path.dropFirst(prefix.count)))
            guard !excluding.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) else { continue }
            // 字符串不一定是路径：太长、把文件当目录的都当作没有这个文件。
            guard FileSafety.info(file) != nil, !(try FileSafety.exists(destination)), Self.codexFileAllowed(relative, file: file, withHistory: withHistory), Self.referenceAllowed(file),
                  FileSafety.info(file.resolvingSymlinksInPath()).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else { continue }
            var parent = home
            for component in relative.split(separator: "/").dropLast() {
                parent.appendPathComponent(String(component))
                if try FileSafety.exists(parent) { try FileSafety.require(parent, type: S_IFDIR) }
                else { try fm.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
            }
            try tree.copy(from: file, to: destination, rewritingLinksFrom: origin, to: finalHome, finalDestination: finalHome.appendingPathComponent(relative))
        }
    }

    @discardableResult
    public func cleanupPartials(in root: URL) throws -> [URL] {
        try FileSafety.require(root, type: S_IFDIR)
        var removed: [URL] = []
        for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let name = item.lastPathComponent
            guard name.hasPrefix(".partial-"), UUID(uuidString: String(name.dropFirst(9))) != nil else { continue }
            do {
                try AccountsPartialDirectory.withRootLock(root) {
                    guard FileSafety.info(item).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else { return }
                    let lock = try FileLock(url: item.appendingPathComponent(AccountsPartialDirectory.lockName))
                    defer { withExtendedLifetime(lock) {} }
                    guard try openFiles.processes(using: item).isEmpty else { return }
                    try AccountsPartialDirectory.remove(item); removed.append(item)
                }
            } catch FileLockFailure.busy { continue }
            catch { AccountsDiagnostics.write(L("复制临时目录清理失败：\(item.path)。\(error.localizedDescription)", "Couldn’t clean up a temporary copy: \(item.path). \(error.localizedDescription)")) }
        }
        return removed
    }
}
