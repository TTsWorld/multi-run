// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

extension InstanceController {
    public func delete(_ profile: Profile, trash: ((URL) throws -> URL)? = nil) async throws {
        beginOperation()
        let lock = try store.acquireProfileLock(profile.id)
        defer { withExtendedLifetime(lock) {} }
        guard try !isProfileInUse(profile) else { throw MultiRunError(L("分身仍在运行，请先退出客户端后再删除。", "The profile is still running. Quit the client before deleting it.")) }
        try await waitForQuitFiles(profile)
        let store = store
        try await Task.detached(priority: .utility) { try store.deleteLocked(profile, isRunning: { _ in false }, trash: trash) }.value
        finishProfileRemoval()
    }

    private func isProfileInUse(_ candidate: Profile) throws -> Bool {
        if pending[candidate.id] != nil { return true }
        let current = processes()
        if current.contains(where: { $0.bundleIdentifier == bundleIdentifiers[candidate.client] && $0.arguments == nil }) {
            throw MultiRunError(L("暂时无法确认客户端归属，已停止操作，请稍后重试。", "Can’t confirm which profile the client belongs to, so the operation was stopped. Try again in a moment."))
        }
        let result = InstanceMatcher.match(processes: current, profiles: [candidate], store: store, bundleIdentifiers: bundleIdentifiers)
        return result.assignments.values.contains(candidate.id)
    }

    public func remove(_ profile: Profile) async throws {
        beginOperation()
        let lock = try store.acquireProfileLock(profile.id)
        defer { withExtendedLifetime(lock) {} }
        guard try !isProfileInUse(profile) else { throw MultiRunError(L("分身仍在运行，请先退出客户端后再移除。", "The profile is still running. Quit the client before removing it.")) }
        try await waitForQuitFiles(profile)
        let store = store
        try await Task.detached(priority: .utility) { try store.removeLocked(profile, isRunning: { _ in false }) }.value
        finishProfileRemoval()
    }

    private func finishProfileRemoval() {
        do { try onProfilesRemoved?() } catch { report(L("操作已经完成，但启动器清理失败：\(error.localizedDescription)", "The operation finished, but cleaning up launchers failed: \(error.localizedDescription)")) }
        do {
            let warnings = try runtimes.cleanup(using: store, isRunning: isRuntimeRunning)
            if !warnings.isEmpty { report(warnings.joined(separator: "\n")) }
        } catch { report(L("操作已经完成，但副本清理失败。请检查缓存目录权限后重试。", "The operation finished, but cleaning up app copies failed. Check the cache folder permissions and try again.")) }
        do { try refresh() } catch { report(error.localizedDescription) }
    }

    func isRuntimeRunning(_ app: URL) -> Bool {
        (workspace.applications + instances.values.flatMap { $0 }).contains {
            !$0.isTerminated && $0.bundleURL.map { FileSafety.samePath($0, app) } == true
        }
    }

    public func isAlive(_ identity: ProcessIdentity) -> Bool { workspace.isAlive(identity) }
    public func reconcileForTerminal(_ requested: Profile) throws -> [String] {
        guard requested.client == .codex else { return [] }
        let lock: FileLock
        do { lock = try store.acquireProfileLock(requested.id) }
        catch FileLockFailure.busy { return [] }
        defer { withExtendedLifetime(lock) {} }
        try refresh()
        guard let current = profiles.first(where: { $0.id == requested.id }), try !isProfileInUse(current) else { return [] }
        return try accounts.reconcile(current)
    }
    public func processIdentity(for profile: Profile) -> ProcessIdentity? { instances[profile.id]?.first?.identity }
    public func hasOtherClaudeInstances(than profile: Profile) throws -> Bool {
        try refresh()
        let current = processes()
        let matches = InstanceMatcher.match(processes: current, profiles: profiles, store: store, bundleIdentifiers: bundleIdentifiers)
        return current.contains { $0.bundleIdentifier == bundleIdentifiers[.claude] && matches.assignments[$0.identity] != profile.id }
    }

    func checkClaudeCodeDirectories() {
        let active = profiles.filter { $0.client == .claude && $0.origin != .system && instances[$0.id]?.isEmpty == false }.compactMap { profile -> ClaudeCodeAccount? in
            guard let data = store.directories(for: profile).data else { return nil }
            return ClaudeCodeAccount(id: profile.id.uuidString, name: profile.name, data: data, expectedHome: store.directories(for: profile).home)
        }
        let found = claudeCodeSessions.check(active, defaultHome: store.paths.defaultDirectories(for: .claude).home!, now: now())
        let ids = Set(found.map(\.accountID))
        for id in claudeCodeIssueIDs.subtracting(ids) { setIssue("claude-code-" + id, nil) }
        for issue in found { setIssue("claude-code-" + issue.accountID, issue.message) }
        claudeCodeIssueIDs = ids
    }

