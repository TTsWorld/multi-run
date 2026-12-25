// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import Darwin

public struct ClaudeCodeProcess: Equatable, Sendable {
    public let pid: Int32
    public let executable: URL
    public init(pid: Int32, executable: URL) { self.pid = pid; self.executable = executable }
}

public struct ClaudeCodeEnvironment: Equatable, Sendable {
    public let configDirectory: String?
    public init(configDirectory: String?) { self.configDirectory = configDirectory }
}

public struct ClaudeCodeAccount: Sendable {
    public let id: String
    public let name: String
    public let data: URL
    public let expectedHome: URL?
    public init(id: String, name: String, data: URL, expectedHome: URL?) {
        self.id = id; self.name = name; self.data = data; self.expectedHome = expectedHome
    }
}

public struct ClaudeCodeDirectoryIssue: Equatable, Sendable {
    public let accountID: String
    public let name: String
    public let pids: [Int32]
    public let expectedHome: URL
    public var message: String {
        L("“\(name)”的 Claude Code 会话没有使用自己的目录，请在该窗口的 设置 → Claude Code → 环境变量 里加上 CLAUDE_CONFIG_DIR=\(expectedHome.path)，再新开一个会话。", "Claude Code sessions in “\(name)” aren’t using its own folder. In that window, go to Settings → Claude Code → Environment variables, add CLAUDE_CONFIG_DIR=\(expectedHome.path), and start a new session.")
    }
}

public final class ClaudeCodeSessions {
    private let processes: () -> [ClaudeCodeProcess]
    private let environment: (Int32) -> ClaudeCodeEnvironment?
    private var lastCheck: Date?
    private var issues: [ClaudeCodeDirectoryIssue] = []
    public init(processes: @escaping () -> [ClaudeCodeProcess] = ClaudeCodeSessions.currentProcesses,
                environment: @escaping (Int32) -> ClaudeCodeEnvironment? = ClaudeCodeSessions.currentEnvironment) {
        self.processes = processes; self.environment = environment
    }

    // accounts 仅传正在运行的非默认 Claude 配置；空列表也要立即清除旧提示。
    public func check(_ accounts: [ClaudeCodeAccount], defaultHome: URL, now: Date = Date()) -> [ClaudeCodeDirectoryIssue] {
        let ids = Set(accounts.map(\.id))
        issues.removeAll { !ids.contains($0.accountID) }
        guard !accounts.isEmpty else { return [] }
        if let lastCheck, now.timeIntervalSince(lastCheck) < 60 { return issues }
        lastCheck = now
        let candidates = processes().filter { $0.executable.path.hasSuffix("/claude.app/Contents/MacOS/claude") }
        issues = accounts.compactMap { account in
            let prefix = FileSafety.realPath(account.data.appendingPathComponent("claude-code")) + "/"
            let wanted = account.expectedHome ?? defaultHome
            let bad = candidates.filter { process in
                guard FileSafety.realPath(process.executable).hasPrefix(prefix), let env = environment(process.pid) else { return false }
                var value = env.configDirectory ?? defaultHome.path
                if value.hasPrefix("~/") { value = defaultHome.deletingLastPathComponent().path + value.dropFirst(1) }
                return !FileSafety.samePath(URL(fileURLWithPath: value), wanted)
            }.map(\.pid).sorted()
            return bad.isEmpty ? nil : ClaudeCodeDirectoryIssue(accountID: account.id, name: account.name, pids: bad, expectedHome: wanted)
        }
        return issues
    }

    public static func currentProcesses() -> [ClaudeCodeProcess] {
        guard let pids = try? OpenFiles.currentPIDs() else { return [] }
        return pids.compactMap { pid in
            var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
            return ClaudeCodeProcess(pid: pid, executable: URL(fileURLWithPath: String(cString: bytes)))
        }
    }

    public static func currentEnvironment(_ pid: Int32) -> ClaudeCodeEnvironment? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &bytes, &size, nil, 0) == 0 else { return nil }
        return parseEnvironment(Data(bytes.prefix(size)))
    }

    public static func parseEnvironment(_ data: Data) -> ClaudeCodeEnvironment? {
        let bytes = [UInt8](data)
        guard bytes.count > 4 else { return nil }
        let argc = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 0, argc < bytes.count else { return nil }
        var cursor = 4
        func next() -> ArraySlice<UInt8>? {
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
            guard cursor < bytes.count else { return nil }
            defer { cursor += 1 }
            return bytes[start..<cursor]
        }
        guard next() != nil else { return nil }
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }
        for _ in 0..<argc { guard next() != nil else { return nil } }
        var config: String?
        let key = Array("CLAUDE_CONFIG_DIR=".utf8)
        while cursor < bytes.count, bytes[cursor] != 0 {
            guard let entry = next() else { return nil }
            // 不解码、不返回其他环境变量，尤其不能把凭证带到提示或日志。
            if entry.starts(with: key) {
                guard let value = String(bytes: entry.dropFirst(key.count), encoding: .utf8) else { return nil }
                config = value
            }
        }
        return ClaudeCodeEnvironment(configDirectory: config)
    }
}
