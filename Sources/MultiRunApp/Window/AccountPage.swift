import SwiftUI
import MultiRunCore

// 鼠标停在哪一行。整页记一份，拖完换了位置也不会有标志留在别的行上。
struct RowHover: Equatable {
    private(set) var row: UUID?
    // 进出事件的先后不固定：离开时只有还是自己才清掉。
    mutating func update(_ id: UUID, inside: Bool) {
        if inside { row = id }
        else if row == id { row = nil }
    }
    mutating func clear() { row = nil }
}

struct AccountPage: View {
    @ObservedObject var model: AppModel
    let client: ClientKind
    @State private var hover: RowHover

    // 从不显示的窗口里收不到悬停事件，测试从这里给起始状态。
    init(model: AppModel, client: ClientKind, hover: RowHover = RowHover()) {
        self.model = model
        self.client = client
        _hover = State(initialValue: hover)
    }

    private var available: Bool { model.available(client) }
    private var onlyDefault: Bool { model.profiles.allSatisfy { $0.client != client || $0.origin == .system } }

    // 用 List 不用 Form：系统的拖动排序只在 List 里有效。卡片外观自己按分组表单画。
    var body: some View {
        List {
            if !available { Section { topSpace; missing.cardRow(first: true, last: true) } }
            ForEach(model.profileRuns(client, includingEmpty: true)) { run in
                Section {
                    // 默认那一项不能分组，没分组的这段总在最前面。
                    if available && run.id == nil { topSpace }
                    if run.profiles.isEmpty { emptyGroup(run.id).cardRow(first: true, last: true) }
                    // .onMove 挂在每段自己的 ForEach 上，拖不到别的段。
                    ForEach(Array(run.profiles.enumerated()), id: \.element.id) { index, profile in
                        AccountRow(profile: profile, model: model, draggable: run.profiles.count > 1, hovered: hover.row == profile.id)
                            .onHover { hover.update(profile.id, inside: $0) }
                            .cardRow(first: index == 0, last: index == run.profiles.count - 1, insets: 0)
                    }
                    .onMove { model.move(in: run.profiles, from: $0, to: $1) }
                } header: {
                    if let title = run.title { header(title) }
                }
                .listSectionSeparator(.hidden)
            }
            if available && onlyDefault { Section { guide.cardRow(first: true, last: true) }.listSectionSeparator(.hidden) }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        // 让下面那个 10pt 的占位行就是 10pt 高。
        .environment(\.defaultMinListRowHeight, 1)
        // 换过位置（拖动、旁白、命令行）后鼠标下面已经不是原来那一行。
        .onChange(of: model.profiles.map(\.id)) { hover.clear() }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button(L("全部打开", "Open All")) { model.openAll(client) }.disabled(!available)
                    Button(L("全部退出", "Quit All")) { model.quitAll(client) }
                    Divider()
                    Button(L("从其他工具导入…", "Import from Other Tools…")) { model.showImports() }
                } label: { Label(L("更多", "More"), systemImage: "ellipsis") }
                    .menuIndicator(.hidden)
                    .help(L("全部打开、全部退出、导入", "Open all, quit all, or import"))
                Button { model.sheet = .newProfile(client) } label: { Label(L("新建分身", "New Profile"), systemImage: "plus") }
                    .disabled(!available)
                    .help(L("新建分身", "New Profile"))
            }
        }
    }

    // 和分组表单一样，第一张卡片离工具栏 20pt。用内容边距会把工具栏的分隔线一起推下去，单独一行又多出段间距。
    private var topSpace: some View {
        Color.clear.frame(height: 10).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.headline).foregroundStyle(.primary)
            InfoButton.group(client)
        }
        // 位置和上下留白照分组表单。
        .padding(.leading, 14).padding(.vertical, 6)
    }

    @ViewBuilder private func emptyGroup(_ reference: GroupReference?) -> some View {
        if case .group(let id) = reference, let group = model.groups.first(where: { $0.id == id }) {
            HStack {
                Text(L("没有分身", "No profiles")).foregroundStyle(.secondary)
                Spacer()
                // 确认框要进模态循环，等这次界面事件处理完。
                Button(L("删除分组…", "Delete Group…")) { RunLoop.main.perform { MainActor.assumeIsolated { model.confirmDeleteGroup(group) } } }
            }
            .padding(.vertical, 10)
        }
    }

    private var missing: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("没有找到 \(ClientSpec(client).applicationName)", "\(ClientSpec(client).applicationName) Not Found"))
                Text(L("把它安装到“应用程序”后，就可以打开和新建分身。", "Install it in Applications to open it and create profiles.")).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: "app.dashed") }
        .padding(.vertical, 8)
    }

    private var guide: some View {
        VStack(spacing: 8) {
            Text(L("再开一个分身", "Add Another Profile")).font(.headline)
            Text(L("新建后点“打开”，在新窗口里登录另一个账号。登录、会话和设置都互相分开。", "Create one, click Open, and sign in to another account in the new window. Sign-ins, chats, and settings stay separate."))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("从其他工具导入…", "Import from Other Tools…")) { model.showImports() }
                Button(L("新建分身", "New Profile")) { model.sheet = .newProfile(client) }.buttonStyle(.borderedProminent)
            }.padding(.top, 6)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 16).padding(.horizontal, 14)
    }
}

private extension View {
    // 一段的行底色拼成一张卡片：首行圆上角、末行圆下角，最后一行不画分隔线。
    // insets 是还要列表给行内容缩进多少；账号行自己带着边距，传 0。
    func cardRow(first: Bool, last: Bool, insets: CGFloat = AccountRow.margin) -> some View {
        let radius: CGFloat = 12
        // 分隔线两头和内容对齐。
        let separator = AccountRow.margin - insets
        // 列表自己还有边距：卡片离边 20pt，内容离卡片边再缩进一段。
        // 系统列表的分隔线不占高度，分组表单里占 1pt。
        return padding(.bottom, last ? 0 : 1)
            .listRowInsets(EdgeInsets(top: 0, leading: insets, bottom: 0, trailing: insets))
            .listRowBackground(
                UnevenRoundedRectangle(topLeadingRadius: first ? radius : 0, bottomLeadingRadius: last ? radius : 0,
                                       bottomTrailingRadius: last ? radius : 0, topTrailingRadius: first ? radius : 0, style: .continuous)
                    .fill(.quinary.opacity(0.7)).padding(.horizontal, 20))
            .listRowSeparator(.hidden, edges: .top)
            .listRowSeparator(last ? .hidden : .visible, edges: .bottom)
            .listRowSeparatorTint(Color.primary.opacity(0.055))
            .alignmentGuide(.listRowSeparatorLeading) { _ in separator }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width - separator }
    }
}