    public func changeGroup(_ requested: Profile, to reference: GroupReference?, quit: Bool = false) async throws -> [String] {
        var didQuit = false
        var messages: [String]
        do {
            let lock = try store.acquireProfileLock(requested.id)
            defer { withExtendedLifetime(lock) {} }
            try refresh()
            guard let current = profiles.first(where: { $0.id == requested.id }) else { throw MultiRunError(L("分身已不在列表中。", "This profile is no longer in the list.")) }
            guard current.group != reference else { return [] }
            if try isProfileInUse(current) {
                guard quit else { throw MultiRunError(L("分身仍在运行，请先退出客户端；在 Multi-run 里可以选择“退出并更改”。", "The profile is still running. Quit the client first, or choose “Quit and Change” in Multi-run.")) }
                try await quitAndWait(current); didQuit = true
            }
            try await waitForQuitFiles(current)
            let accounts = accounts
            messages = try await Task.detached(priority: .utility) { try accounts.changeGroup(current, to: reference) }.value
        } catch {
            if didQuit { _ = try? await open(requested) }
            throw error
        }
        if didQuit {
            do { _ = try await open(requested) }
            catch { messages.append(L("分组已更改，但分身无法重新打开：\(error.localizedDescription)", "The group was changed, but the profile couldn’t be reopened: \(error.localizedDescription)")) }
        }
        try refresh()
        return messages
    }
    public func createGroup(client: ClientKind, name: String, seed: GroupSeed) async throws -> ProfileGroup {
        var actualSeed = seed
        let source: Profile?
        switch seed { case .empty: source = nil; case .defaultAccount: source = .system(client); case .profile(let profile): source = profile }
        let lock = try source.map { try store.acquireProfileLock($0.id) }
        defer { withExtendedLifetime(lock) {} }
        if let source {
            try refresh()
            if case .profile = seed {
                guard let latest = profiles.first(where: { $0.id == source.id }) else { throw MultiRunError(L("来源分身已经不在列表中。", "The source profile is no longer in the list.")) }
                actualSeed = .profile(latest)
            }
        }
        let accounts = accounts
        let selectedSeed = actualSeed
        let group = try await Task.detached(priority: .utility) { try accounts.createGroup(client: client, name: name, seed: selectedSeed) }.value
        try refresh()
        return group
    }
    public func duplicate(_ requested: Profile, name: String, quit: Bool = false, withHistory: Bool = false) async throws -> AccountCopyResult {
        var didQuit = false
        let result: AccountCopyResult
        do {
            let lock = try store.acquireProfileLock(requested.id)
            defer { withExtendedLifetime(lock) {} }
            try refresh()
            guard let source = profiles.first(where: { $0.id == requested.id }) else { throw MultiRunError(L("来源分身已不在列表中。", "The source profile is no longer in the list.")) }
            let target = try accounts.proposedDuplicate(source, name: name)
            if source.client == .claude || withHistory {
                let directories = store.ownDirectories(for: source)
                let checked = [source.client == .claude ? directories.data : directories.home].compactMap { $0 }
                if try isProfileInUse(source) {
                    guard quit else { throw MultiRunError(L("来源分身仍在运行，请先退出，或使用 --quit 退出并复制。", "The source profile is still running. Quit it first, or use --quit to quit and duplicate.")) }
                    try await quitAndWait(source); didQuit = true
                }
                try await waitForQuitFiles(source, directories: checked)
            }
            let accounts = accounts
            result = try await Task.detached(priority: .utility) { try accounts.duplicate(source, as: target, withHistory: withHistory) }.value
        } catch {
            if didQuit { _ = try? await open(requested) }
            throw error
        }
        var messages = result.notices
        if didQuit {
            do { _ = try await open(requested) }
            catch { messages.append(L("复制已完成，但原来的分身无法重新打开：\(error.localizedDescription)", "The profile was duplicated, but the original couldn’t be reopened: \(error.localizedDescription)")) }
        }
        try refresh()
        return AccountCopyResult(profile: result.profile, notices: messages)
    }
}
