import CoreGraphics
import Foundation
import MultiRunCore
import Darwin

@main
struct ProfileActions {
    @MainActor
    static func main() async {
        do {
            guard let value = ProcessInfo.processInfo.environment["MULTIRUN_HOME"], value.hasPrefix("/private/tmp/") else {
                throw MultiRunError("测试工具只接受本轮临时目录。")
            }
            let store = ProfileStore(paths: MultiRunPaths(override: URL(fileURLWithPath: value)))
            let candidates = ImportScanner(paths: store.paths).scan(existing: try store.load(), store: store)
            let args = Array(CommandLine.arguments.dropFirst())
            switch args.first {
            case "launcher":
                guard args.count == 3, let profile = try store.load().first(where: { $0.id.uuidString == args[1] }) else { throw MultiRunError("启动器测试需要有效分身 ID 和受控 open 路径。") }
                let controlledOpen = URL(fileURLWithPath: args[2])
                guard controlledOpen.resolvingSymlinksInPath().path.hasPrefix(store.paths.isolatedRoot!.resolvingSymlinksInPath().path + "/") else { throw MultiRunError("受控 open 必须在本轮临时目录里。") }
                let locator = ClientLocator(options: DevelopmentOptions(environment: ProcessInfo.processInfo.environment))
                guard let official = locator.find(profile.client) else { throw MultiRunError("没有找到本轮假客户端。") }
                let plan = try LaunchPlan(profile: profile, applicationURL: official.url, directories: store.directories(for: profile))
                let definition = LauncherDefinition(id: profile.id, client: profile.client, name: profile.name, application: official.url,
                                                    arguments: plan.arguments, environment: plan.environment,
                                                    icon: Data(),
                                                    copyDirectory: store.paths.runtimes.appendingPathComponent(profile.id.uuidString))
                let generated = LauncherStore(root: store.paths.launchers, system: RecordingLauncherSystem(recorder: SystemCallRecorder(file: store.paths.systemCalls)), openCommand: controlledOpen)
                let result = try generated.sync([definition])
                guard let app = result.applications[profile.id] else { throw MultiRunError("测试启动器没有生成。") }
                print(app.appendingPathComponent("Contents/MacOS/launch").path)
            case "control":
                guard args.count >= 2, let command = ManagerCommand(rawValue: args[1]) else { throw MultiRunError("控制命令无效。") }
                let result = try await DistributedManagerNotifications().request(root: store.paths.support, command: command, arguments: Array(args.dropFirst(2)))
                print(result)
            case "windows":
                // 指定进程在屏幕上的普通窗口数，菜单栏图标等小窗口不算。
                guard args.count == 2, let pid = Int(args[1]) else { throw MultiRunError("请给出进程号。") }
                let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
                print(windows.filter { window in
                    let bounds = window[kCGWindowBounds as String] as? [String: Any]
                    return window[kCGWindowOwnerPID as String] as? Int == pid && window[kCGWindowLayer as String] as? Int == 0
                        && (bounds?["Width"] as? Double ?? 0) > 200 && (bounds?["Height"] as? Double ?? 0) > 200
                }.count)
            case "scan":
                let rows: [[String: Any]] = candidates.map { candidate in
                    var row: [String: Any] = ["id": candidate.id, "name": candidate.name, "client": candidate.client.rawValue, "data": candidate.data.path]
                    if let id = candidate.recoveredProfile?.id { row["recoveredID"] = id.uuidString }
                    return row
                }
                print(String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self))
            case "import":
                guard args.count == 2, let candidate = candidates.first(where: { $0.id == args[1] }) else { throw MultiRunError("没有找到导入候选。") }
                let profile: Profile
                if let recovered = candidate.recoveredProfile { profile = try store.recover(recovered) }
                else { profile = try store.importProfile(client: candidate.client, name: candidate.name, data: candidate.data, home: candidate.home) }
                print(profile.id.uuidString)
            default: throw MultiRunError("测试工具不认识这个命令。")
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
        }
    }
}
