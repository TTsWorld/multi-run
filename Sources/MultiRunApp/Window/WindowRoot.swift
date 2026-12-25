import SwiftUI
import MultiRunCore

struct WindowRoot: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(get: { model.sidebarVisible ? .all : .detailOnly },
                                                      set: { model.sidebarVisible = $0 != .detailOnly })) {
            // 没有任何工具栏项目时标题栏会变矮，切换页面就会跳；边栏按钮让工具栏一直在。
            sidebar
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    if model.sidebarVisible { ToolbarItem { sidebarButton } }
                }
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            detail.safeAreaInset(edge: .top, spacing: 0) { notices }
                .toolbar {
                    if !model.sidebarVisible { ToolbarItem(placement: .navigation) { sidebarButton } }
                }
        }
        .sheet(item: $model.sheet) { WindowSheetContent(model: model, sheet: $0) }
    }

    private var sidebarButton: some View {
        let title = model.sidebarVisible ? L("隐藏边栏", "Hide Sidebar") : L("显示边栏", "Show Sidebar")
        return Button { model.sidebarVisible.toggle() } label: { Label(title, systemImage: "sidebar.leading") }
            .help(title)
    }

    private var sidebar: some View {
        List(selection: Binding(get: { model.page }, set: { if let page = $0 { model.page = page } })) {
            Section(L("应用", "Apps")) {
                ForEach(ClientKind.allCases, id: \.self) { client in
                    Label { Text(ClientSpec(client).title) } icon: {
                        if let icon = model.clientIcon(client, points: 18) { Image(nsImage: icon) }
                        else { Image(systemName: "app.dashed") }
                    }
                    .badge(model.profiles.filter { $0.client == client }.count)
                    .tag(Page.accounts(client))
                }
            }
            Section("Multi-run") {
                Label(L("设置", "Settings"), systemImage: "gearshape").tag(Page.settings)
                Label(L("关于", "About"), systemImage: "info.circle").tag(Page.about)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.page {
        case .accounts(let client): AccountPage(model: model, client: client).id(client)
        case .settings: SettingsPage(model: model)
        case .about: AboutPage(version: model.updater.version, openRepository: model.openRepository, openLicense: model.openLicense)
        }
    }

    @ViewBuilder private var notices: some View {
        if !model.notices.isEmpty {
            VStack(spacing: 0) {
                ForEach(model.notices, id: \.self) { text in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "info.circle.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                        NoticeRow(text: text, model: model)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 9)
                    Divider()
                }
            }
            .background(.bar)
        }
    }
}

// 窗口里弹出的内容。单独成类型，测试可以直接承载它。
struct WindowSheetContent: View {
    @ObservedObject var model: AppModel
    let sheet: WindowSheet

    var body: some View {
        switch sheet {
        case .newProfile(let client): NewProfileSheet(model: model, client: client, color: model.nextColor(client))
        case .imports: ImportSheet(model: model)
        case .profileSettings(let id):
            // 弹窗开着时换一个分身，系统只换内容；不换身份，表单还是上一个的。
            if let profile = model.profiles.first(where: { $0.id == id }) { ProfileSettingsSheet(model: model, form: model.settingsForm(for: profile)).id(id) }
            // 弹出前就被命令行删掉了。
            else { Color.clear.onAppear { model.sheet = nil } }
        }
    }
}
