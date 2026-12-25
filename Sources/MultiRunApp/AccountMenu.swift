import AppKit
import MultiRunCore

// 闭包形式的菜单项。菜单在打开时才建，看到的是打开那一刻的状态。
final class ActionMenuItem: NSMenuItem {
    private var run: () -> Void = {}
    convenience init(_ title: String, enabled: Bool = true, run: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.run = run; target = self; isEnabled = enabled
    }
    @objc func fire() { run() }
}

// 面板和窗口共用的分身菜单：只放动作，其他选项都在分身设置里。不适用的不显示。
@MainActor
struct AccountMenu {
    let profile: Profile
    let model: AppModel
    var close: () -> Void = {}

    func make() -> NSMenu {
        let groups = [launch, manage, removal].filter { !$0.isEmpty }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // 分隔线是菜单项，每处都要新建一个。
        groups.map { [NSMenuItem.separator()] + $0 }.joined().dropFirst().forEach(menu.addItem)
        return menu
    }

    private var launch: [NSMenuItem] {
        let state = model.state(profile)
        let running = state == .running || state == .stopping
        let available = model.available(profile.client)
        var items = [ActionMenuItem(running ? L("切换到窗口", "Switch to Window") : L("打开", "Open"), enabled: running || available) { [profile, model, close] in
            model.open(profile); close()
        }]
        if running { items.append(ActionMenuItem(L("退出", "Quit"), enabled: state == .running) { [profile, model] in model.quit(profile) }) }
        items.append(ActionMenuItem(L("登录…", "Sign In…"), enabled: available) { [profile, model] in model.login(profile) })
        if model.canOpenTerminal(profile) {
            items.append(ActionMenuItem(profile.client == .claude ? L("在终端打开 Claude Code", "Open Claude Code in Terminal") : L("在终端打开 Codex", "Open Codex in Terminal")) { [profile, model, close] in
                model.terminal(profile, close: close)
            })
        }
        return items
    }

    private var manage: [NSMenuItem] {
        [ActionMenuItem(profile.origin == .system ? L("设置…", "Settings…") : L("分身设置…", "Profile Settings…")) { [profile, model, close] in
            model.editSettings(profile, closingPanel: close)
        },
         ActionMenuItem(profile.origin == .system ? L("复制为分身…", "Duplicate as Profile…") : L("复制分身…", "Duplicate Profile…"), enabled: !model.copyingProfiles.contains(profile.id)) { [profile, model] in model.confirmDuplicate(profile) }]
    }

    private var removal: [NSMenuItem] {
        switch profile.origin {
        case .system: return []
        case .managed: return [ActionMenuItem(L("删除分身…", "Delete Profile…")) { [profile, model] in model.confirmDelete(profile) }]
        // 导入的只去掉列表里的记录，不用确认。
        case .imported: return [ActionMenuItem(L("从列表移除", "Remove from List")) { [profile, model] in model.accountTask { await model.remove(profile) } }]
        }
    }
}
