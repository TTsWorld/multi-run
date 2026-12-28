import Foundation
import Darwin

public enum Log {
    private static let lock = NSLock()
    private static var destination: URL?

    public static func configure(file: URL?) {
        lock.lock(); defer { lock.unlock() }
        destination = file
    }

    private static func openLog(_ file: URL) -> Int32? {
        let fd = Darwin.open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, fchmod(fd, 0o600) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    public static func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        guard let file = destination else { return }
        append(line, to: file)
    }

    static func write(_ line: String, to file: URL) {
        lock.lock(); defer { lock.unlock() }
        append(line, to: file)
    }

    private static func append(_ line: String, to file: URL) {
        let rotated = file.appendingPathExtension("1")
        if let info = FileSafety.info(rotated), info.st_mode & S_IFMT != S_IFREG { return }
        if let info = FileSafety.info(file), info.st_mode & S_IFMT != S_IFREG { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard var fd = openLog(file) else { return }
        defer { Darwin.close(fd) }
        let message = line.components(separatedBy: .newlines).joined(separator: " ")
        let data = Data("\(ISO8601DateFormatter().string(from: Date())) \(message)\n".utf8)
        var info = stat()
        guard fstat(fd, &info) == 0 else { return }
        if info.st_size + Int64(data.count) > 1_048_576, info.st_size > 0 {
            guard rename(file.path, rotated.path) == 0 else { return }
            Darwin.close(fd)
            fd = -1
            guard let replacement = openLog(file) else { return }
            fd = replacement
        }
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                offset += count
            }
        }
    }

    public static func redact(_ url: URL) -> String {
        let origin = (url.scheme ?? "") + "://" + (url.host ?? "")
        return origin + (url.path.split(separator: "/").first.map { "/" + $0 } ?? "")
    }
}
