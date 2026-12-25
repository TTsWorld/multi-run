import Foundation
import MultiRunCore

extension CLICommands {
    func forward(_ command: ManagerCommand, _ args: [String]) async throws -> String? {
        guard try store.managerIsRunning() else { return nil }
        return try await notifications.request(root: store.paths.support, command: command, arguments: args)
    }
    func update(_ args: [String]) async throws {
        guard args.isEmpty || args == ["--check"] else { throw Self.usage }
        if args == ["--check"] {
            let options = DevelopmentOptions(environment: environment, applicationURL: target)
            let engine = updater ?? UpdateServices(paths: store.paths, options: options).updater(preferences: UpdatePreferences(), restorePendingUpdate: false)
            output(try await runUpdateCommand(args, updater: engine))
            return
        }
        if let reply = try await forward(.update, args) { output(reply); return }
        let options = DevelopmentOptions(environment: environment, applicationURL: target)
        let engine: Updater
        if let updater { engine = updater }
        else { engine = try UpdateServices(paths: store.paths, options: options).updater(preferences: SettingsStore.read(paths: store.paths).updatePreferences) }
        output(try await runUpdateCommand(args, updater: engine))
    }
}
