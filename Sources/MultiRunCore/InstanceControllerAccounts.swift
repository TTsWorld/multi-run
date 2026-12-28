import Foundation

extension InstanceController {
    private func accountIsRunning(_ profile: Profile) throws -> Bool {
        try refresh()
        let fresh = processSnapshot()
        let matched = match(fresh)
        if fresh.contains(where: { $0.bundleIdentifier == bundleIdentifiers[profile.client] && ($0.arguments == nil || $0.identity.startedAt == nil) }) {
            throw MultiRunError(L("暂时无法确认客户端归属，已停止操作，请稍后重试。", "Can’t confirm which profile the client belongs to, so the operation was stopped. Try again in a moment."))
        }
        // 裸副本使用默认账号，不能算作这个分身正在使用自己的目录。
        return state(for: profile) == .starting || quitRequests.contains(profile.id) || instances[profile.id] != nil
            || matched.assignments.values.contains(profile.id)
    }

    public func delete(_ profile: Profile, trash: ((URL) throws -> URL)? = nil) async throws {
        try await removeAccount(profile, deleting: true, trash: trash)
    }
    public func remove(_ profile: Profile) async throws {
        try await removeAccount(profile, deleting: false, trash: nil)
    }

    private func removeAccount(_ requested: Profile, deleting: Bool, trash: ((URL) throws -> URL)?) async throws {
        beginOperation()
        let lock = try store.acquireProfileLock(requested.id)
        defer { withExtendedLifetime(lock) {} }
        let profile = try currentProfile(requested)
        cancelCorrection(profile.id)
        func requireStopped() throws {
            guard try !accountIsRunning(profile) else {
                throw MultiRunError(deleting
                    ? L("分身仍在运行，请先退出客户端后再删除。", "The profile is still running. Quit the client before deleting it.")
                    : L("分身仍在运行，请先退出客户端后再移除。", "The profile is still running. Quit the client before removing it."))
            }
        }
        try requireStopped()
        try await waitForQuitFiles(profile)
        try Task.checkCancellation()
        let store = store
        try await Task.detached {
            let running: (Profile) throws -> Bool = { latest in
                try DispatchQueue.main.sync { try self.accountIsRunning(latest) }
            }
            if deleting { try store.deleteLocked(profile, isRunning: running, trash: trash) }
            else { try store.removeLocked(profile, isRunning: running) }
        }.value
        var warnings: [String] = []
        do { try onProfilesRemoved?() }
        catch { warnings.append(L("操作已经完成，但启动器清理失败：\(error.localizedDescription)", "The operation finished, but cleaning up launchers failed: \(error.localizedDescription)")) }
        do { warnings += try runtimes.cleanup(using: store, isRunning: isApplicationRunning) }
        catch { warnings.append(L("操作已经完成，但副本清理失败。请检查缓存目录权限后重试。", "The operation finished, but cleaning up app copies failed. Check the cache folder permissions and try again.")) }
        try? refresh()
        if !warnings.isEmpty { notice = warnings.joined(separator: "\n") }
    }

    public func reconcileForTerminal(_ requested: Profile) throws -> [String] {
        guard requested.client == .codex else { return [] }
        let lock: FileLock
        do { lock = try store.acquireProfileLock(requested.id) }
        catch FileLockFailure.busy { return [] }
        defer { withExtendedLifetime(lock) {} }
        guard let profile = try store.load().first(where: { $0.id == requested.id && $0.client == requested.client && $0.origin == requested.origin }),
              try !accountIsRunning(profile) else { return [] }
        return try accounts.reconcile(profile)
    }

    public func changeGroup(_ requested: Profile, to reference: GroupReference?, quit: Bool = false) async throws -> [String] {
        beginOperation()
        var lock: FileLock? = try store.acquireProfileLock(requested.id)
        defer { withExtendedLifetime(lock) {} }
        let profile = try currentProfile(requested, missing: L("分身已不在列表中。", "This profile is no longer in the list."))
        guard profile.group != reference else { return [] }
        cancelCorrection(profile.id)
        var proposed = profile
        proposed.group = reference
        try store.validateGroups(store.loadGroups(), profiles: [proposed])
        let running = try accountIsRunning(profile)
        guard !running || quit else {
            throw MultiRunError(L("分身仍在运行，请先退出客户端；在 Multi-run 里可以选择“退出并更改”。", "The profile is still running. Quit the client first, or choose “Quit and Change” in Multi-run."))
        }
        var stoppedForOperation = false
        var warnings: [String]
        do {
            if running { try await quitAndWait(profile); stoppedForOperation = true }
            try await waitForQuitFiles(profile)
            guard try !accountIsRunning(profile) else { throw MultiRunError(Self.confirmationMessage) }
            let latest = try currentProfile(profile), accounts = self.accounts
            try Task.checkCancellation()
            warnings = try await Task.detached { try accounts.changeGroup(latest, to: reference) }.value
        } catch {
            lock = nil
            if stoppedForOperation { _ = try? await Task { try await self.open(profile) }.value }
            throw error
        }
        lock = nil
        try? refresh()
        if stoppedForOperation {
            do { _ = try await Task { try await self.open(profile) }.value }
            catch { warnings.append(L("分组已更改，但分身无法重新打开：\(error.localizedDescription)", "The group was changed, but the profile couldn’t be reopened: \(error.localizedDescription)")) }
        }
        return warnings
    }

