import SwiftUI
import MultiRunCore

struct ImportSheet: View {
    @ObservedObject var model: AppModel

    init(model: AppModel) { self.model = model }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("从其他工具导入", "Import from Other Tools")).font(.headline)
                Text(L("只记录位置，不会移动或改动原来的数据。", "Only the location is recorded. Your data isn’t moved or changed."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.top, 20)
            if model.candidates.isEmpty {
                ContentUnavailableView(L("没有可导入的分身", "Nothing to Import"), systemImage: "tray",
                                       description: Text(L("已经在列表里的不会再列出。", "Profiles already in the list aren’t shown.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(ClientKind.allCases, id: \.self) { client in
                        let candidates = model.candidates.filter { $0.client == client }
                        if !candidates.isEmpty {
                            Section(ClientSpec(client).title) {
                                ForEach(candidates) { row($0) }
                            }
                        }
                    }
                }
                .formStyle(.grouped).scrollContentBackground(.hidden)
            }
            if let error = model.importError {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button(L("完成", "Done")) { model.sheet = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .background(alignment: .trailing) {
                Button(L("取消", "Cancel")) { model.sheet = nil }
                    .keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
            }
        }
        .frame(width: 500, height: 400)
        .background(QuitWhilePresented())
    }

    private func row(_ candidate: ImportCandidate) -> some View {
        HStack(spacing: 10) {
            Group {
                if let image = model.clientIcon(candidate.client, points: 28) { Image(nsImage: image) }
                else { Image(systemName: "app.dashed").font(.title2) }
            }
            .frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name).lineLimit(1).truncationMode(.middle)
                Text(candidate.source.label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(candidate.data.path)
            Spacer(minLength: 8)
            if model.importedCandidates.contains(candidate.id) {
                Label(L("已导入", "Imported"), systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                Button(L("导入", "Import")) { model.importCandidate(candidate) }
                    .accessibilityLabel(L("导入 \(candidate.name)", "Import \(candidate.name)"))
            }
        }
    }
}
