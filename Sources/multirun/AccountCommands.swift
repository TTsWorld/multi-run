import Foundation
import MultiRunCore

extension CLICommands {
    func duplicate(_ args: [String]) async throws {
        guard args.count >= 2, args.dropFirst(2).allSatisfy({ ["--quit", "--with-history"].contains($0) }),
              Set(args.dropFirst(2)).count == args.count - 2 else { throw Self.usage }
        let source = try profile(args[0])
        let result = try await controller.duplicate(source, name: args[1], quit: args.contains("--quit"), withHistory: args.contains("--with-history"))
        output("\(result.profile.qualifiedName)\t\(result.profile.id.uuidString)")
        output(L("来源：\(source.qualifiedName)", "Source: \(source.qualifiedName)"))
        output(source.client == .claude ? L("两边暂时登录着同一个 Claude 账号。", "For now, both are signed in to the same Claude account.") : L("请在新分身里登录，登录信息没有复制。", "Sign-in data wasn’t copied, so you’ll need to sign in to the new profile."))
        for message in result.notices { output(message) }
        profilesDidChange()
    }
    func selectedGroup(_ selector: String, client: ClientKind, exact: Bool = false) throws -> ProfileGroup {
        let query = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = try store.loadGroups().filter { $0.client == client }
        let qualified = { (group: ProfileGroup) in "\(client.rawValue)/\(group.name)" }
        var matches = groups.filter { qualified($0).caseInsensitiveCompare(query) == .orderedSame }
        if matches.isEmpty { matches = ProfileSelector.candidates(query, in: groups, exact: exact, name: \.name) }
        guard !matches.isEmpty else {
            let near = !exact ? [] : groups.filter { ProfileSelector.starts($0.name, with: query) || query.contains("/") && ProfileSelector.starts(qualified($0), with: query) }
            if !near.isEmpty {
                let choices = near.map { "\(qualified($0)) (\($0.id.uuidString))" }.joined(separator: L("、", ", "))
                throw MultiRunError(L("“\(query)”不是完整名称。删除分组要写完整名称或完整 ID，名称开头相近的有：\(choices)。", "“\(query)” isn’t a full name. Deleting a group needs the full name or full ID. Names that start like it: \(choices)."))
            }
            throw MultiRunError(L("没有找到分组“\(query)”，\(exact ? "删除分组要写完整名称或完整 ID，" : "")请用 multirun group list 查看。",
                                  "No group named “\(query)”. \(exact ? "Deleting a group needs the full name or full ID. " : "")Run multirun group list to see them."))
        }
        guard matches.count == 1 else {
            let choices = matches.map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: L("、", ", "))
            throw MultiRunError(L("分组“\(query)”有歧义，请指定名称或更长的 ID：\(choices)。", "More than one group matches “\(query)”. Use the full name or a longer ID: \(choices)."))
        }
        return matches[0]
    }
    func group(_ args: [String]) async throws {
        switch args.first {
        case "list":
            guard args.count == 1 else { throw Self.usage }
            let profiles = try store.load()
            for group in try store.loadGroups() {
                let count = profiles.filter { $0.group == .group(group.id) }.count
                output(L("\(group.client.rawValue)/\(group.name)\t\(count) 个成员\t\(group.id.uuidString)", "\(group.client.rawValue)/\(group.name)\tMembers: \(count)\t\(group.id.uuidString)"))
            }
        case "set":
            guard args.count == 3 else { throw Self.usage }
            let profile = try profile(args[1])
            let reference: GroupReference?, label: String
            if args[2] == "none" { reference = nil; label = L("未分组", "No Group") }
            else if args[2] == "default" { reference = .defaultAccount; label = L("默认账号", "Default account") }
            else {
                let group = try selectedGroup(args[2], client: profile.client)
                reference = .group(group.id); label = group.name
            }
            let messages = try await controller.changeGroup(profile, to: reference)
            output(L("已将 \(profile.qualifiedName) 的分组设为“\(label)”。", "Set the group of \(profile.qualifiedName) to “\(label)”."))
            for message in messages { output(message) }
            profilesDidChange()
        case "create":
            guard (args.count == 3 || args.count == 5 && args[3] == "--from"), let client = ClientKind(rawValue: args[1]) else { throw Self.usage }
            let seed: GroupSeed
            if args.count == 3 { seed = .empty }
            else if args[4] == "default" { seed = .defaultAccount }
            else { seed = .profile(try profile(args[4])) }
            let group = try await controller.createGroup(client: client, name: args[2], seed: seed)
            output("\(client.rawValue)/\(group.name)\t\(group.id.uuidString)")
            switch seed {
            case .empty: break
            case .defaultAccount: output(L("来源：\(Profile.system(client).qualifiedName)", "Source: \(Profile.system(client).qualifiedName)"))
            case .profile(let source): output(L("来源：\(source.qualifiedName)", "Source: \(source.qualifiedName)"))
            }
        case "delete":
            guard (args.count == 3 || args.count == 4 && args[3] == "--yes"), let client = ClientKind(rawValue: args[1]) else { throw Self.usage }
            let group = try selectedGroup(args[2], client: client, exact: true)
            let name = "\(client.rawValue)/\(group.name)"
            guard args.count == 4 || confirm(L("将空分组“\(name)”的共享设置移到废纸篓？可以从废纸篓恢复。", "Move the shared settings of the empty group “\(name)” to the Trash? You can restore them from the Trash.")) else { throw MultiRunError(L("未删除分组。请在终端确认，或明确使用 --yes。", "The group wasn’t deleted. Confirm in Terminal, or use --yes.")) }
            let accounts = controller.accounts
            try await Task.detached(priority: .utility) { try accounts.deleteGroup(group) }.value
            output(L("已删除分组 \(name)。", "Deleted group \(name)."))
        default: throw Self.usage
        }
    }
    func login(_ args: [String]) async throws {
        guard args.count == 1 else { throw Self.usage }
        let selected = try profile(args[0])
        if try store.managerIsRunning() {
            let result = try await notifications.request(root: store.paths.support, command: .login, arguments: [selected.id.uuidString])
            if !result.isEmpty { output(result) }
        } else {
            if selected.client == .claude, try controller.hasOtherClaudeInstances(than: selected) {
                throw MultiRunError(L("还有其他 Claude 实例正在运行，请先打开 Multi-run，再选择要登录的分身。", "Other Claude instances are running. Open Multi-run first, then choose the profile to sign in to."))
            }
            let assistant = SignInAssistant(controller: controller, store: store, relay: nil, port: loginPort)
            try await assistant.start(selected)
            if let message = assistant.notice { output(message) }
        }
    }
    func profilesDidChange() {
        do {
            if try store.managerIsRunning() { return }
            defer {
                do { try accountLaunchers.prepareForTermination() }
                catch { output(L("操作已经完成，但程序坞图标恢复失败：\(error.localizedDescription)", "The operation finished, but restoring Dock icons failed: \(error.localizedDescription)")) }
            }
            let settings = try SettingsStore.read(paths: store.paths)
            for message in try accountLaunchers.synchronize(enabled: settings.launcherApps) { output(message) }
        } catch { output(L("操作已经完成，但启动器同步失败：\(error.localizedDescription)", "The operation finished, but syncing launchers failed: \(error.localizedDescription)")) }
    }
}
