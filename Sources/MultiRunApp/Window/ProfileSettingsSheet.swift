import SwiftUI
import MultiRunCore

struct ProfileSettingsForm: Equatable {
    enum GroupChoice: Hashable {
        case ungrouped, defaultAccount, existing(UUID), new

        init(_ reference: GroupReference?) {
            switch reference {
            case nil: self = .ungrouped
            case .defaultAccount: self = .defaultAccount
            case .group(let id): self = .existing(id)
            }
        }
        // .new 保存时才创建，这里没有可引用的分组。
        var reference: GroupReference? {
            switch self {
            case .ungrouped, .new: return nil
            case .defaultAccount: return .defaultAccount
            case .existing(let id): return .group(id)
            }
        }
    }
    enum Seed: Hashable { case empty, defaultAccount, current }
    struct Values: Equatable {
        var name: String
        var color: Int
        var group: GroupChoice
        var opensAtLaunch: Bool
        var launcher: Bool
        var launcherName: String
        var docked: Bool
    }

    let id: UUID
    let original: Values
    // 默认的和导入的 Codex 不能分组；导入的分身没有自己的设置目录时，新分组没有它现在的设置可复制。
    let canGroup: Bool
    let canCopyCurrentSettings: Bool
    // 放到程序坞要有启动器：两个开关互相带动。
    var values: Values {
        didSet {
            if oldValue.launcher && !values.launcher { values.docked = false }
            if !oldValue.docked && values.docked { values.launcher = true }
            if values != oldValue { error = nil }
        }
    }
    var groupName = "" { didSet { if groupName != oldValue { error = nil } } }
    var seed = Seed.empty { didSet { if seed != oldValue { error = nil } } }
    var error: String?

    init(profile: Profile, launcher: Bool, docked: Bool) {
        id = profile.id
        canGroup = profile.origin != .system && !(profile.client == .codex && profile.origin == .imported)
        canCopyCurrentSettings = profile.origin != .imported || profile.importedHome != nil
        original = Values(name: profile.name, color: profile.color, group: GroupChoice(profile.group), opensAtLaunch: profile.opensAtLaunch,
                          launcher: launcher, launcherName: profile.launcherName ?? "", docked: docked)
        values = original
    }

    var groupChanged: Bool { values.group != original.group }
    var canSave: Bool { !values.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && values != original }

    // 只放改过的项，弹窗开着时命令行改了别的项不会被旧值盖掉。
    func changes(launcherDefault: Bool) -> ProfileChanges {
        var changes = ProfileChanges()
        if values.name != original.name { changes.name = values.name }
        if values.color != original.color { changes.color = values.color }
        if values.opensAtLaunch != original.opensAtLaunch { changes.opensAtLaunch = values.opensAtLaunch }
        // 和总开关一样时不单独记。
        if values.launcher != original.launcher { changes.launcher = .some(values.launcher == launcherDefault ? nil : values.launcher) }
        if values.launcherName != original.launcherName { changes.launcherName = .some(values.launcherName) }
        return changes
    }
}

struct ProfileSettingsSheet: View {
    @ObservedObject var model: AppModel
    @State private var form: ProfileSettingsForm
    @State private var saving = false
    // 打开时读一次配置文件，不在每次重绘时读。
    @State private var provider: ProviderInfo?
    @FocusState private var nameFocused: Bool
    private let availableHeight: CGFloat?

    // availableHeight 是弹窗能用的屏幕高度，不传取主屏幕的。
    init(model: AppModel, form: ProfileSettingsForm, availableHeight: CGFloat? = nil) {
        self.model = model
        self.availableHeight = availableHeight
        _form = State(initialValue: form)
    }

    // 表单之外还有标题、按钮和上面的窗口工具栏。
    private var maximumFormHeight: CGFloat { (availableHeight ?? NSScreen.main?.visibleFrame.height ?? 800) - 200 }

    private var profile: Profile? { model.profiles.first { $0.id == form.id } }

    var body: some View {
        if let profile {
            content(profile)
                .frame(width: 560)
                .background(QuitWhilePresented())
                .onAppear { DispatchQueue.main.async { nameFocused = true } }
        } else {
            Color.clear.onAppear { model.sheet = nil }
        }
    }