    public func createGroup(client: ClientKind, name: String, seed: GroupSeed) async throws -> ProfileGroup {
        beginOperation()
        let source: Profile?
        switch seed {
        case .empty: source = nil
        case .defaultAccount: source = .system(client)
        case .profile(let profile): source = profile
        }
        let lock = try source.map { try store.acquireProfileLock($0.id) }
        defer { withExtendedLifetime(lock) {} }
        let actualSeed: GroupSeed
        if let source {
            guard let latest = try store.load().first(where: { $0.id == source.id && $0.client == source.client && $0.origin == source.origin }) else {
                throw MultiRunError(L("来源分身已经不在列表中。", "The source profile is no longer in the list."))
            }
            if case .defaultAccount = seed { actualSeed = .defaultAccount }
            else { actualSeed = .profile(latest) }
        } else { actualSeed = .empty }
        let accounts = self.accounts
        try Task.checkCancellation()
        let group = try await Task.detached { try accounts.createGroup(client: client, name: name, seed: actualSeed) }.value
        try? refresh()
        return group
    }

    public func duplicate(_ requested: Profile, name: String, quit: Bool = false, withHistory: Bool = false) async throws -> AccountCopyResult {
        beginOperation()
        var lock: FileLock? = try store.acquireProfileLock(requested.id)
        defer { withExtendedLifetime(lock) {} }
        guard let profile = try store.load().first(where: { $0.id == requested.id && $0.client == requested.client && $0.origin == requested.origin }) else {
            throw MultiRunError(L("来源分身已不在列表中。", "The source profile is no longer in the list."))
        }
        let target = try accounts.proposedDuplicate(profile, name: name)
        cancelCorrection(profile.id)
        let requiresQuit = profile.client == .claude || withHistory
        let running = requiresQuit ? try accountIsRunning(profile) : false
        guard !running || quit else {
            throw MultiRunError(L("来源分身仍在运行，请先退出，或使用 --quit 退出并复制。", "The source profile is still running. Quit it first, or use --quit to quit and duplicate."))
        }
        var stoppedForOperation = false
        let result: AccountCopyResult
        do {
            if running { try await quitAndWait(profile); stoppedForOperation = true }
            if requiresQuit {
                let own = profile.origin == .system ? store.actualDirectories(for: profile) : store.ownDirectories(for: profile)
                try await waitForQuitFiles(profile, directories: [profile.client == .claude ? own.data : own.home].compactMap { $0 })
                guard try !accountIsRunning(profile) else { throw MultiRunError(Self.confirmationMessage) }
            }
            let latest = try currentProfile(profile), accounts = self.accounts
            try Task.checkCancellation()
            result = try await Task.detached { try accounts.duplicate(latest, as: target, withHistory: withHistory) }.value
        } catch {
            lock = nil
            if stoppedForOperation { _ = try? await Task { try await self.open(profile) }.value }
            throw error
        }
        lock = nil
        try? refresh()
        var warnings = result.notices
        if stoppedForOperation {
            do { _ = try await Task { try await self.open(profile) }.value }
            catch { warnings.append(L("复制已完成，但原来的分身无法重新打开：\(error.localizedDescription)", "The profile was duplicated, but the original couldn’t be reopened: \(error.localizedDescription)")) }
        }
        return AccountCopyResult(profile: result.profile, notices: warnings)
    }

    func checkClaudeCode() {
        let active = profiles.compactMap { profile -> ClaudeCodeAccount? in
            guard profile.client == .claude, profile.origin != .system, instances[profile.id] != nil,
                  let data = store.directories(for: profile).data else { return nil }
            return ClaudeCodeAccount(id: profile.id.uuidString, name: profile.name, data: data, expectedHome: store.directories(for: profile).home)
        }
        let issues = claudeCodeSessions.check(active, defaultHome: store.paths.defaultDirectories(for: .claude).home!, now: now())
        let current = Dictionary(uniqueKeysWithValues: issues.map { ("claude-code-" + $0.accountID, $0.message) })
        for key in Array(noticeIssues.keys) where key.hasPrefix("claude-code-") && current[key] == nil { setIssue(key, nil) }
        for (key, message) in current { setIssue(key, message, presentation: .persistent) }
    }
}
