import Foundation
import Darwin

public final class SystemCallRecorder: @unchecked Sendable {
    private let file: URL
    public init(file: URL) { self.file = file }
    public func record(_ name: String, _ arguments: [String] = []) {
        let row: [String: Any] = ["time": ISO8601DateFormatter().string(from: Date()), "name": name, "arguments": arguments]
        guard var data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        data.append(10)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0, fchmod(fd, 0o600) == 0 else { return }
        defer { flock(fd, LOCK_UN) }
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
}
