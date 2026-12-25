// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import SwiftUI
import MultiRunCore

struct ImportSheet: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("从其他工具导入", "Import from Other Tools")).font(.headline)
                Text(L("只记录位置，不会移动或改动原来的数据。", "Only the location is recorded. Your data isn’t moved or changed.")).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.top, 20)
            if model.candidates.isEmpty {
                ContentUnavailableView(L("没有可导入的分身", "Nothing to Import"), systemImage: "tray",
                                       description: Text(L("已经在列表里的不会再列出。", "Profiles already in the list aren’t shown.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(ClientKind.allCases, id: \.self) { client in
                        let found = model.candidates.filter { $0.client == client }
                        if !found.isEmpty {
                            Section(ClientSpec(client).title) { ForEach(found) { row($0) } }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
            if let error = model.importError {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                // 一个按钮只能带一个快捷键，Esc 交给看不见的取消按钮。弹窗里没有焦点控件，onExitCommand 收不到。
                Button(L("完成", "Done")) { model.sheet = nil }.keyboardShortcut(.defaultAction)
                    .background {
                        Button(L("取消", "Cancel")) { model.sheet = nil }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
                    }
            }
            .padding(20)
        }
        .frame(width: 500, height: 400)
        .background(QuitWhilePresented())
    }

    private func row(_ candidate: ImportCandidate) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = model.clientIcon(candidate.client, points: 28) { Image(nsImage: icon) }
                else { Image(systemName: "app.dashed").font(.title2).frame(width: 28, height: 28) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name).lineLimit(1).truncationMode(.middle)
                Text(candidate.source.label).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(candidate.data.path)
            }
            Spacer(minLength: 8)
            if model.importedCandidates.contains(candidate.id) {
                Label(L("已导入", "Imported"), systemImage: "checkmark").foregroundStyle(.secondary).fixedSize()
            } else {
                Button(L("导入", "Import")) { model.importCandidate(candidate) }.accessibilityLabel(L("导入 \(candidate.name)", "Import \(candidate.name)"))
            }
        }
    }
}
