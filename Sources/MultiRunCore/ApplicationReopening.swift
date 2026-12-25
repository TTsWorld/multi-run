import Foundation

// 换语言后：这个进程退出，再打开一份。
@MainActor
public protocol ApplicationReopening: AnyObject {
    func schedule() throws
    func cancel()
}

@MainActor
public final class SystemApplicationReopener: ApplicationReopening {
    private let application: URL
    private let environment: [String: String]
    private var waiter: Process?
    public init(application: URL, environment: [String: String]) {
        self.application = application; self.environment = environment
    }
    public func schedule() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.script(application: application, environment: environment, parentPID: ProcessInfo.processInfo.processIdentifier)]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        waiter = process
    }
    public func cancel() { waiter?.terminate(); waiter = nil }

    // 旧进程完全退出后锁才放开，新进程要能拿到。30 秒还没退出就放弃。
    public nonisolated static func script(application: URL, environment: [String: String], parentPID: Int32, commands: URL? = nil) -> String {
        func command(_ path: String) -> String { SystemCommands.quote(commands?.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent).path ?? path) }
        let variables = environment.keys.sorted().map { " --env " + SystemCommands.quote($0 + "=" + environment[$0]!) }.joined()
        return """
        i=0
        while \(command("/bin/kill")) -0 \(parentPID) 2>/dev/null; do
          [ "$i" -ge 300 ] && exit 1
          \(command("/bin/sleep")) 0.1
          i=$((i+1))
        done
        exec \(command("/usr/bin/open")) -n \(SystemCommands.quote(application.path))\(variables) --args --language-restart
        """
    }
}

@MainActor
public final class RecordingApplicationReopener: ApplicationReopening {
    private let recorder: SystemCallRecorder
    public var failure: Error?
    public init(recorder: SystemCallRecorder) { self.recorder = recorder }
    public func schedule() throws {
        if let failure { throw failure }
        recorder.record("application.reopen", ["--language-restart"])
    }
    public func cancel() { recorder.record("application.reopen.cancel") }
}