    private func content(_ profile: Profile) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title(profile)
            Form {
                Section {
                    TextField(L("名称", "Name"), text: $form.values.name).focused($nameFocused)
                    LabeledContent(L("颜色", "Color")) { ColorSwatches(selection: $form.values.color) }
                    if form.canGroup { group(profile) }
                    Toggle(L("随 Multi-run 打开", "Open with Multi-run"), isOn: $form.values.opensAtLaunch)
                }
                launcher(profile)
                details(profile)
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            // 按内容定高；屏幕放不下时只滚表单，取消和保存一直看得见。
            .frame(maxHeight: maximumFormHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onSubmit(save)
            if let error = form.error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 12)
            }
            HStack {
                Spacer()
                Button(L("取消", "Cancel"), role: .cancel) { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(L("保存", "Save"), action: save).keyboardShortcut(.defaultAction).disabled(!form.canSave)
            }
            // 表单滚动时底部的留白会滚出去，按钮上面另留一点。
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 20)
        }
        .onChange(of: model.clientDirectories(profile).home, initial: true) { _, home in
            provider = ProviderInfo.read(client: profile.client, home: home)
        }
    }

    // 图标跟着正在改的名称和颜色变。
    private func title(_ profile: Profile) -> some View {
        var preview = profile
        preview.name = form.values.name; preview.color = form.values.color
        return HStack(spacing: 10) {
            Image(nsImage: model.icon(preview, points: 32)).accessibilityHidden(true)
            Text(L("“\(profile.name)”的设置", "“\(profile.name)” Settings")).font(.headline).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 20).padding(.top, 20)
    }

    @ViewBuilder private func group(_ profile: Profile) -> some View {
        Picker(selection: $form.values.group) {
            Text(model.groupTitle(nil)).tag(ProfileSettingsForm.GroupChoice.ungrouped)
            Text(model.groupTitle(.defaultAccount)).tag(ProfileSettingsForm.GroupChoice.defaultAccount)
            ForEach(model.groups.filter { $0.client == profile.client }) { Text($0.name).tag(ProfileSettingsForm.GroupChoice.existing($0.id)) }
            Divider()
            Text(L("新建分组…", "New Group…")).tag(ProfileSettingsForm.GroupChoice.new)
        } label: {
            HStack(spacing: 5) { Text(L("分组", "Group")); InfoButton.group(profile.client) }
        }
        if form.values.group == .new {
            TextField(L("分组名称", "Group name"), text: $form.groupName, prompt: Text(L("例如：客户项目", "For example: Clients")))
            Picker(selection: $form.seed) {
                Text(L("空白", "Empty")).tag(ProfileSettingsForm.Seed.empty)
                Text(L("默认账号的设置", "Settings from the default account")).tag(ProfileSettingsForm.Seed.defaultAccount)
                if form.canCopyCurrentSettings {
                    Text(L("这个分身现在的设置", "This profile’s current settings")).tag(ProfileSettingsForm.Seed.current)
                }
            } label: {
                HStack(spacing: 5) {
                    Text(L("初始内容", "Start with"))
                    InfoButton(text: L("设置里的密钥也会一起复制；历史、记忆和登录不会复制。", "Keys stored in the settings are copied too. History, memory, and sign-ins aren’t."),
                               label: L("初始内容说明", "About starting content"))
                }
            }
        }
    }

    private func launcher(_ profile: Profile) -> some View {
        let app = model.accountLaunchers.applications[profile.id]
        return Section {
            Toggle(isOn: $form.values.launcher) {
                HStack(spacing: 5) {
                    Text(L("启动器 App", "Launcher app"))
                    InfoButton(text: L("在个人的“应用程序”文件夹里生成一个小 App，可以用聚焦搜索打开它，也可以放到程序坞。", "Creates a small app in your personal Applications folder. Open it with Spotlight or keep it in the Dock."),
                               label: L("启动器说明", "About launcher apps"))
                }
            }
            HStack {
                TextField(L("启动器名称", "Launcher name"), text: $form.values.launcherName,
                          prompt: Text("\(ClientSpec(profile.client).title) \(form.values.name)"))
                    .disabled(!form.values.launcher)
                folderButton(L("在访达中显示启动器", "Show launcher in Finder"), help: app?.path) { model.revealLauncher(profile) }
                    .disabled(app == nil)
            }
            Toggle(L("放到程序坞", "Keep in Dock"), isOn: $form.values.docked)
        }
    }

    // 这个分身现在实际用的目录、服务和运行情况，只读。
    private func details(_ profile: Profile) -> some View {
        let folders = model.clientDirectories(profile)
        let pids = model.controller.instances[profile.id]?.map(\.identity.pid) ?? []
        return Section {
            folderRow(L("家目录", "Home Dir"), folders.home, source: ClientSpec(profile.client).homeVariable,
                      label: L("在访达中显示家目录", "Show home folder in Finder"))
            folderRow(L("数据目录", "Data Dir"), folders.data, source: "--user-data-dir",
                      label: L("在访达中显示数据目录", "Show data folder in Finder"))
            detailRow(L("服务商", "Provider"), provider?.serviceText(profile.client) ?? "",
                      info: profile.client != .claude ? nil : InfoButton(
                        text: L("读自家目录里的 settings.json，只影响 Claude Code，桌面端的聊天不受影响。",
                                "Read from settings.json in the home folder. It affects Claude Code only, not chats in the desktop app."),
                        label: L("服务商说明", "About the provider")))
            // 官方服务没什么可看的，改过才显示。
            if let address = provider?.addressText { detailRow("Base URL", address) }
            if let key = provider?.keyText { detailRow(L("密钥变量", "Env key"), key) }
            detailRow(L("状态", "Status"), Self.status(model.state(profile), pids: pids, lastLaunched: model.controller.lastLaunched[profile.id]))
        }
    }

    // source 是客户端认的变量名或参数名，放在悬停提示里。
    private func folderRow(_ title: String, _ url: URL, source: String, label: String) -> some View {
        detailRow(title, Self.abbreviated(url, home: model.store.paths.userHome), help: source + "\n" + url.path,
                  button: AnyView(folderButton(label) { model.showFolder(url) }.disabled(!Self.isDirectory(url))))
    }

    // 不用 LabeledContent：值长了它会换到下一行，这里要省略中间。没有按钮的行留出同样的位置，值才能对齐。
    private func detailRow(_ title: String, _ value: String, help: String? = nil, info: InfoButton? = nil, button: AnyView? = nil) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text(title)
                if let info { info }
            }
            .fixedSize()
            Spacer(minLength: 12)
            Text(value).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary).textSelection(.enabled).help(help ?? value)
            if let button { button } else { Image(systemName: "folder").hidden() }
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    static func status(_ state: InstanceState, pids: [pid_t], lastLaunched: Date?) -> String {
        switch state {
        case .stopped:
            guard let lastLaunched else { return L("未运行", "Not running") }
            let time = lastLaunched.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: AppLanguage.current.rawValue)))
            return L("上次打开：\(time)", "Last opened \(time)")
        case .starting: return L("正在启动", "Starting…")
        case .stopping: return L("正在退出", "Quitting…")
        case .running: return L("运行中", "Running") + " · pid " + pids.map(String.init).joined(separator: L("、", ", "))
        }
    }

    static func abbreviated(_ url: URL, home: URL) -> String {
        url.path.hasPrefix(home.path + "/") ? "~" + url.path.dropFirst(home.path.count) : url.path
    }

    // 几个按钮看着一样，旁白要说清是哪一个。
    private func folderButton(_ label: String, help: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "folder") }
            .buttonStyle(.borderless)
            .help(help ?? L("在访达中显示", "Show in Finder"))
            .accessibilityLabel(label)
    }

    // 保存里可能要弹确认框，不能在界面更新当中进模态循环；回车会同时触发提交和默认按钮，只做一次。
    private func save() {
        guard !saving, form.canSave else { return }
        saving = true
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                defer { saving = false }
                switch model.saveSettings(form) {
                case .saved: model.sheet = nil
                case .cancelled: break
                case .failed(let reason): form.error = reason
                }
            }
        }
    }
}

extension ProviderInfo {
    private static var unreadableText: String { L("无法读取", "Can’t be read") }
    private static var notSetText: String { L("未设置", "Not set") }

    func serviceText(_ client: ClientKind) -> String {
        switch service {
        case .official: return client == .claude ? L("Anthropic 官方", "Official Anthropic") : L("OpenAI 官方", "Official OpenAI")
        case .bedrock: return "Amazon Bedrock"
        case .vertex: return "Google Vertex AI"
        case .custom(let name): return name ?? L("自定义", "Custom")
        case .unreadable: return Self.unreadableText
        }
    }
    // 没改过，或者整个文件都读不了时是 nil，不单独占一行。
    var addressText: String? {
        guard service != .unreadable else { return nil }
        switch address {
        case .official: return nil
        case .url(let url): return url
        case .notSet: return Self.notSetText
        case .unreadable: return Self.unreadableText
        }
    }
    var keyText: String? {
        guard service != .unreadable else { return nil }
        switch key {
        case .notNeeded: return nil
        case .notSet: return Self.notSetText
        case .variable(let name): return name
        case .unreadable: return Self.unreadableText
        }
    }
}
