// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import SwiftUI
import MultiRunCore

struct SettingsPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section(L("通用", "General")) {
                Picker(selection: Binding(get: { model.languageChoice }, set: { model.chooseLanguage($0) })) {
                    Text(L("跟随系统", "System")).tag(AppLanguage?.none)
                    // 语言用自己的文字写，看不懂当前界面的人也能找到。
                    Text("简体中文").tag(AppLanguage?.some(.chinese))
                    Text("English").tag(AppLanguage?.some(.english))
                } label: {
                    Text(L("语言", "Language"))
                    Text(L("重新打开 Multi-run 后生效。", "Takes effect after you reopen Multi-run."))
                }
                toggle(L("登录时启动", "Open at login"), L("登录 Mac 后在后台启动，不打开窗口。", "Starts in the background when you log in, without opening the window."),
                       Binding(get: { model.loginAtLaunch }, set: { model.setLoginAtLaunch($0) }))
                option(L("退出 Multi-run 时一起退出分身", "Quit profiles with Multi-run"), L("默认的不会退出。", "The default one stays open."), \.quitClientsOnExit)
            }
            Section(L("分身", "Profiles")) {
                option(L("在各自窗口里登录", "Sign in within each window"), L("把 Claude 的登录链接交给对应的窗口。MultiClaude 运行时由它处理。", "Sends Claude sign-in links to the right window. MultiClaude handles them while it’s running."), \.loginInOwnWindow)
                option(L("客户端更新后重新打开", "Reopen after updates"), L("Claude 或 Codex 更新时会关掉一些分身，更新后自动重新打开。", "Updating Claude or Codex closes some profiles. They reopen automatically afterward."), \.reopenAfterClientUpdate)
                toggle(L("每个分身一个启动器 App", "Launcher app for each profile"), L("默认的也有。放在个人的“应用程序”文件夹里，可以用聚焦搜索打开，也可以固定到程序坞。", "Includes the default one. Kept in your personal Applications folder, so you can open them with Spotlight or add them to the Dock."),
                       Binding(get: { model.settings.launcherApps }, set: { model.setLauncherApps($0) }))
            }
            Section(L("菜单栏", "Menu Bar")) {
                option(L("显示当前分身", "Show current profile"), L("正在使用 Claude 或 Codex 时，在图标旁显示是哪一个。", "While you’re using Claude or Codex, shows which one next to the icon."), \.showCurrentAccount)
                option(L("显示运行数量", "Show running count"), L("没有显示名称时，显示有几个在运行。", "When no name is shown, shows how many are running."), \.showRunningCount)
                option(L("彩色图标", "Colored icon"), L("图标使用当前分身的颜色。", "The icon uses the current profile’s color."), \.colorfulIcon)
            }
            Section(L("更新", "Updates")) { UpdateSettings(model: model, updater: model.updater) }
        }
        .formStyle(.grouped)
    }

    private func option(_ title: String, _ detail: String, _ key: WritableKeyPath<AppSettings, Bool>) -> some View {
        toggle(title, detail, Binding(get: { model.settings[keyPath: key] }, set: { value in model.settingsChanged { $0[keyPath: key] = value } }))
    }
    private func toggle(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) {
            Text(title)
            Text(detail)
        }
        .toggleStyle(.switch)
    }
}

private struct UpdateSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updater: Updater

    var body: some View {
        Picker(L("更新 Multi-run", "Update Multi-run"), selection: Binding(get: { updater.preferences.mode }, set: { updater.setMode($0) })) {
            ForEach(UpdateMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        LabeledContent {
            HStack(spacing: 8) {
                Text(updater.version)
                Button(L("检查更新…", "Check for Updates…")) { model.checkForUpdates(inPage: true) }.disabled(updater.busy || model.checkingUpdate)
            }
        } label: {
            Text(L("当前版本", "Current version"))
            if updater.busy || model.checkingUpdate {
                ProgressView().controlSize(.small).accessibilityLabel(L("正在检查更新", "Checking for updates"))
            } else if let result = model.updateResult {
                Text(result.message)
            }
        }
        if let result = model.updateResult, result.needsDownload {
            HStack { Spacer(); Button(L("打开下载页", "Open Download Page")) { model.openDownloadPage() } }
        }
    }
}

extension UpdateOutcome {
    var needsDownload: Bool {
        switch self {
        case .downloadPage, .failed: return true
        default: return false
        }
    }
}
