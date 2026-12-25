import Foundation
import Darwin

enum FileSafety {
    static func exists(_ url: URL) throws -> Bool {
        var value = stat()
        if lstat(url.path, &value) == 0 { return true }
        guard errno == ENOENT else { throw MultiRunError(L("无法检查路径：\(url.path)。请检查目录权限后重试。", "Can’t check the path: \(url.path). Check the folder permissions and try again.")) }
        return false
    }

    static func info(_ url: URL) -> stat? {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { return nil }
        return value
    }

    static func require(_ url: URL, type: mode_t) throws {
        guard let value = info(url), value.st_mode & S_IFMT == type else {
            throw MultiRunError(L("路径不是预期的真实\(type == S_IFDIR ? "目录" : "文件")：\(url.path)。请恢复原路径后重试。",
                                  "The path isn’t the expected real \(type == S_IFDIR ? "folder" : "file"): \(url.path). Restore the original path and try again."))
        }
    }

    static func privateDirectory(_ url: URL) throws {
        if try exists(url) {
            try require(url, type: S_IFDIR)
        } else {
            do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
            catch { throw MultiRunError(L("无法创建目录：\(url.path)。请检查父目录权限和磁盘空间后重试。", "Couldn’t create the folder: \(url.path). Check the parent folder’s permissions and your disk space, then try again.")) }
            guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else {
                throw MultiRunError(L("无法创建目录：\(url.path)。请检查磁盘空间和权限。", "Couldn’t create the folder: \(url.path). Check your disk space and permissions."))
            }
            try require(url, type: S_IFDIR)
        }
        guard chmod(url.path, 0o700) == 0 else {
            throw MultiRunError(L("无法限制目录权限：\(url.path)。请检查权限。", "Couldn’t restrict the folder’s permissions: \(url.path). Check its permissions."))
        }
    }

    static func atomicWrite(_ data: Data, to url: URL) throws {
        if try exists(url) { try require(url, type: S_IFREG) }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MultiRunError(L("无法保存 \(url.path)。请检查目录权限和磁盘空间。", "Couldn’t save \(url.path). Check the folder permissions and your disk space.")) }
        defer { Darwin.close(fd); try? FileManager.default.removeItem(at: temp) }
        guard fchmod(fd, 0o600) == 0 else { throw MultiRunError(L("无法限制文件权限，请检查目录权限后重试。", "Couldn’t restrict the file’s permissions. Check the folder permissions and try again.")) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw MultiRunError(L("写入分身列表失败，请检查磁盘空间后重试。", "Couldn’t write the profile list. Check your disk space and try again.")) }
                offset += count
            }
        }
        guard fsync(fd) == 0, rename(temp.path, url.path) == 0 else {
            throw MultiRunError(L("保存分身列表失败，请检查权限和磁盘空间后重试。", "Couldn’t save the profile list. Check your permissions and disk space, then try again."))
        }
    }

    static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        var a = stat(), b = stat()
        if stat(lhs.path, &a) == 0, stat(rhs.path, &b) == 0 {
            return a.st_dev == b.st_dev && a.st_ino == b.st_ino
        }
        return realPath(lhs) == realPath(rhs)
    }

    static func realPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        var suffix: [String] = []
        while true {
            if let resolved = realpath(path, nil) {
                defer { free(resolved) }
                return suffix.reversed().reduce(String(cString: resolved)) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
            }
            guard path != "/", !path.isEmpty else { return url.standardizedFileURL.path }
            suffix.append((path as NSString).lastPathComponent)
            path = (path as NSString).deletingLastPathComponent
        }
    }
}

public enum FileLockFailure: LocalizedError {
    case busy
    public var errorDescription: String? { L("另一个进程正在启动、删除或修改这个分身，请稍后重试。", "Another process is opening, deleting, or changing this profile. Try again in a moment.") }
}

public final class FileLock {
    private let descriptor: Int32
    public init(url: URL, wait: Bool = false) throws {
        descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw MultiRunError(L("无法打开锁文件：\(url.path)。请检查目录权限。", "Couldn’t open the lock file: \(url.path). Check the folder permissions.")) }
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              fchmod(descriptor, 0o600) == 0 else {
            Darwin.close(descriptor)
            throw MultiRunError(L("锁文件不是可用的普通文件：\(url.path)。请检查目录权限。", "The lock file isn’t a usable regular file: \(url.path). Check the folder permissions."))
        }
        guard flock(descriptor, LOCK_EX | (wait ? 0 : LOCK_NB)) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            if code == EWOULDBLOCK || code == EAGAIN { throw FileLockFailure.busy }
            throw MultiRunError(L("无法锁定文件：\(url.path)。请检查目录权限后重试。", "Couldn’t lock the file: \(url.path). Check the folder permissions and try again."))
        }
    }
    deinit { flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
}
