import Foundation
import Darwin

enum AccountsPath {
    static func entry(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let root = FileSafety.realPath(URL(fileURLWithPath: parent))
        return (root == "/" ? root : root + "/") + name
    }

    static func linkTarget(_ link: URL, text: String) -> String {
        entry(text.hasPrefix("/") ? text : link.deletingLastPathComponent().path + "/" + text)
    }

    static func points(_ link: URL, to directory: URL, item: String) -> Bool {
        guard FileSafety.info(link).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true,
              let text = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return false }
        // 只展开已知根目录；skills 等中间项可能是用户自己建的链接，不能据此认领。
        let target = lexical(text.hasPrefix("/") ? text : link.deletingLastPathComponent().path + "/" + text)
        return target == lexical(directory.path + "/" + item)
            || target == lexical(FileSafety.realPath(directory) + "/" + item)
    }

    static func lexical(_ path: String) -> String {
        var parts: [String] = []
        for part in (path as NSString).pathComponents {
            if part == "/" || part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() } }
            else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}

public struct CloneTree {
    private let clone: (URL, URL) throws -> Bool
    private let fileInfo: (URL) -> stat?
    private let fm = FileManager.default

    public init(clone: ((URL, URL) throws -> Bool)? = nil) {
        self.init(clone: clone, fileInfo: FileSafety.info)
    }
    init(clone: ((URL, URL) throws -> Bool)?, fileInfo: @escaping (URL) -> stat?) {
        self.fileInfo = fileInfo
        self.clone = clone ?? { source, destination in
            if clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 { return true }
            if [ENOTSUP, EXDEV, ENOSYS, EINVAL].contains(errno) { return false }
            throw MultiRunError(L("无法克隆文件：\(source.path)。请检查权限和磁盘空间。", "Couldn’t clone the file: \(source.path). Check permissions and disk space."))
        }
    }

