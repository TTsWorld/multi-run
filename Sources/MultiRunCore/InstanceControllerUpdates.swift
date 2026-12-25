// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

extension InstanceController {
    func trackClientUpdates(processes: [ApplicationProcess], found: [UUID: [ApplicationProcess]]) {
        for client in ClientKind.allCases {
            guard let official = locator.find(client), let info = ClientLocator.info(official.url) else { continue }
            let version = ClientLocator.versionStamp(info)
            if let old = officialVersions[client], old != version { versionChanges[client] = now() }
            officialVersions[client] = version
            for process in processes where process.bundleIdentifier == official.bundleIdentifier && !knownProcesses.contains(process.identity) {
                guard !ownLaunches.contains(process.identity), previous[process.identity].flatMap({ pending[$0] }) == nil,
                      process.bundleURL.map({ FileSafety.samePath($0, official.url) }) == true else { continue }
                if let start = process.identity.startedAt, let changed = versionChanges[client], start >= changed { restarts[client] = start }
            }
            for profile in profiles where profile.client == client && found[profile.id] == nil {
                if let old = instances[profile.id], !old.isEmpty {
                    stoppedForUpdate[profile.id] = (now(), old.contains { $0.bundleURL.map { FileSafety.samePath($0, official.url) } == true })
                }
            }
        }
        knownProcesses = Set(processes.map(\.identity))
        ownLaunches.formIntersection(knownProcesses)
    }

    func reopenUpdatedProfiles() {
        guard reopenAfterClientUpdate, updateTask == nil else { return }
        let targets = profiles.filter { profile in
            guard let stop = stoppedForUpdate[profile.id] else { return false }
            return UpdateWatch.shouldReopen(profile: profile, stoppedAt: stop.at, versionChangedAt: versionChanges[profile.client],
                                            restartedAt: restarts[profile.client], userRequestedQuit: userQuit.contains(profile.id),
                                            fromOfficial: stop.fromOfficial, now: now())
        }
        guard !targets.isEmpty else { return }
        for profile in targets { stoppedForUpdate[profile.id] = nil }
        updateTask = Task { [weak self] in
            guard let self else { return }
            defer { self.updateTask = nil }
            var opened: [ClientKind: [String]] = [:]
            for profile in targets {
                guard self.isMonitoring, !Task.isCancelled else { return }
                do { _ = try await self.open(profile); opened[profile.client, default: []].append(profile.name) }
                catch { self.report(error.localizedDescription) }
            }
            for client in ClientKind.allCases {
                if let names = opened[client] { self.report(L("\(ClientSpec(client).title) 更新了，已重新打开：\(names.joined(separator: "、"))",
                                                    "\(ClientSpec(client).title) was updated. Reopened: \(names.joined(separator: ", "))")) }
            }
        }
    }

}
