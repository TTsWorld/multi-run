import SwiftUI
import MultiRunCore

struct SettingsPage: View {
    @ObservedObject var model: AppModel

    init(model: AppModel) { self.model = model }

    var body: some View {
        Form {
            Section(L("通用", "General")) {
                Picker(selection: Binding(get: { model.languageChoice }, set: model.chooseLanguage)) {
                    Text(L("跟随系统", "System")).tag(AppLanguage?.none)
                    Text("简体中文").tag(AppLanguage?.some(.chinese))
                    Text("English").tag(AppLanguage?.some(.english))
                } label: {
                    description(L("语言", "Language"), L("重新打开 Multi-run 后生效。", "Takes effect after you reopen Multi-run."))
                }
                Toggle(isOn: Binding(get: { model.loginAtLaunch }, set: model.setLoginAtLaunch)) {
                    description(L("登录时启动", "Open at login"), L("登录 Mac 后在后台启动，不打开窗口。", "Starts in the background when you log in, without opening the window."))
                }
                setting(\.quitClientsOnExit, L("退出 Multi-run 时一起退出分身", "Quit profiles with Multi-run"), L("默认的不会退出。", "The default one stays open."))
            }
            Section(L("分身", "Profiles")) {
                setting(\.loginInOwnWindow, L("在各自窗口里登录", "Sign in within each window"), L("把 Claude 的登录链接交给对应的窗口。", "Sends Claude sign-in links to the right window."))
                setting(\.reopenAfterClientUpdate, L("客户端更新后重新打开", "Reopen after updates"), L("Claude 或 Codex 更新时会关掉一些分身，更新后自动重新打开。", "Updating Claude or Codex closes some profiles. They reopen automatically afterward."))
                Toggle(isOn: Binding(get: { model.settings.launcherApps }, set: model.setLauncherApps)) {
                    description(L("每个分身一个启动器 App", "Launcher app for each profile"), L("默认的也有。放在个人的“应用程序”文件夹里，可以用聚焦搜索打开，也可以固定到程序坞。", "Includes the default one. Kept in your personal Applications folder, so you can open them with Spotlight or add them to the Dock."))
                }
            }
            Section(L("菜单栏", "Menu Bar")) {
                setting(\.showCurrentAccount, L("显示当前分身", "Show current profile"), L("正在使用 Claude 或 Codex 时，在图标旁显示是哪一个。", "While you’re using Claude or Codex, shows which one next to the icon."))
                setting(\.showRunningCount, L("显示运行数量", "Show running count"), L("没有显示名称时，显示有几个在运行。", "When no name is shown, shows how many are running."))
                setting(\.colorfulIcon, L("彩色图标", "Colored icon"), L("图标使用当前分身的颜色。", "The icon uses the current profile’s color."))
            }
            Section(L("更新", "Updates")) {
                Picker(L("更新 Multi-run", "Update Multi-run"), selection: Binding(get: { model.updater.preferences.mode }, set: model.updater.setMode)) {
                    ForEach(UpdateMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                updateStatus
            }
        }
        .formStyle(.grouped).toggleStyle(.switch).scrollContentBackground(.hidden)
    }

    private func description(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setting(_ key: WritableKeyPath<AppSettings, Bool>, _ title: String, _ detail: String) -> some View {
        Toggle(isOn: Binding(get: { model.settings[keyPath: key] }, set: { value in model.settingsChanged { $0[keyPath: key] = value } })) {
            description(title, detail)
        }
    }

    private var updateStatus: some View {
        let busy = model.checkingUpdate || model.updater.busy
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent(L("当前版本", "Current version")) {
                HStack(spacing: 8) {
                    Text(model.updater.version).foregroundStyle(.secondary)
                    Button(L("检查更新…", "Check for Updates…")) { model.checkForUpdates(inPage: true) }.disabled(busy)
                }
            }
            if busy {
                ProgressView().controlSize(.small).accessibilityLabel(L("正在检查更新", "Checking for updates"))
            } else if let result = model.updateResult {
                Text(result.message).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if result.needsDownload {
                    HStack {
                        Spacer()
                        Button(L("打开下载页", "Open Download Page")) { model.openDownloadPage() }
                    }
                }
            }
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
