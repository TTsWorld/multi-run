import Foundation
import AppKit
import MultiRunCore
import Darwin

@main
struct MultiRunMain {
    static func prepareStartup(store: ProfileStore, registerUpdate: () throws -> Void) throws -> (FileLock, String?) {
        let lock = try store.acquireManagerLock()
        do { try registerUpdate(); return (lock, nil) }
        catch {
            let message = L("无法处理上一次更新：", "Couldn’t process the last update: ") + error.localizedDescription
            Log.write(message)
            return (lock, message)
        }
    }
    @MainActor
    static func main() {
        let options = LaunchEnvironment.prepareProcess()
        let paths = MultiRunPaths(override: options.root)
        AppLanguage.current = AppLanguage.atLaunch(options: options, preferences: paths.languagePreferences) { Bundle.main.preferredLocalizations }
        // 系统自带的菜单项按进程看到的偏好选语言。隔离环境不写偏好设置，只在本进程里盖一层。
        if paths.isIsolated {
            UserDefaults.standard.setVolatileDomain(["AppleLanguages": [AppLanguage.current.rawValue]], forName: UserDefaults.argumentDomain)
        }
        do {
            guard let arguments = LaunchArguments(Array(CommandLine.arguments.dropFirst())) else {
                throw MultiRunError(L("无法识别启动参数，请直接打开 Multi-run。", "Unrecognized launch arguments. Open Multi-run directly."))
            }
            Log.configure(file: paths.log)
            let updates = UpdateServices(paths: paths, options: options)
            let store = ProfileStore(paths: paths)
            let (lock, startupNotice) = try prepareStartup(store: store) {
                if let process = ProcessInspector.identity(pid: getpid()) { try updates.beginLaunch(process: process) }
            }
            let application = NSApplication.shared
            application.setActivationPolicy(options.quiet ? .accessory : .regular)
            let delegate = AppDelegate(store: store, options: options, managerLock: lock, launch: arguments, updates: updates, startupNotice: startupNotice)
            application.delegate = delegate
            withExtendedLifetime(delegate) { application.run() }
        } catch FileLockFailure.busy {
            DistributedManagerNotifications().showWindow(root: paths.support)
            return
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
