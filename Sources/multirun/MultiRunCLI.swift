import Foundation
import MultiRunCore
import Darwin

@main
struct MultiRunCLI {
    @MainActor
    static func main() async {
        let original = ProcessInfo.processInfo.environment
        let arguments = Array(CommandLine.arguments.dropFirst())
        let options = LaunchEnvironment.prepareCommand(arguments.first, environment: { original })
        let paths = MultiRunPaths(override: options.root)
        AppLanguage.current = AppLanguage.atLaunch(options: options, preferences: paths.languagePreferences, system: SystemLanguagePreferences.preferred)
        Log.configure(file: paths.log)
        do {
            let store = ProfileStore(paths: paths)
            let locator = ClientLocator(options: options)
            let commands = CLICommands(store: store, locator: locator, environment: original)
            try await commands.run(arguments)
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}

@MainActor
struct CLICommands {
    let store: ProfileStore
    let locator: ClientLocator
    let controller: InstanceController
    let accountLaunchers: AccountLaunchers
    let loginPort: LoginPort?
    let environment: [String: String]
    let notifications: any ManagerNotificationSystem
    let updater: Updater?
    let target: URL
    var output: (String) -> Void
    var diagnostic: (String) -> Void
    var confirm: (String) -> Bool
    var execute: (URL, [String], [String: String]) throws -> Void

    init(store: ProfileStore, locator: ClientLocator, controller: InstanceController? = nil, environment: [String: String],
         output: @escaping (String) -> Void = { print($0) }, diagnostic: @escaping (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }, notifications: (any ManagerNotificationSystem)? = nil,
         updater: Updater? = nil, target: URL = ApplicationBundle.url, confirm: ((String) -> Bool)? = nil,
         execute: ((URL, [String], [String: String]) throws -> Void)? = nil,
         accountLaunchers: AccountLaunchers? = nil, loginPort: LoginPort? = nil) {
        self.store = store; self.locator = locator; self.environment = environment
        self.notifications = notifications ?? DistributedManagerNotifications()
        self.updater = updater; self.target = target
        self.controller = controller ?? InstanceController(store: store, locator: locator)
        self.accountLaunchers = accountLaunchers ?? AccountLaunchers(store: store, locator: locator)
        self.loginPort = loginPort
        self.output = output
        self.diagnostic = diagnostic
        self.confirm = confirm ?? { prompt in
            guard isatty(STDIN_FILENO) != 0 else { return false }
            FileHandle.standardError.write(Data((prompt + " [y/N] ").utf8))
            return ["y", "yes"].contains(readLine()?.lowercased() ?? "")
        }
        self.execute = execute ?? Self.exec
    }

    static var usage: MultiRunError {
        MultiRunError(L("""
        用法：
          multirun list [--json]
          multirun add <claude|codex> <名称>
          multirun open <分身>… | --all [claude|codex] [--json]
          multirun quit <分身>… | --all [claude|codex]
          multirun login <分身>
          multirun update [--check]
          multirun rename <分身> <新名称>
          multirun color <分身> <颜色>
          multirun move <分身> <up|down|序号>
          multirun duplicate <分身> <新名称> [--quit] [--with-history]
          multirun group list
          multirun group set <分身> <分组|default|none>
          multirun group create <claude|codex> <名称> [--from default|<分身>]
          multirun group delete <claude|codex> <名称> [--yes]
          multirun remove <分身>
          multirun delete <分身> [--yes]
          multirun path <分身> [--home]
          multirun env <分身>
          multirun code <分身> [参数…]
          multirun version
          multirun help
        简写：ls=list、new=add、close=quit、signin=login、dup=duplicate、rm=remove、mv=move、upgrade=update。
        """, """
        Usage:
          multirun list [--json]
          multirun add <claude|codex> <name>
          multirun open <profile>… | --all [claude|codex] [--json]
          multirun quit <profile>… | --all [claude|codex]
          multirun login <profile>
          multirun update [--check]
          multirun rename <profile> <new-name>
          multirun color <profile> <color>
          multirun move <profile> <up|down|number>
          multirun duplicate <profile> <new-name> [--quit] [--with-history]
          multirun group list
          multirun group set <profile> <group|default|none>
          multirun group create <claude|codex> <name> [--from default|<profile>]
          multirun group delete <claude|codex> <name> [--yes]
          multirun remove <profile>
          multirun delete <profile> [--yes]
          multirun path <profile> [--home]
          multirun env <profile>
          multirun code <profile> [args…]
          multirun version
          multirun help
        Short forms: ls=list, new=add, close=quit, signin=login, dup=duplicate, rm=remove, mv=move, upgrade=update.
        """))
    }
    func profile(_ selector: String, exact: Bool = false, allowNumber: Bool = true) throws -> Profile {
        try ProfileSelector.match(selector, in: store.listed(), exact: exact, allowNumber: allowNumber)
    }
    func run(_ arguments: [String]) async throws {
        let args = Array(arguments.dropFirst())
        switch arguments.first {
        case "list", "ls": try list(args)
        case "add", "new": try add(args)
        case "open": try await open(args)
        case "quit", "close": try await quit(args)
        case "rename": try rename(args)
        case "color": try color(args)
        case "move", "mv": try move(args)
        case "remove", "rm": try await remove(args)
        case "delete": try await delete(args)
        case "path": try path(args)
        case "env": try env(args)
        case "code": try code(args)
        case "version": try version(args)
        case "login", "signin": try await login(args)
        case "duplicate", "dup": try await duplicate(args)
        case "group": try await group(args)
        case "update", "upgrade": try await update(args)
        case "help", "--help", "-h", nil: output(Self.usage.message)
        default: throw Self.usage
        }
    }
    func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
