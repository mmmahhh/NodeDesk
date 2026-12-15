import SwiftUI

struct NewPostView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: ComposeModel
    @Environment(\.dismiss) private var dismiss
    @State private var showStickers = false

    var body: some View {
        Group {
            if app.canWrite { form } else { loginPrompt }
        }
        .frame(minWidth: 560, minHeight: 460)
        .alert("发到内板", isPresented: Binding(get: { model.paidConfirm != nil }, set: { if !$0 { model.paidConfirm = nil } })) {
            Button("继续发布") { model.confirmPaid(onPosted: posted) }
            Button("取消", role: .cancel) { model.paidConfirm = nil }
        } message: {
            Text("发内板站点会扣 5 鸡腿。")
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("分区", selection: $model.category) {
                    ForEach(app.categories.filter { $0.adminOnly != true }) { Text($0.cn_text).tag($0.key) }
                }
                .frame(width: 200)
                TextField("标题", text: $model.title)
                    .textFieldStyle(.roundedBorder)
            }
            TextEditor(text: $model.content)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                .modifier(ImageDropModifier(uploads: app.uploads, editor: "compose", isStillValid: uploadTarget(), insert: append))
            HStack {
                EditorTools(uploads: app.uploads, editor: "compose", isStillValid: uploadTarget(), insert: append,
                            showStickers: $showStickers)
                if let error = model.error {
                    Text(error).foregroundStyle(.red).font(.callout).lineLimit(2)
                } else if let hint = model.validationMessage, !model.title.isEmpty || !model.content.isEmpty {
                    Text(hint).foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Text("⌘↩ 发布").font(.caption).foregroundStyle(.secondary)
                Button(model.isSending ? "发布中…" : "发布") { model.submit(onPosted: posted) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.isSending || app.uploads.isUploading("compose") || model.validationMessage != nil)
            }
        }
        .padding(16)
    }

    private var loginPrompt: some View {
        ContentUnavailableView {
            Label(app.isSigningOut ? "正在退出登录…" : "登录后发帖", systemImage: "person.crop.circle.badge.exclamationmark")
        } actions: {
            if !app.isSigningOut { Button("登录") { app.showLogin = true } }
        }
    }

    private func uploadTarget() -> @MainActor () -> Bool {
        let session = app.sessionID, serial = model.draftSerial
        return { [app, model] in app.sessionID == session && model.draftSerial == serial }
    }

    private func append(_ snippet: String) {
        let c = model.content
        model.content = c + (c.isEmpty || c.hasSuffix("\n") || snippet.hasPrefix(":") ? "" : "\n") + snippet
    }

    private func posted(_ id: Int?) {
        dismiss()
        app.feed.refresh()
        if let id { app.openPost(id) }
    }
}
