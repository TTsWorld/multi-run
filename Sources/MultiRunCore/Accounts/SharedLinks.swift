import Foundation
import Darwin

public struct SharedLinkNotice: Equatable, Sendable {
    public let item: String
    public let savedAt: URL
    public let message: String
}

public struct SharedLinks {
    public static let items = ["AGENTS.md", "AGENTS.override.md", "rules", "prompts"]
    private let now: () -> Date
    private let move: (URL, URL) throws -> Void
    private let fm = FileManager.default
    public init(now: @escaping () -> Date = Date.init,
                move: @escaping (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) {
        self.now = now; self.move = move
    }

    @discardableResult
    public func reconcile(home: URL, own: URL, sharedHome: URL?, defaultHome: URL,
                          defaultAccount: Bool = false, knownGroupHomes: [URL]) throws -> [SharedLinkNotice] {
        if sharedHome == nil, !defaultAccount, !(try FileSafety.exists(own)) { return [] }
        try FileSafety.require(home, type: S_IFDIR)
        let shared = defaultAccount ? defaultHome : sharedHome
        let known = knownGroupHomes + [defaultHome] + (shared.map { [$0] } ?? [])
        try checkSkills(home: home, own: own, shared: shared)
        try FileSafety.privateDirectory(own)
        var notices: [SharedLinkNotice] = []
        for item in Self.items {
            let current = home.appendingPathComponent(item), saved = own.appendingPathComponent(item)
            var desired = shared?.appendingPathComponent(item)
            if defaultAccount, let url = desired, !fm.fileExists(atPath: url.path) { desired = nil }
            if desired != nil, let shared, points(current, to: shared, item: item) { continue }
            let ours = known.contains { points(current, to: $0, item: item) }
            if let desired {
                if try FileSafety.exists(current) {
                    if ours { try fm.removeItem(at: current) }
                    else {
                        var destination = saved
                        if try FileSafety.exists(saved) {
                            destination = try replacement(for: item, in: own)
                            notices.append(SharedLinkNotice(item: item, savedAt: destination, message: L("\(item) 被客户端换成了普通文件，这次改动没有进入分组，已保存在 \(destination.path)。", "The client replaced \(item) with a regular file, so this change didn’t reach the group. It was saved at \(destination.path).")))
                        }
                        try moveItem(current, destination)
                    }
                }
                try fm.createSymbolicLink(atPath: current.path, withDestinationPath: desired.path)
            } else {
                if ours { try fm.removeItem(at: current) }
                if !(try FileSafety.exists(current)), try FileSafety.exists(saved) { try moveItem(saved, current) }
            }
        }
        try skills(home: home, own: own, shared: shared, defaultAccount: defaultAccount, known: known, notices: &notices)
        if shared == nil, try fm.contentsOfDirectory(atPath: own.path).isEmpty { try fm.removeItem(at: own) }
        return notices
    }

    private func points(_ link: URL, to directory: URL, item: String) -> Bool {
        AccountsPath.points(link, to: directory, item: item)
    }
    private func replacement(for item: String, in own: URL) throws -> URL {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "replaced-\(formatter.string(from: now()))-\(item)"
        var destination = own.appendingPathComponent(base), number = 2
        while try FileSafety.exists(destination) { destination = own.appendingPathComponent(base + "-\(number)"); number += 1 }
        return destination
    }
    private func entries(_ directory: URL, followLinks: Bool = false) throws -> [URL] {
        guard try FileSafety.exists(directory) else { return [] }
        if followLinks {
            guard self.directory(directory) else { throw MultiRunError(L("技能路径不是目录：\(directory.path)。请修复后重试。", "The skills path isn’t a folder: \(directory.path). Fix it and try again.")) }
        } else { try FileSafety.require(directory, type: S_IFDIR) }
        let scan = followLinks ? URL(fileURLWithPath: FileSafety.realPath(directory)) : directory
        return try fm.contentsOfDirectory(at: scan, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }.map { directory.appendingPathComponent($0.lastPathComponent) }.sorted { $0.path < $1.path }
    }
    private func directory(_ url: URL) -> Bool {
        var value = stat()
        return stat(url.path, &value) == 0 && value.st_mode & S_IFMT == S_IFDIR
    }
    private func isLink(_ url: URL) -> Bool { FileSafety.info(url).map({ $0.st_mode & S_IFMT == S_IFLNK }) == true }

    private func moveItem(_ from: URL, _ to: URL) throws {
        if isLink(from) {
            let text = try fm.destinationOfSymbolicLink(atPath: from.path)
            if !text.hasPrefix("/") {
                let temporary = from.deletingLastPathComponent().appendingPathComponent(".link-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: temporary) }
                try fm.createSymbolicLink(atPath: temporary.path, withDestinationPath: AccountsPath.linkTarget(from, text: text))
                guard rename(temporary.path, from.path) == 0 else { throw MultiRunError(L("无法保存技能链接的原目标，请检查目录权限。", "Couldn’t keep the original target of the skill link. Check the folder permissions.")) }
            }
        }
        try move(from, to)
    }

    private func checkSkills(home: URL, own: URL, shared: URL?) throws {
        let local = home.appendingPathComponent("skills"), saved = own.appendingPathComponent("skills"), marker = own.appendingPathComponent(".skills-sharing")
        if shared == nil && isLink(local) { return }
        if let shared { _ = try entries(shared.appendingPathComponent("skills"), followLinks: true) }
        if isLink(local) {
            guard !(try FileSafety.exists(saved)) else { throw MultiRunError(L("own/skills 已有原技能，请先处理分身里的新技能链接再加入分组。", "own/skills already holds the original skill. Deal with the new skill link in the profile before joining the group.")) }
        } else { _ = try entries(local) }
        if !isLink(saved) { _ = try entries(saved) }
        if try FileSafety.exists(marker) {
            try FileSafety.require(marker, type: S_IFREG)
            _ = try String(contentsOf: marker, encoding: .utf8)
        }
    }

    private func skills(home: URL, own: URL, shared: URL?, defaultAccount: Bool, known: [URL], notices: inout [SharedLinkNotice]) throws {
        let local = home.appendingPathComponent("skills"), saved = own.appendingPathComponent("skills"), marker = own.appendingPathComponent(".skills-sharing")
        if shared == nil && isLink(local) { return }
        func ours(_ url: URL) -> Bool { known.contains { points(url, to: $0, item: "skills/" + url.lastPathComponent) } }
        func conflict(_ url: URL) {
            notices.append(SharedLinkNotice(item: "skills/" + url.lastPathComponent, savedAt: url,
                                           message: L("分组里已有同名技能 \(url.lastPathComponent)，已保留分身里的版本，没有覆盖分组。请手动处理。", "The group already has a skill named \(url.lastPathComponent). The profile’s version was kept, and the group’s wasn’t overwritten. Resolve this manually.")))
        }
        if let shared {
            let state = try FileSafety.exists(marker) ? try String(contentsOf: marker, encoding: .utf8) : nil
            if state != "active" || isLink(local) {
                // 先记加入过程，崩溃后继续保存剩下的原技能，不会把它们当成后来安装的。
                try Data("joining".utf8).write(to: marker, options: .atomic)
                if isLink(local) { try moveItem(local, saved) }
                try FileSafety.privateDirectory(local)
                if !isLink(saved) {
                    try FileSafety.privateDirectory(saved)
                    for skill in try entries(local) where directory(skill) && !ours(skill) {
                        let destination = saved.appendingPathComponent(skill.lastPathComponent)
                        if try FileSafety.exists(destination) { conflict(skill) }
                        else { try moveItem(skill, destination) }
                    }
                }
                try Data("active".utf8).write(to: marker, options: .atomic)
            } else { try FileSafety.privateDirectory(local) }
            let remote = shared.appendingPathComponent("skills")
            var groupSkills = try entries(remote, followLinks: true).filter(directory)
            var names = Set(groupSkills.map(\.lastPathComponent))
            for skill in try entries(local) {
                let name = skill.lastPathComponent, destination = remote.appendingPathComponent(name)
                if ours(skill) {
                    if !names.contains(name) { try fm.removeItem(at: skill) }
                    else if !points(skill, to: shared, item: "skills/" + name) {
                        try fm.removeItem(at: skill); try fm.createSymbolicLink(atPath: skill.path, withDestinationPath: destination.path)
                    }
                } else if directory(skill) {
                    if names.contains(name) { conflict(skill) }
                    else if !defaultAccount {
                        if !(try FileSafety.exists(remote)) { try FileSafety.privateDirectory(remote) }
                        try moveItem(skill, destination)
                        names.insert(name); groupSkills.append(destination)
                    }
                }
            }
            for skill in groupSkills {
                let destination = local.appendingPathComponent(skill.lastPathComponent)
                if !(try FileSafety.exists(destination)) { try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: skill.path) }
            }
        } else {
            for skill in try entries(local) where ours(skill) { try fm.removeItem(at: skill) }
            if isLink(saved) {
                if try FileSafety.exists(local) {
                    if try fm.contentsOfDirectory(atPath: local.path).isEmpty { try fm.removeItem(at: local) }
                    else {
                        let backup = try replacement(for: "skills", in: own)
                        try move(local, backup)
                        notices.append(SharedLinkNotice(item: "skills", savedAt: backup, message: L("已恢复原技能目录链接，分组期间新增的技能保存在 \(backup.path)，请手动处理。", "Restored the original skills folder link. Skills added while in the group are saved at \(backup.path). Resolve them manually.")))
                    }
                }
                try moveItem(saved, local)
            } else {
                for skill in try entries(saved) {
                    let destination = local.appendingPathComponent(skill.lastPathComponent)
                    if try FileSafety.exists(destination) { conflict(destination) }
                    else { try FileSafety.privateDirectory(local); try moveItem(skill, destination) }
                }
                if FileSafety.info(saved).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true,
                   try fm.contentsOfDirectory(atPath: saved.path).isEmpty { try fm.removeItem(at: saved) }
            }
            if try FileSafety.exists(marker) { try fm.removeItem(at: marker) }
        }
    }
}
