import Foundation
import MultiRunCore

extension CLICommands {
    // 中文名省掉"色"字。
    private static func shortColorName(_ index: Int) -> String {
        ProfileIcon.colorNames(in: .chinese)[index].replacingOccurrences(of: L("色", "", in: .chinese), with: "")
    }
    // 两种语言的名字都能输入。
    private static func colorIndex(_ input: String) -> Int? {
        let chinese = ProfileIcon.colorNames(in: .chinese), english = ProfileIcon.colorNames(in: .english)
        let input = input.lowercased() == "cyan" ? "teal" : input.lowercased()
        return chinese.indices.first { [chinese[$0], shortColorName($0), english[$0].lowercased()].contains(input) }
    }
    private static func colorLabel(_ index: Int) -> String { L(shortColorName(index), ProfileIcon.colorNames(in: .english)[index]) }
    func list(_ args: [String]) throws {
        guard args.isEmpty || args == ["--json"] else { throw Self.usage }
        let entries = try controller.listings()
        if !args.isEmpty { output(try json(entries)); return }
        let groups = try store.loadGroups()
        for (index, entry) in entries.enumerated() {
            let state: String
            switch entry.state {
            case .stopped: state = L("未运行", "Not running")
            case .starting: state = L("启动中", "Starting…")
            case .running: state = L("运行中", "Running")
            case .stopping: state = L("退出中", "Quitting…")
            }
            let group: String
            switch entry.profile.group {
            case .defaultAccount: group = L("默认账号", "Default account")
            case .group(let id): group = groups.first { $0.id == id }?.name ?? ""
            case nil: group = L("未分组", "No Group")
            }
            output("\(index + 1)\t\(entry.profile.qualifiedName)\t\(Self.colorLabel(entry.profile.color))\t\(state)\t\(group)\t\(entry.profile.id.uuidString)")
        }
    }
    func add(_ args: [String]) throws {
        guard args.count == 2, let client = ClientKind(rawValue: args[0]) else { throw Self.usage }
        guard locator.find(client) != nil else { throw MultiRunError(L("没有找到 \(ClientSpec(client).applicationName)，请安装客户端后再新建分身。", "\(ClientSpec(client).applicationName) wasn’t found. Install the client before creating a profile.")) }
        let profile = try store.create(client: client, name: args[1])
        output("\(profile.qualifiedName)\t\(profile.id.uuidString)")
        profilesDidChange()
    }
    func rename(_ args: [String]) throws {
        guard args.count == 2 else { throw Self.usage }
        let selected = try profile(args[0])
        try store.rename(selected, to: args[1])
        // 默认配置改名后全名不变，所以新名称单独写；从列表读回来的是实际存下的名字。
        let name = try store.load().first { $0.id == selected.id }?.name ?? args[1]
        output(L("已将 \(selected.qualifiedName) 改名为“\(name)”。", "Renamed \(selected.qualifiedName) to “\(name)”."))
        profilesDidChange()
    }
    func color(_ args: [String]) throws {
        guard args.count == 2 else { throw Self.usage }
        guard let index = Self.colorIndex(args[1]) else { throw MultiRunError(L("颜色无效，请用橙、蓝、绿、紫、粉、青、黄或石墨，也可以使用英文名。", "That color isn’t valid. Use orange, blue, green, purple, pink, teal, yellow, or graphite. Chinese names work too.")) }
        let selected = try profile(args[0])
        try store.setColor(selected, to: index)
        output(L("已将 \(selected.qualifiedName) 的颜色改为“\(Self.colorLabel(index))”。", "Changed the color of \(selected.qualifiedName) to “\(Self.colorLabel(index))”."))
        profilesDidChange()
    }
    func move(_ args: [String]) throws {
        guard args.count == 2 else { throw Self.usage }
        let destination: ProfileStore.Move
        if args[1] == "up" { destination = .up }
        else if args[1] == "down" { destination = .down }
        else if let number = Int(args[1]) { destination = .position(number) }
        else { throw Self.usage }
        let selected = try profile(args[0])
        try store.move(selected, to: destination)
        if let index = try store.listed().firstIndex(where: { $0.id == selected.id }) {
            output(L("已调整排序，\(selected.qualifiedName) 现在的序号是 \(index + 1)。", "Reordered. \(selected.qualifiedName) is now number \(index + 1)."))
        }
        profilesDidChange()
    }
    func remove(_ args: [String]) async throws {
        guard args.count == 1 else { throw Self.usage }
        let selected = try profile(args[0], exact: true)
        try await controller.remove(selected)
        output(L("已从列表移除 \(selected.qualifiedName)，数据还留着。要找回，在应用里点 ⋯ → 从其他工具导入。", "Removed \(selected.qualifiedName) from the list. Its data is still on this Mac. To get it back, click ⋯ → Import from Other Tools in the app."))
        profilesDidChange()
    }
    func delete(_ args: [String]) async throws {
        guard args.count == 1 || (args.count == 2 && args[1] == "--yes") else { throw Self.usage }
        let selected = try profile(args[0], exact: true, allowNumber: args.count == 1)
        guard selected.origin == .managed else { throw MultiRunError(L("只能删除 Multi-run 创建的分身。", "Only profiles created by Multi-run can be deleted.")) }
        guard args.count == 2 || confirm(L("将“\(selected.qualifiedName)”的登录信息和本机会话移到废纸篓？可以从废纸篓恢复。请先关闭用它打开的终端。", "Move the sign-in and chats of “\(selected.qualifiedName)” on this Mac to the Trash? You can restore them from the Trash. Close any Terminal windows opened with it first.")) else {
            throw MultiRunError(L("没有删除。请在终端确认，或明确使用 --yes。", "Nothing was deleted. Confirm in Terminal, or use --yes."))
        }
        try await controller.delete(selected)
        output(L("已删除 \(selected.qualifiedName)。", "Deleted \(selected.qualifiedName)."))
        profilesDidChange()
    }
}
