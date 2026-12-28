import AppKit
import MultiRunCore

@MainActor
final class MainMenu: NSObject, NSMenuItemValidation {
    private let model: AppModel
    let menu = NSMenu()
    private let services = NSMenu()
    private let windows = NSMenu(title: L("窗口", "Window"))
    private let help = NSMenu(title: L("帮助", "Help"))

    init(model: AppModel) {
        self.model = model
        super.init()
        let application = NSMenu(title: "Multi-run")
        add(application, L("关于 Multi-run", "About Multi-run"), #selector(showAbout))
        add(application, L("检查更新…", "Check for Updates…"), #selector(checkForUpdates))
        application.addItem(.separator())
        add(application, L("设置…", "Settings…"), #selector(showSettings), ",")
        application.addItem(.separator())
        add(application, L("服务", "Services")).submenu = services
        application.addItem(.separator())
        add(application, L("隐藏 Multi-run", "Hide Multi-run"), #selector(NSApplication.hide(_:)), "h", target: nil)
        add(application, L("隐藏其他", "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: nil)
        add(application, L("全部显示", "Show All"), #selector(NSApplication.unhideAllApplications(_:)), target: nil)
        application.addItem(.separator())
        add(application, L("退出 Multi-run", "Quit Multi-run"), #selector(NSApplication.terminate(_:)), "q", target: nil)

        let file = NSMenu(title: L("文件", "File"))
        add(file, L("新建分身…", "New Profile…"), #selector(newProfile), "n")
        add(file, L("从其他工具导入…", "Import from Other Tools…"), #selector(importProfiles))
        file.addItem(.separator())
        add(file, L("关闭", "Close"), #selector(NSWindow.performClose(_:)), "w", target: nil)

        // 这些动作走响应链，输入框才能用对应的快捷键。
        let edit = NSMenu(title: L("编辑", "Edit"))
        add(edit, L("撤销", "Undo"), Selector(("undo:")), "z", target: nil)
        add(edit, L("重做", "Redo"), Selector(("redo:")), "z", [.command, .shift], target: nil)
        edit.addItem(.separator())
        add(edit, L("剪切", "Cut"), #selector(NSText.cut(_:)), "x", target: nil)
        add(edit, L("拷贝", "Copy"), #selector(NSText.copy(_:)), "c", target: nil)
        add(edit, L("粘贴", "Paste"), #selector(NSText.paste(_:)), "v", target: nil)
        add(edit, L("删除", "Delete"), #selector(NSText.delete(_:)), target: nil)
        add(edit, L("全选", "Select All"), #selector(NSText.selectAll(_:)), "a", target: nil)

        let view = NSMenu(title: L("显示", "View"))
        add(view, L("隐藏边栏", "Hide Sidebar"), #selector(toggleSidebar), "s", [.command, .control])
        add(view, L("进入全屏幕", "Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], target: nil)

        add(windows, L("最小化", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m", target: nil)
        add(windows, L("缩放", "Zoom"), #selector(NSWindow.performZoom(_:)), target: nil)
        windows.addItem(.separator())
        add(windows, "Multi-run", #selector(showMainWindow))
        windows.addItem(.separator())
        add(windows, L("前置全部窗口", "Bring All to Front"), #selector(NSApplication.arrangeInFront(_:)), target: nil)

        add(help, L("Multi-run 帮助", "Multi-run Help"), #selector(showHelp))

        for submenu in [application, file, edit, view, windows, help] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
    }

    func install(in application: NSApplication) {
        application.mainMenu = menu
        application.servicesMenu = services
        application.windowsMenu = windows
        application.helpMenu = help
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector? = nil, _ key: String = "",
                     _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        add(menu, title, action, key, modifiers, target: self)
    }
    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                     _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject?) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = action == nil ? nil : target
        return item
    }

    // 在设置和关于页时沿用上一次看的客户端。
    private var newProfileClient: ClientKind { model.lastClient }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(newProfile): return model.available(newProfileClient)
        case #selector(toggleSidebar): item.title = model.sidebarVisible ? L("隐藏边栏", "Hide Sidebar") : L("显示边栏", "Show Sidebar")
        default: break
        }
        return true
    }

    @objc private func showAbout() { model.page = .about; model.showWindow() }
    @objc private func showSettings() { model.page = .settings; model.showWindow() }
    @objc private func showMainWindow() { model.showWindow() }
    @objc private func checkForUpdates() { model.checkForUpdates() }
    @objc func newProfile() {
        guard model.available(newProfileClient) else { return }
        model.showWindow()
        model.sheet = .newProfile(newProfileClient)
    }
    @objc private func importProfiles() { model.showWindow(); model.showImports() }
    @objc private func toggleSidebar() { model.sidebarVisible.toggle() }
    @objc private func showHelp() { model.openRepository() }
}
