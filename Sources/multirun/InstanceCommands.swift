import Foundation
import MultiRunCore

extension CLICommands {
    func targets(_ args: [String]) throws -> [Profile] {
        let profiles = try store.listed()
        if args.first == "--all" {
            guard args.count <= 2 else { throw Self.usage }
            let client = args.count == 2 ? ClientKind(rawValue: args[1]) : nil
            guard args.count == 1 || client != nil else { throw Self.usage }
            return profiles.filter { client == nil || $0.client == client }
        }
        guard !args.isEmpty, args.allSatisfy({ !$0.hasPrefix("--") }) else { throw Self.usage }
        var seen: Set<UUID> = []
        return try args.map { try ProfileSelector.match($0, in: profiles) }.filter { seen.insert($0.id).inserted }
    }
    func open(_ args: [String]) async throws {
        let asJSON = args.contains("--json")
        let selected = try targets(args.filter { $0 != "--json" })
        var results: [ProfileListing] = [], errors: [String] = []
        for profile in selected {
            do {
                let pid = try await controller.open(profile)
                if asJSON { if let entry = try controller.listings().first(where: { $0.profile.id == profile.id }) { results.append(entry) } }
                else { output(String(pid)) }
            } catch { errors.append(L("\(profile.qualifiedName)：\(error.localizedDescription)", "\(profile.qualifiedName): \(error.localizedDescription)")) }
        }
        if asJSON { output(try json(results)) }
        if !errors.isEmpty { throw MultiRunError(errors.joined(separator: "\n")) }
    }
    func quit(_ args: [String]) async throws {
        let selected = try targets(args)
        try controller.refresh()
        let tasks = selected.map { profile in
            (profile, controller.state(for: profile) != .stopped, Task { @MainActor () -> String? in
                do { try await controller.quitAndWait(profile) }
                catch { return L("\(profile.qualifiedName)：\(error.localizedDescription)", "\(profile.qualifiedName): \(error.localizedDescription)") }
                // 多等一会儿方便接着 delete；客户端确实退出了，等不到目录也算成功。
                try? await controller.waitForQuitFiles(profile)
                return nil
            })
        }
        let all = args.first == "--all"
        var errors: [String] = [], quitAny = false
        for (profile, running, task) in tasks {
            if let error = await task.value { errors.append(error) }
            else if running { output(L("已退出 \(profile.qualifiedName)。", "Quit \(profile.qualifiedName).")); quitAny = true }
            else if !all { output(L("\(profile.qualifiedName) 没有在运行。", "\(profile.qualifiedName) isn’t running.")) }
        }
        if all && !quitAny && errors.isEmpty { output(L("没有正在运行的分身。", "No profiles are running.")) }
        if !errors.isEmpty { throw MultiRunError(errors.joined(separator: "\n")) }
    }
}
