import Foundation

public struct CommandResult: Equatable, Sendable {
    public var status: Int32
    public var output: String
    public init(status: Int32 = 0, output: String = "") { self.status = status; self.output = output }
    public func requireSuccess(_ operation: String) throws {
        guard status == 0 else { throw MultiRunError(L("\(operation)失败（退出码 \(status)），请检查权限后重试。", "\(operation) failed (exit code \(status)). Check your permissions and try again.")) }
    }
}

public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult
}

public struct SystemCommandRunner: CommandRunning {
    public init() {}
    public func run(_ executable: String, _ arguments: [String]) async throws -> CommandResult {
        return try await withCheckedThrowingContinuation { continuation in
            // 解压和校验可能很久，不能占用主线程。
            DispatchQueue.global(qos: .utility).async {
                do {
                    let process = Process(), pipe = Pipe()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    process.standardOutput = pipe; process.standardError = pipe
                    process.standardInput = FileHandle.nullDevice
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(returning: CommandResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self)))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

public enum SystemCommands {
    public static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
