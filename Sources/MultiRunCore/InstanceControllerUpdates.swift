import Foundation

struct ClientUpdateHistory {
    let changedAt: Date
    var restarts: Set<ProcessIdentity> = []
    var restartedAt: Date? { restarts.compactMap(\.startedAt).max() }
}

struct UpdateCandidate {
    let stoppedAt: Date
    let fromOfficial: Bool
}

extension InstanceController {
    func trackClientUpdates(processes: [ApplicationProcess], found: [UUID: [ApplicationProcess]]) {
        let previousApps = officialApps
        officialApps = Dictionary(uniqueKeysWithValues: ClientKind.allCases.compactMap { kind in locator.find(kind).map { (kind, $0) } })
        let time = now()
        let currentVersions = officialApps.compactMapValues { ClientLocator.info($0.url).map(ClientLocator.versionStamp) }
        let identities = Set(processes.map(\.identity))
        ownLaunches.formIntersection(identities)
        for client in ClientKind.allCases {
            if let stamp = currentVersions[client], let previous = versions[client], stamp != previous {
                updateHistory[client] = ClientUpdateHistory(changedAt: time)
            }
            guard let official = officialApps[client], var history = updateHistory[client] else { continue }
            history.restarts.formIntersection(identities)
            for process in processes where process.bundleIdentifier == official.bundleIdentifier &&
                !observedProcesses.contains(process.identity) && !ownLaunches.contains(process.identity) {
                guard let started = process.identity.startedAt, started >= history.changedAt,
                      process.bundleURL.map({ FileSafety.samePath($0, official.url) }) == true else { continue }
                if let id = match([process]).assignments[process.identity], states[id] == .starting { continue }
                if process.arguments == nil && profiles.contains(where: { $0.client == client && state(for: $0) == .starting }) { continue }
                history.restarts.insert(process.identity)
            }
            updateHistory[client] = history
        }
        versions = currentVersions
        observedProcesses = identities
        for profile in profiles {
            let id = profile.id
            if found[id] != nil || userQuit.contains(id) {
                updateCandidates[id] = nil
            } else if profile.origin != .system, let previous = instances[id], let official = previousApps[profile.client] {
                updateCandidates[id] = UpdateCandidate(stoppedAt: time, fromOfficial: previous.contains {
                    $0.bundleURL.map { FileSafety.samePath($0, official.url) } ?? false
                })
            }
        }
        updateCandidates = updateCandidates.filter { id, candidate in
            guard let profile = profiles.first(where: { $0.id == id }) else { return false }
            if let change = updateHistory[profile.client]?.changedAt, abs(change.timeIntervalSince(candidate.stoppedAt)) < 180 { return true }
            return time.timeIntervalSince(candidate.stoppedAt) < 180
        }
    }

    func reopenUpdatedProfiles() {
        guard isMonitoring, automaticActionsEnabled, reopenAfterClientUpdate, updateTask == nil else { return }
        let selected = profiles.filter { profile in
            guard let candidate = updateCandidates[profile.id], let history = updateHistory[profile.client],
                  state(for: profile) == .stopped else { return false }
            return UpdateWatch.shouldReopen(profile: profile, stoppedAt: candidate.stoppedAt, versionChangedAt: history.changedAt,
                                            restartedAt: history.restartedAt, userRequestedQuit: userQuit.contains(profile.id),
                                            fromOfficial: candidate.fromOfficial, now: now())
        }
        guard !selected.isEmpty else { return }
        for profile in selected { updateCandidates[profile.id] = nil }
        updateTask = Task { [weak self] in
            guard let self else { return }
            defer { self.updateTask = nil }
            var reopened: [ClientKind: [String]] = [:]
            var messages: [String] = []
            for profile in selected {
                guard !Task.isCancelled, self.isMonitoring, self.automaticActionsEnabled, self.reopenAfterClientUpdate else { return }
                guard !self.userQuit.contains(profile.id), self.state(for: profile) == .stopped else { continue }
                do {
                    _ = try await self.open(profile)
                    reopened[profile.client, default: []].append(profile.name)
                } catch { messages.append(L("\(profile.name)：\(error.localizedDescription)", "\(profile.name): \(error.localizedDescription)")) }
            }
            for client in ClientKind.allCases {
                guard let names = reopened[client] else { continue }
                let title = ClientSpec(client).title
                messages.append(L("\(title) 更新了，已重新打开：\(names.joined(separator: "、"))",
                                  "\(title) was updated. Reopened: \(names.joined(separator: ", "))"))
            }
            if !messages.isEmpty { self.notice = messages.joined(separator: "\n") }
        }
    }
}
