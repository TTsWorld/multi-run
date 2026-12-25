import Foundation
import Darwin

public enum Log {
    private static let lock = NSLock()
    private static var file: URL?
    public static func configure(file: URL?) { lock.lock(); defer { lock.unlock() }; self.file = file }
    public static func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = Data((ISO8601DateFormatter().string(from: Date()) + " " + line.replacingOccurrences(of: "\n", with: " ") + "\n").utf8)
            if let info = FileSafety.info(file) {
                try FileSafety.require(file, type: S_IFREG)
                if info.st_size + Int64(bytes.count) > 1_048_576 {
                    let old = file.appendingPathExtension("1")
                    if try FileSafety.exists(old) { try FileSafety.require(old, type: S_IFREG); try FileManager.default.removeItem(at: old) }
                    try FileManager.default.moveItem(at: file, to: old)
                    _ = chmod(old.path, 0o600)
                }
            }
            let fd = Darwin.open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            guard fchmod(fd, 0o600) == 0 else { return }
            bytes.withUnsafeBytes { buffer in _ = Darwin.write(fd, buffer.baseAddress, buffer.count) }
        } catch { return }
    }
    public static func redact(_ url: URL) -> String {
        let first = url.path.split(separator: "/").first.map { "/" + $0 } ?? ""
        return (url.scheme ?? "") + "://" + (url.host ?? "") + first
    }
}
