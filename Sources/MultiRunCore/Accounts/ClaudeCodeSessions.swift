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
        L("“\(name)”的 Claude Code 会话没有使用自己的目录，请在该窗口的 设置 → Claude Code → 环境变量 里加上 CLAUDE_CONFIG_DIR=\(expectedHome.path)，再新开一个会话。",
          "Claude Code sessions in “\(name)” aren’t using its own folder. In that window, go to Settings → Claude Code → Environment variables, add CLAUDE_CONFIG_DIR=\(expectedHome.path), and start a new session.")
    }
}

public final class ClaudeCodeSessions {
    private let processes: () -> [ClaudeCodeProcess]
    private let environment: (Int32) -> ClaudeCodeEnvironment?
    private var checkedAt: Date?
    private var issues: [ClaudeCodeDirectoryIssue] = []

    public init(processes: @escaping () -> [ClaudeCodeProcess] = ClaudeCodeSessions.currentProcesses,
                environment: @escaping (Int32) -> ClaudeCodeEnvironment? = ClaudeCodeSessions.currentEnvironment) {
        self.processes = processes; self.environment = environment
    }

    public func check(_ accounts: [ClaudeCodeAccount], defaultHome: URL, now: Date = Date()) -> [ClaudeCodeDirectoryIssue] {
        issues = issues.compactMap { issue in
            guard let account = accounts.first(where: { $0.id == issue.accountID }),
                  FileSafety.samePath(account.expectedHome ?? defaultHome, issue.expectedHome) else { return nil }
            return ClaudeCodeDirectoryIssue(accountID: account.id, name: account.name, pids: issue.pids, expectedHome: issue.expectedHome)
        }
        guard !accounts.isEmpty, checkedAt.map({ now.timeIntervalSince($0) >= 60 }) ?? true else { return issues }
        checkedAt = now
        let candidates = processes().map { ($0.pid, FileSafety.realPath($0.executable)) }
        issues = accounts.compactMap { account in
            let root = FileSafety.realPath(account.data.appendingPathComponent("claude-code")) + "/"
            let expected = account.expectedHome ?? defaultHome
            let pids = candidates.compactMap { pid, path -> Int32? in
                guard path.hasPrefix(root), path.hasSuffix("/claude.app/Contents/MacOS/claude"),
                      let env = environment(pid) else { return nil }
                var actual = defaultHome
                if let path = env.configDirectory {
                    guard path.hasPrefix("/") || path.hasPrefix("~/") else { return pid }
                    actual = path.hasPrefix("~/")
                        ? defaultHome.deletingLastPathComponent().appendingPathComponent(String(path.dropFirst(2)))
                        : URL(fileURLWithPath: path)
                }
                return FileSafety.samePath(actual, expected) ? nil : pid
            }.sorted()
            guard !pids.isEmpty else { return nil }
            return ClaudeCodeDirectoryIssue(accountID: account.id, name: account.name, pids: pids, expectedHome: expected)
        }
        return issues
    }

    public static func currentProcesses() -> [ClaudeCodeProcess] {
        let pids = (try? OpenFiles.currentPIDs()) ?? []
        return pids.compactMap { pid in
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            let executable = String(cString: path)
            guard executable.hasSuffix("/claude.app/Contents/MacOS/claude") else { return nil }
            return ClaudeCodeProcess(pid: pid, executable: URL(fileURLWithPath: executable))
        }
    }

    public static func currentEnvironment(_ pid: Int32) -> ClaudeCodeEnvironment? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) == MemoryLayout.size(ofValue: info),
              info.pbi_uid == getuid(), let identity = ProcessInspector.identity(pid: pid),
              let data = ProcessInspector.argumentData(pid: pid), ProcessInspector.identity(pid: pid) == identity else { return nil }
        return parseEnvironment(data)
    }

    public static func parseEnvironment(_ data: Data) -> ClaudeCodeEnvironment? {
        guard let offset = ProcessInspector.splitArguments(data)?.environmentOffset else { return nil }
        let rest = data.dropFirst(offset)
        let prefix = Data("CLAUDE_CONFIG_DIR=".utf8)
        var value: String?
        var remaining = rest[...]
        while !remaining.isEmpty {
            guard let end = remaining.firstIndex(of: 0) else { return nil }
            let entry = remaining[..<end]
            if entry.isEmpty { break }
            if entry.starts(with: prefix) {
                guard let decoded = String(data: Data(entry.dropFirst(prefix.count)), encoding: .utf8) else { return nil }
                value = decoded
            }
            remaining = remaining[remaining.index(after: end)...]
        }
        return ClaudeCodeEnvironment(configDirectory: value)
    }
}
