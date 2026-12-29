import AppKit
import CryptoKit
import Darwin

@MainActor
final class ClientDelegate: NSObject, NSApplicationDelegate {
    private var instanceLock: Int32?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let directory = Bundle.main.object(forInfoDictionaryKey: "MultiRunLogDirectory") as? String else { NSApp.terminate(nil); return }
        let environment = ProcessInfo.processInfo.environment
        let selectors = ["CLAUDE_CONFIG_DIR", "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH"]
        let arguments = CommandLine.arguments
        var dataDirectory: String?
        for (index, argument) in arguments.enumerated() {
            if argument.hasPrefix("--user-data-dir=") { dataDirectory = String(argument.dropFirst("--user-data-dir=".count)) }
            else if argument == "--user-data-dir", index + 1 < arguments.count { dataDirectory = arguments[index + 1] }
        }
        var record: [String: Any] = [
            "pid": getpid(), "bundlePath": Bundle.main.bundleURL.path,
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "userDataDir": dataDirectory as Any? ?? NSNull(),
            "otherEnvironmentKeys": environment.keys.filter { !selectors.contains($0) }.sorted()
        ]
        for key in selectors { record[key] = environment[key] as Any? ?? NSNull() }
        do {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var rejected = false
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("single-instance").path) {
                let key = dataDirectory.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } ?? "default"
                let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
                let path = folder.appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "unknown")-\(hash).lock")
                let descriptor = Darwin.open(path.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else { NSApp.terminate(nil); return }
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { instanceLock = descriptor }
                else {
                    rejected = errno == EWOULDBLOCK
                    Darwin.close(descriptor)
                    guard rejected else { NSApp.terminate(nil); return }
                }
                record["singleInstanceRejected"] = rejected
            }
            var line = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            line.append(10)
            let descriptor = Darwin.open(folder.appendingPathComponent("launches.jsonl").path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { NSApp.terminate(nil); return }
            defer { flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
            guard flock(descriptor, LOCK_EX) == 0 else { NSApp.terminate(nil); return }
            _ = line.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if rejected { NSApp.terminate(nil); return }
        } catch { NSApp.terminate(nil); return }
        Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }.tolerance = 0.5
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let instanceLock { Darwin.close(instanceLock) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateNow }
}

@main
struct FakeClient {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        // 去掉 LSUIElement 的副本要和真实客户端一样是普通应用，系统才会发启动和退出通知。
        let background = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true
        application.setActivationPolicy(background ? .accessory : .regular)
        let delegate = ClientDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
