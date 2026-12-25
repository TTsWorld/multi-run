// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import SwiftUI
import MultiRunCore

@MainActor
struct PanelView: View {
    @ObservedObject var model: AppModel
    var close: () -> Void
    var maximumHeight: CGFloat = 700
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部留白放在滚动区外面，滚动时账号行也不会顶到圆角。
            VStack(spacing: 5) {
                ForEach(model.notices, id: \.self) { text in
                    NoticeRow(text: text, model: model).font(.system(size: 11))
                        .padding(9).background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, model.notices.isEmpty ? 9 : 12)
            .padding(.bottom, model.notices.isEmpty ? 0 : 9)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }

            profileList

            VStack(spacing: 0) {
                Divider().padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 5)
                footerButton(L("打开 Multi-run", "Open Multi-run"), symbol: "macwindow") { model.openWindow(closingPanel: close) }
                footerButton(L("退出 Multi-run", "Quit Multi-run"), symbol: "power") { model.quitApplication { model.onQuitApplication?() ?? false } }
                    .keyboardShortcut("q")
                Spacer().frame(height: 9)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
        }
        .frame(width: 300)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .onExitCommand { close() }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            DispatchQueue.main.async { onHeightChange(height) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var profileList: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(ClientKind.allCases, id: \.self) { client in section(client) }
            }
            .padding(.horizontal, 8).padding(.bottom, 7)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .scrollIndicators(.hidden)
        .frame(height: min(contentHeight, max(1, maximumHeight - headerHeight - footerHeight)))
    }

    private func section(_ client: ClientKind) -> some View {
        VStack(spacing: 0) {
            let id: PanelSection = client == .claude ? .claude : .codex
            PanelSectionHeader(title: ClientSpec(client).title, detail: L("\(model.runningCount(client)) 个运行中", "\(model.runningCount(client)) running"), expanded: !model.isCollapsed(id), toggle: { model.toggleSection(id) }) {
                Menu {
                    Button(L("全部打开", "Open All")) { model.openAll(client) }.disabled(!model.available(client))
                    Button(L("全部退出", "Quit All")) { model.quitAll(client) }
                } label: {
                    // 旁白读的是图片自带的描述，写在菜单上的标签不起作用。
                    Image(nsImage: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: ClientSpec(client).title + L(" 操作", " actions"))!).frame(width: 20)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if !model.isCollapsed(id) {
                if !model.available(client) {
                    Text(L("没有找到 \(ClientSpec(client).applicationName)", "\(ClientSpec(client).applicationName) Not Found")).font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
                }
                ForEach(model.profileRuns(client)) { run in
                    if let title = run.title { Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.top, 7) }
                    ForEach(run.profiles) { profile in ProfileRow(profile: profile, model: model, close: close) }
                }
            }
        }
    }

    private func footerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) { Image(systemName: symbol).frame(width: 18); Text(title); Spacer() }
                .font(.system(size: 12)).padding(.horizontal, 18).frame(height: 31).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
}

@MainActor
private struct ProfileRow: View {
    let profile: Profile
    @ObservedObject var model: AppModel
    let close: () -> Void
    @State private var hover = false
    @Environment(\.colorScheme) private var colorScheme
    private var tint: Color { Color(nsColor: ProfileIcon.colors[profile.color]) }
    private var statusTint: Color {
        let base = ProfileIcon.colors[profile.color]
        let adjusted = base.blended(withFraction: colorScheme == .dark ? 0.20 : 0.45, of: colorScheme == .dark ? .white : .black) ?? base
        return Color(nsColor: adjusted)
    }
    private var state: InstanceState { model.state(profile) }
    private var active: Bool { state == .running || state == .stopping }
    private var showQuit: Bool { hover && state == .running }
    private var statusLabel: some View {
        Text(status).font(.system(size: 10, weight: .medium)).foregroundStyle(statusTint).frame(width: 42, alignment: .trailing)
    }
    private var status: String {
        if model.copyingProfiles.contains(profile.id) { return L("复制中", "Duplicating…") }
        switch state {
        case .stopped: return ""
        case .starting: return L("启动中", "Starting…")
        case .stopping: return L("退出中", "Quitting…")
        case .running: return model.frontmost == profile.id ? L("当前", "Current") : L("运行中", "Running")
        }
    }
    private var badge: some View {
        ZStack {
            Circle().fill(tint.opacity(active ? 1 : 0.13))
            if state == .starting { ProgressView().controlSize(.mini) }
            else { Text(profile.initial).font(.system(size: 11, weight: .semibold)).foregroundStyle(active ? .white : tint) }
        }.frame(width: 24, height: 24).accessibilityHidden(true)
    }
    var body: some View {
        HStack(spacing: 0) {
            Button { model.open(profile); close() } label: {
                HStack(spacing: 9) {
                    badge
                    Text(profile.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !showQuit { statusLabel }
                }
                    .frame(maxWidth: .infinity, minHeight: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!model.available(profile.client) && !active)
                .accessibilityLabel(L("打开或切换 \(ClientSpec(profile.client).title) · \(profile.name)", "Open or switch to \(ClientSpec(profile.client).title) · \(profile.name)")).accessibilityValue(status)
            if showQuit {
                Button { model.quit(profile) } label: { Image(systemName: "xmark.circle.fill").frame(width: 42, height: 28) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(L("退出 \(profile.name)", "Quit \(profile.name)")).accessibilityLabel(L("退出 \(profile.name)", "Quit \(profile.name)"))
            }
        }
        .padding(.horizontal, 10).frame(height: 38)
        .background(hover ? Color.primary.opacity(0.055) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .onHover { hover = $0 }.help(profile.qualifiedName)
        .rightClickMenu { AccountMenu(profile: profile, model: model, close: close).make() }
    }
}

@MainActor
struct PanelSectionHeader<Actions: View>: View {
    let title: String
    var detail: String? = nil
    let expanded: Bool
    let toggle: () -> Void
    @ViewBuilder var actions: () -> Actions
    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let detail { Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit() }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title + L("，展开或收起", ", expand or collapse"))
            actions()
            Button(action: toggle) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
            }.buttonStyle(.plain).accessibilityLabel(L("展开或收起", "Expand or collapse ") + title)
        }.padding(.horizontal, 10).padding(.vertical, 7)
    }
}
