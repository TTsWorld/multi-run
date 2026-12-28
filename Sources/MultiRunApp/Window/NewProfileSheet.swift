import SwiftUI
import MultiRunCore

struct NewProfileForm: Equatable {
    var name: String = "" {
        didSet { if name != oldValue { error = nil } }
    }
    var color: Int
    private(set) var error: String?
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canCreate: Bool { !trimmedName.isEmpty }

    mutating func submit(_ create: (String, Int) throws -> Void) -> Bool {
        guard canCreate else { return false }
        do {
            try create(trimmedName, color)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    init(name: String = "", color: Int, error: String? = nil) {
        self.name = name
        self.color = color
        self.error = error
    }
}

struct NewProfileSheet: View {
    @ObservedObject var model: AppModel
    let client: ClientKind
    @State private var form: NewProfileForm
    @State private var submitting = false
    @FocusState private var nameFocused: Bool

    init(model: AppModel, client: ClientKind, color: Int, form: NewProfileForm? = nil) {
        self.model = model
        self.client = client
        _form = State(initialValue: form ?? NewProfileForm(color: color))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let title = ClientSpec(client).title
            Text(L("新建 \(title) 分身", "New \(title) Profile"))
                .font(.headline).padding(.horizontal, 20).padding(.top, 20)
            Form {
                TextField(L("名称", "Name"), text: $form.name, prompt: Text(L("例如：工作", "For example: Work")))
                    .focused($nameFocused)
                LabeledContent(L("颜色", "Color")) { ColorSwatches(selection: $form.color) }
                if let error = form.error {
                    Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .onSubmit(submit)
            Text(client == .claude
                 ? L("创建后点“打开”，在新窗口里登录。", "Once it’s created, click Open to sign in.")
                 : L("创建后点“打开”，在新窗口里登录。一次只登录一个 Codex 分身。", "Once it’s created, click Open to sign in. Sign in to one Codex profile at a time."))
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20)
            HStack {
                Spacer()
                Button(L("取消", "Cancel"), role: .cancel) { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(L("创建", "Create"), action: submit).keyboardShortcut(.defaultAction).disabled(!form.canCreate || submitting)
            }
            .padding(20)
        }
        .frame(width: 420)
        .background(QuitWhilePresented())
        .onAppear { DispatchQueue.main.async { nameFocused = true } }
    }

    private func submit() {
        guard form.canCreate, !submitting else { return }
        submitting = true
        let sheet = model.sheet
        // 回车可能同时触发表单提交和默认按钮。
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                defer { submitting = false }
                guard model.sheet == sheet else { return }
                if form.submit({ try model.createProfile(client, name: $0, color: $1) }) { model.sheet = nil }
            }
        }
    }
}
