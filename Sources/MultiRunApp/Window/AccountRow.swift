import SwiftUI
import MultiRunCore

struct RowStatus: Equatable {
    enum Actions: Equatable { case open, quitAndSwitch, progress }
    let text: String
    let running: Bool
    let actions: Actions

    init(state: InstanceState, copying: Bool, isDefault: Bool) {
        let label: String
        if copying { label = L("正在复制", "Duplicating…"); actions = .progress }
        else {
            switch state {
            case .stopped: label = L("未运行", "Not running"); actions = .open
            case .starting: label = L("正在启动", "Starting…"); actions = .progress
            case .stopping: label = L("正在退出", "Quitting…"); actions = .progress
            case .running: label = L("运行中", "Running"); actions = .quitAndSwitch
            }
        }
        running = !copying && state == .running
        text = isDefault ? label + L(" · 平时使用的账号", " · Your usual account") : label
    }
}

struct AccountRow: View {
    // 左右边距放在行里而不是列表的 insets 里，鼠标停在留白上也算停在这一行。
    static let margin: CGFloat = 14

    let profile: Profile
    @ObservedObject var model: AppModel
    // 同一段里还有别的行才能拖。
    let draggable: Bool
    // 鼠标停在这一行上。
    let hovered: Bool

    private var status: RowStatus {
        RowStatus(state: model.state(profile), copying: model.copyingProfiles.contains(profile.id), isDefault: profile.origin == .system)
    }
    private var available: Bool { model.available(profile.client) }

    var body: some View {
        let status = status
        HStack(spacing: 12) {
            Image(nsImage: model.icon(profile, points: 36)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).lineLimit(1).truncationMode(.middle).help(profile.name)
                HStack(spacing: 5) {
                    if status.running { Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true) }
                    Text(status.text).lineLimit(1)
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            actions(status)
            MoreButton(label: L("\(profile.name) 的更多操作", "More actions for \(profile.name)")) { menu }.fixedSize()
        }
        .padding(.vertical, 14)
        .padding(.horizontal, Self.margin)
        .contentShape(Rectangle())
        // 放在右键菜单和双击那两层下面，这一条里右键、双击照常。
        .overlay(alignment: .leading) { if draggable { handle } }
        // 不能抢走表格的按下，否则拖不起来。
        .simultaneousGesture(TapGesture(count: 2).onEnded { if status.actions != .progress && (status.running || available) { model.open(profile) } })
        .rightClickMenu { menu }
        .accessibilityActions {
            if model.canMove(profile, up: true) { Button(L("上移", "Move Up")) { model.move(profile, to: .up) } }
            if model.canMove(profile, up: false) { Button(L("下移", "Move Down")) { model.move(profile, to: .down) } }
        }
    }

    // 图标左边整条留白、整行高：手形和悬停提示都在这一条上，只对准六个点太难。
    private var handle: some View {
        Color.clear
            .frame(width: Self.margin)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) { if hovered { grip.padding(.leading, 8) } }
            .help(L("拖动换位置", "Drag to reorder"))
            .modifier(OpenHandPointer())
            .accessibilityHidden(true)
    }

    // 六个小点，系统没有合适的符号。只是提示，整行都能拖。
    private var grip: some View {
        HStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 2, height: 2) } }
            }
        }
        .foregroundStyle(.secondary)
    }

    private var menu: NSMenu { AccountMenu(profile: profile, model: model).make() }

    @ViewBuilder private func actions(_ status: RowStatus) -> some View {
        switch status.actions {
        case .open:
            Button(L("打开", "Open")) { model.open(profile) }.disabled(!available).accessibilityLabel(L("打开 \(profile.name)", "Open \(profile.name)"))
        case .quitAndSwitch:
            Button(L("退出", "Quit")) { model.quit(profile) }.accessibilityLabel(L("退出 \(profile.name)", "Quit \(profile.name)"))
            Button(L("切换", "Switch")) { model.open(profile) }.help(L("切换到它的窗口", "Switch to its window")).accessibilityLabel(L("切换到 \(profile.name)", "Switch to \(profile.name)"))
        case .progress:
            // 占住"打开"那一列的位置。
            Button(L("打开", "Open")) {}.hidden().overlay(ProgressView().controlSize(.small)).accessibilityLabel(status.text)
        }
    }
}

// 张开的手：不变光标，人不知道这里能拖。拖起来以后的光标由系统管。
private struct OpenHandPointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.grabIdle)
        } else {
            // 不用 push/pop：行可能在指针下被删掉或换走，配不成对。
            content.onContinuousHover { phase in
                if case .active = phase { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
            }
        }
    }
}
