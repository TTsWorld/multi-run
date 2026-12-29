import AppKit
import Darwin

struct ScreenWindow {
    let id: Int
    let pid: pid_t
    let width: Int
    let height: Int
}

func windows() -> [ScreenWindow] {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
    let displays = ids.prefix(Int(count)).map(CGDisplayBounds)
    return rows.compactMap { row in
        guard row[kCGWindowLayer as String] as? Int == 0,
              let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
              let id = row[kCGWindowNumber as String] as? Int,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = row[kCGWindowBounds as String] as? [String: Double],
              let width = bounds["Width"], let height = bounds["Height"],
              let x = bounds["X"], let y = bounds["Y"],
              width > 0, height > 0,
              displays.contains(where: { !$0.intersection(CGRect(x: x, y: y, width: width, height: height)).isEmpty }) else { return nil }
        return ScreenWindow(id: id, pid: pid, width: Int(width), height: Int(height))
    }
}

func executable(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return String(cString: buffer)
}

func testBundle(_ pid: pid_t, executable: String) -> String? {
    guard URL(fileURLWithPath: executable).lastPathComponent == "xctest" else { return nil }
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/ps")
    task.arguments = ["-p", String(pid), "-o", "command="]
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
    return text.split(whereSeparator: \.isWhitespace).map(String.init).first { $0.hasPrefix("/") && $0.hasSuffix(".xctest") }
}

func record(_ type: String, pid: pid_t, width: Int = 0, height: Int = 0, to output: FileHandle) {
    guard let path = executable(pid) else { return }
    var row: [String: Any] = ["time": Date().timeIntervalSince1970, "type": type,
                              "path": path, "pid": pid, "width": width, "height": height]
    if let bundle = testBundle(pid, executable: path) { row["testBundle"] = bundle }
    if let data = try? JSONSerialization.data(withJSONObject: row) {
        output.write(data + Data([10]))
    }
}

func screenLocked() -> Bool? {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
    return session["CGSSessionScreenIsLocked"] as? Bool ?? false
}

func watch(_ outputPath: String, stop: String) throws {
    _ = FileManager.default.createFile(atPath: outputPath, contents: nil)
    let output = try FileHandle(forWritingTo: URL(fileURLWithPath: outputPath))
    defer { try? output.close() }
    let workspace = NSWorkspace.shared
    if let app = workspace.frontmostApplication {
        record("front", pid: app.processIdentifier, to: output)
    }
    let token = workspace.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { notification in
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            record("front", pid: app.processIdentifier, to: output)
        }
    }
    defer { workspace.notificationCenter.removeObserver(token) }
    var seen = Set<String>()
    var previousLock: String?
    while true {
        let locked = screenLocked().map { $0 ? "locked" : "unlocked" } ?? "unknown"
        if locked != previousLock {
            let row: [String: Any] = ["time": Date().timeIntervalSince1970, "type": "lock", "state": locked]
            output.write(try JSONSerialization.data(withJSONObject: row) + Data([10]))
            previousLock = locked
        }
        if FileManager.default.fileExists(atPath: stop) { break }
        let current = windows()
        for window in current where !seen.contains("\(window.pid):\(window.id)") {
            record("window", pid: window.pid, width: window.width, height: window.height, to: output)
        }
        seen = Set(current.map { "\($0.pid):\($0.id)" })
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
}

func loginLaunch(_ path: String) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.createsNewApplicationInstance = true
    configuration.environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("MULTIRUN_") || $0.key == "HOME" }
    let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                      transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
    configuration.appleEvent = event
    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration) { app, error in
        if let app {
            print(app.processIdentifier)
            exit(0)
        }
        fputs("登录项启动失败：\(String(describing: error))\n", stderr)
        exit(1)
    }
    RunLoop.current.run()
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "windows":
    let pids = Set(args.dropFirst().compactMap { pid_t($0) })
    for window in windows() where pids.contains(window.pid) {
        print(window.pid, window.width, window.height)
    }
case "handler" where args.count == 2:
    if let url = URL(string: args[1] + "://test") {
        print(NSWorkspace.shared.urlForApplication(toOpen: url)?.path ?? "")
    }
case "ready" where args.count == 2:
    if let pid = pid_t(args[1]), NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == true {
        print("yes")
    }
case "lock":
    print(screenLocked().map { $0 ? "locked" : "unlocked" } ?? "unknown")
case "front":
    if let app = NSWorkspace.shared.frontmostApplication {
        print(app.processIdentifier, app.bundleIdentifier ?? "")
    }
case "login-launch" where args.count == 2:
    loginLaunch(args[1])
case "watch" where args.count == 3:
    try watch(args[1], stop: args[2])
default:
    fputs("小工具参数无效\n", stderr)
    exit(1)
}
