import Foundation

public struct ProcessIdentity: Hashable, Sendable {
    public let pid: pid_t
    public let startedAt: Date?
    public init(pid: pid_t, startedAt: Date?) { self.pid = pid; self.startedAt = startedAt }
}

public struct ApplicationProcess: Equatable, Sendable {
    public let identity: ProcessIdentity
    public let bundleIdentifier: String
    public let bundleURL: URL?
    public var arguments: [String]?
    public let isTerminated: Bool
    public init(pid: pid_t, startedAt: Date?, bundleIdentifier: String, bundleURL: URL? = nil,
                    arguments: [String]? = nil, isTerminated: Bool = false) {
        identity = ProcessIdentity(pid: pid, startedAt: startedAt)
        self.bundleIdentifier = bundleIdentifier; self.bundleURL = bundleURL
        self.arguments = arguments; self.isTerminated = isTerminated
    }
}

public enum DirectoryArgument: Equatable {
    case absent, path(String), invalid
}

public enum InstanceMatcher {
    public struct Result {
        public var assignments: [ProcessIdentity: UUID] = [:]
        public var bareCopies: [ProcessIdentity: UUID] = [:]
    }
    public static func directoryArgument(_ arguments: [String]) -> DirectoryArgument {
        var result: DirectoryArgument = .absent
        for (index, argument) in arguments.enumerated() {
            let path: String
            if argument == "--user-data-dir" {
                guard index + 1 < arguments.count else { return .invalid }
                path = arguments[index + 1]
            } else if argument.hasPrefix("--user-data-dir=") {
                path = String(argument.dropFirst("--user-data-dir=".count))
            } else { continue }
            guard result == .absent, path.hasPrefix("/") else { return .invalid }
            result = .path(path)
        }
        return result
    }
    public static func match(processes: [ApplicationProcess], profiles: [Profile], store: ProfileStore,
                                 bundleIdentifiers: [ClientKind: String], previous: [ProcessIdentity: UUID] = [:]) -> Result {
        var result = Result()
        for process in processes where !process.isTerminated {
            let candidates = profiles.filter { bundleIdentifiers[$0.client] == process.bundleIdentifier }
            guard let arguments = process.arguments else {
                if process.identity.startedAt != nil, let id = previous[process.identity],
                   candidates.contains(where: { $0.id == id }) {
                    result.assignments[process.identity] = id
                }
                continue
            }
            switch directoryArgument(arguments) {
            case .invalid: continue
            case .path(let path):
                let matches = candidates.filter {
                    store.directories(for: $0).data.map { FileSafety.samePath($0, URL(fileURLWithPath: path)) } ?? false
                }
                if matches.count == 1 { result.assignments[process.identity] = matches[0].id }
            case .absent:
                if let url = process.bundleURL, let id = RuntimeStore.owner(of: url, root: store.paths.runtimes) {
                    if candidates.contains(where: { $0.id == id && $0.origin != .system }) {
                        result.bareCopies[process.identity] = id
                    }
                } else if let profile = candidates.first(where: { $0.origin == .system }) {
                    result.assignments[process.identity] = profile.id
                }
            }
        }
        return result
    }
}
