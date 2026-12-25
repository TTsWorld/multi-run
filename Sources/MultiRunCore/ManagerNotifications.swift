import Foundation

public enum ManagerCommand: String, Codable, CaseIterable, Sendable { case login, update, show }

public struct ManagerControlRequest: Equatable, Sendable {
    public let root: String
    public let id: UUID
    public let command: ManagerCommand
    public let arguments: [String]
    public init(root: URL, id: UUID = UUID(), command: ManagerCommand, arguments: [String] = []) {
        self.root = FileSafety.realPath(root); self.id = id; self.command = command; self.arguments = arguments
    }
    var userInfo: [String: Any] { ["root": root, "id": id.uuidString, "command": command.rawValue, "arguments": arguments] }
    init?(_ info: [AnyHashable: Any]) {
        guard let root = info["root"] as? String, root.hasPrefix("/"), let text = info["id"] as? String, let id = UUID(uuidString: text),
              let name = info["command"] as? String, let command = ManagerCommand(rawValue: name), let arguments = info["arguments"] as? [String] else { return nil }
        self.init(root: URL(fileURLWithPath: root), id: id, command: command, arguments: arguments)
    }
}

public struct ManagerControlReply: Equatable, Sendable {
    public let root: String
    public let id: UUID
    public let result: String
    public let error: String?
    public init(request: ManagerControlRequest, result: String = "", error: String? = nil) {
        root = request.root; id = request.id; self.result = result; self.error = error
    }
    var userInfo: [String: Any] {
        var info: [String: Any] = ["root": root, "id": id.uuidString, "result": result]
        info["error"] = error
        return info
    }
    init?(_ info: [AnyHashable: Any]) {
        guard let root = info["root"] as? String, let text = info["id"] as? String, let id = UUID(uuidString: text),
              let result = info["result"] as? String, info["error"] == nil || info["error"] is String else { return nil }
        self.root = root; self.id = id; self.result = result; error = info["error"] as? String
    }
}

@MainActor
public protocol ManagerNotificationSystem: AnyObject {
    func send(_ request: ManagerControlRequest)
    func reply(_ reply: ManagerControlReply)
    func observeRequests(root: URL, handle: @escaping (ManagerControlRequest) async -> ManagerControlReply) -> () -> Void
    func observeReplies(root: URL, receive: @escaping (ManagerControlReply) -> Void) -> () -> Void
}

public extension ManagerNotificationSystem {
    func showWindow(root: URL) { send(ManagerControlRequest(root: root, command: .show)) }
    func request(root: URL, command: ManagerCommand, arguments: [String] = [], timeout: TimeInterval = 5) async throws -> String {
        let request = ManagerControlRequest(root: root, command: command, arguments: arguments)
        var response: ManagerControlReply?
        let stop = observeReplies(root: root) { reply in
            if reply.id == request.id && reply.root == request.root { response = reply }
        }
        defer { stop() }
        send(request)
        let deadline = ContinuousClock.now + .milliseconds(Int64(timeout * 1000))
        while response == nil {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw MultiRunError(L("Multi-run 在 5 秒内没有回复，请确认应用仍在运行后重试。", "Multi-run didn’t reply within 5 seconds. Make sure the app is still running and try again.")) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if let error = response?.error { throw MultiRunError(error) }
        return response?.result ?? ""
    }
}

@MainActor
public final class DistributedManagerNotifications: ManagerNotificationSystem {
    public static let requestName = Notification.Name("dev.multirun.control")
    public static let replyName = Notification.Name("dev.multirun.control.reply")
    public init() {}
    public func send(_ request: ManagerControlRequest) {
        DistributedNotificationCenter.default().postNotificationName(Self.requestName, object: request.root, userInfo: request.userInfo, deliverImmediately: true)
    }
    public func reply(_ reply: ManagerControlReply) {
        DistributedNotificationCenter.default().postNotificationName(Self.replyName, object: reply.root, userInfo: reply.userInfo, deliverImmediately: true)
    }
    public func observeRequests(root: URL, handle: @escaping (ManagerControlRequest) async -> ManagerControlReply) -> () -> Void {
        let center = DistributedNotificationCenter.default(), path = FileSafety.realPath(root)
        let token = center.addObserver(forName: Self.requestName, object: path, queue: .main) { [weak self] notification in
            guard let request = ManagerControlRequest(notification.userInfo ?? [:]), request.root == path else { return }
            Task { @MainActor in self?.reply(await handle(request)) }
        }
        return { center.removeObserver(token) }
    }
    public func observeReplies(root: URL, receive: @escaping (ManagerControlReply) -> Void) -> () -> Void {
        let center = DistributedNotificationCenter.default(), path = FileSafety.realPath(root)
        let token = center.addObserver(forName: Self.replyName, object: path, queue: .main) { notification in
            guard let reply = ManagerControlReply(notification.userInfo ?? [:]), reply.root == path else { return }
            receive(reply)
        }
        return { center.removeObserver(token) }
    }
}

@MainActor
public final class RecordingManagerNotifications: ManagerNotificationSystem {
    private let recorder: SystemCallRecorder
    private var requests: [UUID: (String, (ManagerControlRequest) async -> ManagerControlReply)] = [:]
    private var replies: [UUID: (String, (ManagerControlReply) -> Void)] = [:]
    public init(recorder: SystemCallRecorder) { self.recorder = recorder }
    public var observerCount: Int { requests.count + replies.count }
    public func send(_ request: ManagerControlRequest) {
        recorder.record("manager.control", [request.root, request.id.uuidString, request.command.rawValue] + request.arguments)
        for (root, handle) in requests.values where root == request.root {
            Task { @MainActor in self.reply(await handle(request)) }
        }
    }
    public func reply(_ reply: ManagerControlReply) {
        recorder.record("manager.reply", [reply.root, reply.id.uuidString, reply.error == nil ? L("成功", "Succeeded") : L("失败", "Failed")])
        for (root, receive) in replies.values where root == reply.root { receive(reply) }
    }
    public func observeRequests(root: URL, handle: @escaping (ManagerControlRequest) async -> ManagerControlReply) -> () -> Void {
        let id = UUID(); requests[id] = (FileSafety.realPath(root), handle)
        return { [weak self] in self?.requests[id] = nil }
    }
    public func observeReplies(root: URL, receive: @escaping (ManagerControlReply) -> Void) -> () -> Void {
        let id = UUID(); replies[id] = (FileSafety.realPath(root), receive)
        return { [weak self] in self?.replies[id] = nil }
    }
}