    public func copy(from source: URL, to destination: URL, includingTopLevel: Set<String>? = nil,
                     excludingNames: Set<String> = [], excludingPaths: Set<String> = [], skipSingleton: Bool = true,
                     rewritingLinksFrom oldRoot: URL? = nil, to newRoot: URL? = nil,
                     finalDestination: URL? = nil,
                     shouldCopy: (String, URL) -> Bool = { _, _ in true }) throws {
        guard !(try FileSafety.exists(destination)) else {
            throw MultiRunError(L("复制目标已经存在：\(destination.path)。请选择新目录。", "The destination already exists: \(destination.path). Choose a new folder."))
        }
        let originalSource = source
        let source = URL(fileURLWithPath: FileSafety.realPath(source))
        if fileInfo(source).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true {
            let target = FileSafety.realPath(destination)
            guard target != source.path, !target.hasPrefix(source.path + "/") else { throw MultiRunError(L("复制目标不能在来源目录内。", "The destination can’t be inside the source folder.")) }
        }
        let final = finalDestination ?? destination
        var roots = [(source, final), (originalSource, final)]
        if let oldRoot, let newRoot {
            roots.insert(contentsOf: [(URL(fileURLWithPath: FileSafety.realPath(oldRoot)), newRoot), (oldRoot, newRoot)], at: 0)
        }
        func visit(_ input: URL, _ dst: URL, path: String = "", depth: Int = 0, roots: [(URL, URL)]) throws {
            let dangling = fileInfo(input).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true && !fm.fileExists(atPath: input.path)
            if depth <= 1, dangling, (SharedLinks.items + ["config.toml", "skills"]).contains(input.lastPathComponent) { return }
            let src = depth <= 1 && !dangling ? URL(fileURLWithPath: FileSafety.realPath(input)) : input
            guard let info = fileInfo(src) else { throw MultiRunError(L("复制期间来源消失：\(src.path)。请重试。", "The source disappeared while copying: \(src.path). Try again.")) }
            let type = info.st_mode & S_IFMT
            switch type {
            case S_IFDIR:
                try fm.createDirectory(at: dst, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                for child in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) {
                    let name = child.lastPathComponent
                    let relative = path.isEmpty ? name : path + "/" + name
                    guard !excludingNames.contains(name), !(skipSingleton && name.hasPrefix("Singleton")),
                          !excludingPaths.contains(relative), shouldCopy(relative, child),
                          depth != 0 || includingTopLevel?.contains(name) != false else { continue }
                    var mappings = roots
                    if depth == 0, FileSafety.info(child).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true {
                        mappings.append((URL(fileURLWithPath: FileSafety.realPath(child)), final.appendingPathComponent(name)))
                    }
                    try visit(child, dst.appendingPathComponent(name), path: relative, depth: depth + 1, roots: mappings)
                }
            case S_IFREG:
                if try !clone(src, dst) { try fm.copyItem(at: src, to: dst) }
            case S_IFLNK:
                let link = try fm.destinationOfSymbolicLink(atPath: src.path)
                let pointed = link.hasPrefix("/") ? URL(fileURLWithPath: link) : src.deletingLastPathComponent().appendingPathComponent(link)
                let rawPath = link.hasPrefix("/") ? link : src.deletingLastPathComponent().path + "/" + link
                // Foundation 的 standardizedFileURL 会先展开现存链接，丢掉它原本指向旧目录的事实。
                let lexical = AccountsPath.lexical(rawPath)
                var rewritten = depth <= 1 && dangling || link.hasPrefix("/") ? link : AccountsPath.linkTarget(src, text: link)
                if !(depth <= 1 && dangling) {
                    search: for target in [lexical, FileSafety.realPath(pointed)] {
                        for (old, new) in roots.sorted(by: { $0.0.path.count > $1.0.path.count }) {
                            let prefix = old.path + "/"
                            if target == old.path || target.hasPrefix(prefix) {
                                rewritten = new.path + target.dropFirst(old.path.count); break search
                            }
                        }
                    }
                }
                try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: rewritten)
            default: return
            }
            // 目录最后恢复时间，避免创建子项把它改掉；链接不能跟随到来源。
            let mode = info.st_mode & 0o7777
            let changed = type == S_IFLNK ? lchmod(dst.path, mode) : chmod(dst.path, mode)
            var times = [info.st_atimespec, info.st_mtimespec]
            guard changed == 0, utimensat(AT_FDCWD, dst.path, &times, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw MultiRunError(L("无法保留复制文件的权限或修改时间：\(dst.path)。", "Couldn’t keep the copied file’s permissions or modification date: \(dst.path)."))
            }
        }
        try visit(originalSource, destination, roots: roots)
    }
}

public enum PathRewriter {
    @discardableResult
    public static func rewrite(in directory: URL, files: [String], from old: URL, to new: URL) throws -> Int {
        try FileSafety.require(directory, type: S_IFDIR)
        let prefix = old.path == "/" ? "/" : old.path + "/"
        let replacement = new.path == "/" ? "/" : new.path + "/"
        var changed = 0
        for name in files {
            let components = name.split(separator: "/").map(String.init)
            guard !components.isEmpty, !components.contains(".."), !name.hasPrefix("/") else {
                throw MultiRunError(L("路径改写只接受目录内的相对文件名。", "Path rewriting only accepts relative file names inside the folder."))
            }
            var url = directory
            var linked = false
            for component in components {
                url.appendPathComponent(component)
                if FileSafety.info(url).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true { linked = true; break }
            }
            // 分组文件可能仍指向来源；只改复制出来的真实文件。
            guard !linked, let info = FileSafety.info(url) else { continue }
            guard info.st_mode & S_IFMT == S_IFREG,
                  let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
                throw MultiRunError(L("无法改写文本文件：\(url.path)。请检查文件格式。", "Couldn’t rewrite the text file: \(url.path). Check the file’s format."))
            }
            let result = text.replacingOccurrences(of: prefix, with: replacement)
            guard result != text else { continue }
            try Data(result.utf8).write(to: url, options: .atomic)
            guard chmod(url.path, info.st_mode & 0o7777) == 0 else { throw MultiRunError(L("无法保留文件权限：\(url.path)。", "Couldn’t keep the file’s permissions: \(url.path).")) }
            changed += 1
        }
        return changed
    }
}
