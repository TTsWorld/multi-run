// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

extension InstanceController {
    // 只等主进程退出。等目录空出来可能失败，调用方要先知道客户端已经关掉了，才能在失败时重新打开。
    public func quitAndWait(_ profile: Profile, timeout: TimeInterval = 20) async throws {
        try refresh()
        try await quit(profile)
        let deadline = now().addingTimeInterval(timeout)
        while instances[profile.id]?.isEmpty == false {
            guard now() < deadline else { throw MultiRunError(L("客户端仍在运行，可能在等你确认。请检查客户端窗口。", "The client is still running and may be waiting for you to confirm something. Check its window.")) }
            try Task.checkCancellation()
            await pause()
            try refresh()
        }
    }
    public func waitForQuitFiles(_ profile: Profile, directories: [URL]? = nil) async throws {
        guard let recorded = recentQuits[profile.id] else { return }
        let releaseDeadline = recorded ?? now().addingTimeInterval(10)
        recentQuits[profile.id] = releaseDeadline
        let directories = directories ?? (profile.origin == .managed ? [store.managedRoot(for: profile)] : [store.actualDirectories(for: profile).data, store.actualDirectories(for: profile).home].compactMap { $0 })
        let inspector = accounts.openFiles
        while true {
            try Task.checkCancellation()
            let users = try await Task.detached(priority: .utility) {
                try directories.flatMap { try inspector.processes(using: $0) }
            }.value
            try Task.checkCancellation()
            guard !users.isEmpty else { return }
            guard now() < releaseDeadline else { throw directoryInUseError(users) }
            await pause()
        }
    }

    public func openAll(_ client: ClientKind? = nil) async -> [String] {
        var errors: [String] = []
        do { try refresh() } catch { return [error.localizedDescription] }
        let ordered = ClientKind.allCases.flatMap { kind in profiles.filter { $0.client == kind && (client == nil || kind == client) } }
        for profile in ordered {
            do { _ = try await open(profile) }
            catch { errors.append(L("\(ClientSpec(profile.client).title) · \(profile.name)：\(error.localizedDescription)", "\(ClientSpec(profile.client).title) · \(profile.name): \(error.localizedDescription)")) }
        }
        if !errors.isEmpty { report(errors.joined(separator: "\n")) }
        return errors
    }

    public func quitAll(_ client: ClientKind? = nil, includeDefault: Bool = true) async -> [String] {
        do { try refresh() } catch { return [error.localizedDescription] }
        let targets = profiles.filter { (client == nil || $0.client == client) && (includeDefault || $0.origin != .system) }
        var tasks: [Task<String?, Never>] = []
        for profile in targets {
            tasks.append(Task { @MainActor in
                do { try await self.quit(profile); return nil }
                catch { return L("\(profile.name)：\(error.localizedDescription)", "\(profile.name): \(error.localizedDescription)") }
            })
        }
        var errors: [String] = []
        for task in tasks { if let message = await task.value { errors.append(message) } }
        if !errors.isEmpty { report(errors.joined(separator: "\n")) }
        return errors
    }

    public func openAtLaunch(isRestart: Bool = false) {
        guard !isRestart else { return }
        launchTask = Task { [weak self] in
            guard let self else { return }
            let deadline = self.now().addingTimeInterval(1)
            while self.now() < deadline { if Task.isCancelled { return }; await self.pause() }
            do { try self.refresh() } catch { return }
            let ordered = ClientKind.allCases.flatMap { kind in self.profiles.filter { $0.client == kind && $0.opensAtLaunch } }
            for profile in ordered {
                guard !Task.isCancelled else { return }
                if self.state(for: profile) == .stopped { _ = try? await self.open(profile) }
            }
        }
    }

    public func prepareForTermination(quitClients: Bool, isUpdateRestart: Bool = false) async {
        stopMonitoring()
        guard quitClients, !isUpdateRestart else { return }
        try? refresh()
        let targets = profiles.filter { $0.origin != .system }
        var remaining = targets.count
        let tasks = targets.map { profile in Task { @MainActor in
            defer { remaining -= 1 }
            try? await self.quit(profile)
        } }
        let deadline = now().addingTimeInterval(8)
        while remaining > 0 && now() < deadline { await pause() }
        for task in tasks { task.cancel() }
    }

}
