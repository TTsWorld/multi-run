import SwiftUI
import MultiRunCore

@MainActor
struct PanelView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    let maximumHeight: CGFloat
    let onHeightChange: (CGFloat) -> Void
    @State private var noticeHeight: CGFloat = 9
    @State private var listHeight: CGFloat = 440
    @State private var footerHeight: CGFloat = 80

    init(model: AppModel, close: @escaping () -> Void, maximumHeight: CGFloat = 700, onHeightChange: @escaping (CGFloat) -> Void = { _ in }) {
        self.model = model
        self.close = close
        self.maximumHeight = maximumHeight
        self.onHeightChange = onHeightChange
    }

    var body: some View {
        VStack(spacing: 0) {
            notices.reportPanelHeight { noticeHeight = $0 }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(ClientKind.allCases, id: \.self) { client in
                        if model.profiles.contains(where: { $0.client == client }) { section(client) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 7)
                .fixedSize(horizontal: false, vertical: true)
                .reportPanelHeight { listHeight = $0 }
            }
            .scrollIndicators(.hidden)
            .frame(height: min(listHeight, max(1, maximumHeight - noticeHeight - footerHeight)))
            footer.reportPanelHeight { footerHeight = $0 }
        }
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5).allowsHitTesting(false) }
        .reportPanelHeight { height in DispatchQueue.main.async { onHeightChange(height) } }
        .frame(maxHeight: .infinity, alignment: .top)
        .onExitCommand(perform: close)
    }

    private var notices: some View {
        VStack(spacing: 5) {
            ForEach(model.notices, id: \.self) { text in
                NoticeRow(text: text, model: model)
                    .font(.system(size: 11)).padding(9)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, model.notices.isEmpty ? 9 : 12)
        .padding(.bottom, model.notices.isEmpty ? 0 : 9)
    }

    private func section(_ client: ClientKind) -> some View {
        let section = client == .claude ? PanelSection.claude : .codex
        let title = ClientSpec(client).title
        let count = model.runningCount(client)
        let expanded = !model.isCollapsed(section)
        return VStack(alignment: .leading, spacing: 0) {
            PanelSectionHeader(title: title, detail: L("\(count) 个运行中", "\(count) running"), expanded: expanded,
                               toggle: { model.toggleSection(section) }) {
                Menu {
                    Button(L("全部打开", "Open All")) { model.openAll(client) }.disabled(!model.available(client))
                    Button(L("全部退出", "Quit All")) { model.quitAll(client) }
                } label: {
                    Image(nsImage: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: title + L(" 操作", " actions"))!)
                }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).frame(width: 20)
            }
            if expanded {
                if !model.available(client) {
                    Text(L("没有找到 \(ClientSpec(client).applicationName)", "\(ClientSpec(client).applicationName) Not Found"))
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
                }
                ForEach(model.profileRuns(client)) { run in
                    if let name = run.title {
                        Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.top, 7)
                    }
                    ForEach(run.profiles) { PanelProfileRow(profile: $0, model: model, close: close) }
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 5)
            footerButton(L("打开 Multi-run", "Open Multi-run"), icon: "macwindow") {
                model.openWindow(closingPanel: close)
            }
            footerButton(L("退出 Multi-run", "Quit Multi-run"), icon: "power") {
                model.quitApplication { model.onQuitApplication?() ?? false }
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.bottom, 9)
    }

    private func footerButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).accessibilityHidden(true)
                Text(title)
                Spacer()
            }
            .font(.system(size: 12)).padding(.horizontal, 18).frame(height: 31).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

@MainActor
struct PanelSectionHeader<Actions: View>: View {
    let title: String
    let detail: String?
    let expanded: Bool
    let toggle: () -> Void
    let actions: () -> Actions

    init(title: String, detail: String? = nil, expanded: Bool, toggle: @escaping () -> Void, @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self.detail = detail
        self.expanded = expanded
        self.toggle = toggle
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                HStack(spacing: 4) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 4)
                    if let detail {
                        Text(detail).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title + L("，展开或收起", ", expand or collapse"))
            actions()
            Button(action: toggle) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.primary)
                    .frame(width: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("展开或收起", "Expand or collapse ") + title)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }
}

private struct PanelProfileRow: View {
    let profile: Profile
    @ObservedObject var model: AppModel
    let close: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    private var state: InstanceState { model.state(profile) }
    private var copying: Bool { model.copyingProfiles.contains(profile.id) }
    private var solid: Bool { state == .running || state == .stopping }
    private var color: NSColor { ProfileIcon.colors.indices.contains(profile.color) ? ProfileIcon.colors[profile.color] : ProfileIcon.colors[0] }
    private var status: String {
        if copying { return L("复制中", "Duplicating…") }
        switch state {
        case .starting: return L("启动中", "Starting…")
        case .stopping: return L("退出中", "Quitting…")
        case .running: return model.frontmost == profile.id ? L("当前", "Current") : L("运行中", "Running")
        case .stopped: return ""
        }
    }

    var body: some View {
        let canOpen = !copying && (solid || model.available(profile.client))
        let showQuit = hovered && state == .running && !copying
        Button {
            model.open(profile)
            close()
        } label: {
            HStack(spacing: 4) {
                HStack(spacing: 9) {
                    badge
                    ViewThatFits(in: .horizontal) {
                        Text(profile.name).fixedSize()
                        Text(profile.name).lineLimit(1).truncationMode(.middle).help(profile.name)
                    }
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(status).font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(nsColor: color.blended(withFraction: scheme == .dark ? 0.2 : 0.45,
                                                                  of: scheme == .dark ? .white : .black) ?? color))
                    .lineLimit(1).frame(width: 42, alignment: .trailing).opacity(showQuit ? 0 : 1).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .accessibilityLabel(L("打开或切换 \(ClientSpec(profile.client).title) · \(profile.name)", "Open or switch to \(ClientSpec(profile.client).title) · \(profile.name)"))
        .accessibilityValue(status)
        .overlay(alignment: .trailing) {
            if showQuit {
                Button(L("退出", "Quit")) { model.quit(profile) }
                    .buttonStyle(.bordered).controlSize(.small).frame(minWidth: 42)
                    .accessibilityLabel(L("退出 \(profile.name)", "Quit \(profile.name)"))
                    .padding(.trailing, 10)
            }
        }
        .background(hovered ? Color.primary.opacity(0.055) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .rightClickMenu { AccountMenu(profile: profile, model: model, close: close).make() }
    }

    private var badge: some View {
        ZStack {
            Circle().fill(Color(nsColor: color).opacity(solid ? 1 : 0.13))
            if state == .starting { ProgressView().controlSize(.mini) }
            else {
                Text(profile.initial).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(solid ? Color.white : Color(nsColor: color))
            }
        }
        .frame(width: 24, height: 24).accessibilityHidden(true)
    }
}

private extension View {
    func reportPanelHeight(_ report: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if height.isFinite && height >= 0 { report(height) }
        }
    }
}
