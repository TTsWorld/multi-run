import Foundation

extension InstanceController {
    public func quitAndWait(_ profile: Profile, timeout: TimeInterval = 20) async throws {
        try await quit(profile)
        let deadline = now().addingTimeInterval(timeout)
        while true {
            try Task.checkCancellation()
            try refresh()
            if instances[profile.id] == nil { return }
            guard now() < deadline else { throw MultiRunError(Self.confirmationMessage) }
            await pause()
        }
    }

    public func waitForQuitFiles(_ profile: Profile, directories: [URL]? = nil) async throws {
        guard let stopped = recentlyQuit[profile.id], now().timeIntervalSince(stopped) <= 10 else { return }
        let actual = store.actualDirectories(for: profile)
        let urls = directories ?? (profile.origin == .managed ? [store.managedRoot(for: profile)] : [actual.data, actual.home].compactMap { $0 })
        let deadline = stopped.addingTimeInterval(10)
        let accounts = self.accounts
        while true {
            try Task.checkCancellation()
            // 目录扫描可能尚未结束，取消等待时无需继续占着主线程的操作。
            let scan = AsyncThrowingStream<[OpenFileProcess], Error> { continuation in
                let task = Task.detached {
                    do {
                        let users = try urls.flatMap { url in
                            try Task.checkCancellation()
                            return try accounts.openFiles.processes(using: url)
                        }
                        continuation.yield(users)
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            var iterator = scan.makeAsyncIterator()
            guard let result = try await iterator.next() else { throw CancellationError() }
            try Task.checkCancellation()
            var seen: Set<Int32> = []
            let users = result.filter { seen.insert($0.pid).inserted }
            if users.isEmpty { return }
            guard now() < deadline else { throw directoryInUseError(users) }
            await pause()
        }
    }

    public func openAll(_ client: ClientKind? = nil) async -> [String] {
        beginOperation()
        do { try refresh() }
        catch { return [error.localizedDescription] }
        var errors: [String] = []
        for profile in profiles where client == nil || profile.client == client {
            if Task.isCancelled { break }
            do { _ = try await open(profile) }
            catch {
                let title = ClientSpec(profile.client).title
                errors.append(L("\(title) · \(profile.name)：\(error.localizedDescription)", "\(title) · \(profile.name): \(error.localizedDescription)"))
            }
        }
        if !errors.isEmpty { notice = errors.joined(separator: "\n") }
        return errors
    }

    public func quitAll(_ client: ClientKind? = nil, includeDefault: Bool = true) async -> [String] {
        beginOperation()
        do { try refresh() }
        catch { return [error.localizedDescription] }
        let selected = profiles.filter { (client == nil || $0.client == client) && (includeDefault || $0.origin != .system) }
        let errors = await withTaskGroup(of: (Int, String?).self) { group in
            for (index, profile) in selected.enumerated() {
                group.addTask { @MainActor in
                    do { try await self.quit(profile); return (index, nil) }
                    catch { return (index, L("\(profile.name)：\(error.localizedDescription)", "\(profile.name): \(error.localizedDescription)")) }
                }
            }
            var errors: [(Int, String)] = []
            for await (index, error) in group { if let error { errors.append((index, error)) } }
            return errors.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if !errors.isEmpty { notice = errors.joined(separator: "\n") }
        return errors
    }

    public func openAtLaunch(isRestart: Bool = false) {
        guard !isRestart, startupTask == nil else { return }
        let deadline = now().addingTimeInterval(1)
        startupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.startupTask = nil }
            while self.now() < deadline {
                guard !Task.isCancelled else { return }
                await self.pause()
            }
            guard !Task.isCancelled, self.automaticActionsEnabled, (try? self.refresh()) != nil else { return }
            for profile in self.profiles where profile.opensAtLaunch && self.state(for: profile) == .stopped {
                guard !Task.isCancelled, self.automaticActionsEnabled else { return }
                _ = try? await self.open(profile)
            }
        }
    }

    public func prepareForTermination(quitClients: Bool, isUpdateRestart: Bool = false) async {
        stopMonitoring()
        guard quitClients, !isUpdateRestart else { return }
        let deadline = now().addingTimeInterval(8)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in _ = await self.quitAll(includeDefault: false) }
            group.addTask { @MainActor in
                while self.now() < deadline && !Task.isCancelled { await self.pause() }
            }
            await group.next()
            group.cancelAll()
        }
    }
}
