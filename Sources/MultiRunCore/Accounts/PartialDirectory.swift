import Foundation
import Darwin

enum AccountsDiagnostics {
    static var output: (String) -> Void = { FileHandle.standardError.write(Data((L("Multi-run：", "Multi-run: ") + $0 + "\n").utf8)) }
    static func write(_ message: String) { output(message) }
}

enum AccountsPartialDirectory {
    static let lockName = ".copy.lock"
    static func withRootLock<T>(_ root: URL, _ body: () throws -> T) throws -> T {
        let fd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw MultiRunError(L("无法打开复制根目录，请检查权限后重试。", "Couldn’t open the copy’s parent folder. Check permissions and try again.")) }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw MultiRunError(L("无法锁定复制根目录，请稍后重试。", "Couldn’t lock the copy’s parent folder. Try again in a moment.")) }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    static func remove(_ url: URL) throws {
        guard let info = FileSafety.info(url) else { return }
        if info.st_mode & S_IFMT == S_IFDIR {
            // 复制品可能保留了来源的只读权限；这里只处理已锁住的临时目录，不跟随链接。
            guard chmod(url.path, info.st_mode & 0o7777 | 0o700) == 0 else { throw MultiRunError(L("无法清理只读临时目录：\(url.path)。", "Couldn’t clean up a read-only temporary folder: \(url.path).")) }
            for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) { try remove(child) }
        }
        try FileManager.default.removeItem(at: url)
    }
}
