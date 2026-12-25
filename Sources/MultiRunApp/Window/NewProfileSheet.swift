// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import SwiftUI
import MultiRunCore

struct NewProfileForm: Equatable {
    // 输入框提交后会把同样的文字再写一遍，那不算重新输入，报错要留着。
    var name = "" { didSet { if name != oldValue { error = nil } } }
    var color: Int
    private(set) var error: String?
    var canCreate: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // 失败时把原因留在弹窗里。
    mutating func submit(_ create: (String, Int) throws -> Void) -> Bool {
        guard canCreate else { return false }
        do { try create(name, color); return true }
        catch { self.error = error.localizedDescription; return false }
    }
}

struct NewProfileSheet: View {
    @ObservedObject var model: AppModel
    let client: ClientKind
    @State private var form: NewProfileForm
    @FocusState private var focused: Bool

    init(model: AppModel, client: ClientKind, color: Int, form: NewProfileForm? = nil) {
        self.model = model
        self.client = client
        _form = State(initialValue: form ?? NewProfileForm(color: color))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("新建 \(ClientSpec(client).title) 分身", "New \(ClientSpec(client).title) Profile")).font(.headline).padding(.horizontal, 20).padding(.top, 20)
            Form {
                TextField(L("名称", "Name"), text: $form.name, prompt: Text(L("例如：工作", "For example: Work"))).focused($focused)
                LabeledContent(L("颜色", "Color")) { ColorSwatches(selection: $form.color) }
                if let error = form.error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .onSubmit(create)
            Text(L("创建后点“打开”，在新窗口里登录。", "Once it’s created, click Open to sign in.")).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 20)
            HStack {
                Spacer()
                Button(L("取消", "Cancel"), role: .cancel) { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(L("创建", "Create"), action: create).keyboardShortcut(.defaultAction).disabled(!form.canCreate)
            }
            .padding(20)
        }
        .frame(width: 420)
        .background(QuitWhilePresented())
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func create() {
        if form.submit({ try model.createProfile(client, name: $0, color: $1) }) { model.sheet = nil }
    }
}
