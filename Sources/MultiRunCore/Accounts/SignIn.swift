// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import Darwin

public final class SignInLog {
    private let url: URL
    private var offset: UInt64 = 0
    private var identity: UInt64?
    private var pending = Data()
    public private(set) var sawBrowser = false
    public private(set) var completed = false

    public init(file: URL) throws {
        url = file
        if FileSafety.info(file) != nil {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0 else { throw MultiRunError(L("无法读取 Claude 登录日志的位置，请稍后重试。", "Can’t read the Claude sign-in log. Try again in a moment.")) }
            offset = UInt64(max(0, info.st_size)); identity = UInt64(info.st_ino)
        }
    }

    @discardableResult
    public func poll() throws -> Bool {
        guard !completed else { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return false }
        if UInt64(info.st_ino) != identity || UInt64(max(0, info.st_size)) < offset {
            offset = 0; pending.removeAll()
        }
        identity = UInt64(info.st_ino)
        try handle.seek(toOffset: offset)
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            offset += UInt64(chunk.count)
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                let result = Self.scan([line], sawBrowser: sawBrowser)
                sawBrowser = result.sawBrowser
                if result.done { completed = true; pending.removeAll(); return true }
            }
        }
        return false
    }

    public static func scan(_ lines: [String], sawBrowser: Bool) -> (sawBrowser: Bool, done: Bool) {
        var saw = sawBrowser
        for line in lines {
            if line.contains("[Auth] Using system browser") || line.contains("[Auth] Starting ASWebAuth") { saw = true }
            if line.contains("[Auth] ASWebAuth completed") || line.contains("claudeURLHandler: login") { return (true, true) }
            if saw && line.contains("account active and logged in") { return (saw, true) }
        }
        return (saw, false)
    }
}

public protocol LoginPortSystem {
    func isAvailable(_ port: UInt16) throws -> Bool
}

public struct LoginPort {
    public let port: UInt16
    private let system: LoginPortSystem
    public init(port: UInt16 = 1455, system: LoginPortSystem = SocketLoginPortSystem()) { self.port = port; self.system = system }
    public func isAvailable() throws -> Bool { try system.isAvailable(port) }
}

public final class RecordingLoginPortSystem: LoginPortSystem {
    public var occupied: Set<UInt16>
    private let recorder: SystemCallRecorder
    public init(recorder: SystemCallRecorder, occupied: Set<UInt16> = []) { self.recorder = recorder; self.occupied = occupied }
    public func isAvailable(_ port: UInt16) throws -> Bool { recorder.record("login-port.probe", [String(port)]); return !occupied.contains(port) }
}

public struct SocketLoginPortSystem: LoginPortSystem {
    private let makeSocket: () -> Int32
    private let setOption: (Int32, Int32, Int32, Int32) -> Int32
    private let bindAddress: (Int32, inout sockaddr_in) -> Int32
    private let closeSocket: (Int32) -> Void
    public init() {
        self.init(makeSocket: { socket(AF_INET, SOCK_STREAM, 0) }, setOption: { fd, level, option, setting in
            var value = setting
            return setsockopt(fd, level, option, &value, socklen_t(MemoryLayout<Int32>.size))
        }, bindAddress: { fd, address in
            withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }, closeSocket: { Darwin.close($0) })
    }
    init(makeSocket: @escaping () -> Int32, setOption: @escaping (Int32, Int32, Int32, Int32) -> Int32,
         bindAddress: @escaping (Int32, inout sockaddr_in) -> Int32, closeSocket: @escaping (Int32) -> Void) {
        self.makeSocket = makeSocket; self.setOption = setOption; self.bindAddress = bindAddress; self.closeSocket = closeSocket
    }
    public func isAvailable(_ port: UInt16) throws -> Bool {
        let fd = makeSocket()
        guard fd >= 0 else { throw MultiRunError(L("无法检查 Codex 登录端口，请稍后重试。", "Can’t check the Codex sign-in port. Try again in a moment.")) }
        defer { closeSocket(fd) }
        guard setOption(fd, SOL_SOCKET, SO_REUSEADDR, 1) == 0 else { throw MultiRunError(L("无法设置 Codex 登录端口的复用选项，请稍后重试。", "Couldn’t set up the Codex sign-in port. Try again in a moment.")) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = bindAddress(fd, &address)
        if result == 0 { return true }
        if errno == EADDRINUSE { return false }
        throw MultiRunError(L("无法检查 127.0.0.1:\(port)，请检查本机网络设置后重试。", "Can’t check 127.0.0.1:\(port). Check your local network settings and try again."))
    }
}
