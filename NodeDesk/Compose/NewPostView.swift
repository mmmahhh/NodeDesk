import SwiftUI

struct NewPostView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: ComposeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var showStickers = false
    @State private var showPoll = false
    @State private var mode = Mode.write
    @FocusState private var editorFocused: Bool

    enum Mode: String, CaseIterable, Identifiable {
        case write = "编辑", split = "对照", preview = "预览"
        var id: Self { self }
    }

    var body: some View {
        Group {
            if app.canWrite { form } else { loginPrompt }
        }
        .frame(minWidth: 720, minHeight: 520)
        .alert("发到内板", isPresented: Binding(get: { model.paidConfirm != nil }, set: { if !$0 { model.paidConfirm = nil } })) {
            Button("继续发布") { model.confirmPaid(onPosted: posted) }
            Button("取消", role: .cancel) { model.paidConfirm = nil }
        } message: {
            Text("发内板站点会扣 5 鸡腿。")
        }
    }

    private var form: some View {
        VStack(spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                TextField("标题", text: $model.title, prompt: Text("输入清晰简洁的标题…"))
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .padding(.vertical, 4)
                Divider()
                categoryRow
                editorArea
                footer
            }
            .padding(16)
        }
    }

    // MARK: - 头部：标题、编辑 / 对照 / 预览、发布

    private var header: some View {
        HStack(spacing: 12) {
            Text("发布新讨论").font(.headline)
            Spacer()
            Picker("模式", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button { model.submit(onPosted: posted) } label: {
                Label(model.isSending ? "发布中…" : "发布帖子", systemImage: "paperplane")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.isSending || app.uploads.isUploading("compose") || model.validationMessage != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 版块和阅读限制

    private var categoryRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("版块").font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            FlowLayout(spacing: 6) {
                ForEach(app.categories.filter { $0.adminOnly != true }) { c in
                    chip(c.cn_text, isOn: model.category == c.key) { model.category = c.key }
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Text("阅读限制").font(.callout).foregroundStyle(.secondary)
                Picker("阅读限制", selection: $model.rank) {
                    ForEach(ReadLimit.options(myLevel: app.myProfile?.rank, current: model.rank), id: \.rank) { Text($0.title).tag($0.rank) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(isOn ? Color.accentColor : Color.primary)
                .background(Capsule().fill(isOn ? Color.accentColor.opacity(0.14) : Color.clear))
                .overlay(Capsule().stroke(isOn ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.3)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - 编辑区和预览

    private var editorArea: some View {
        HStack(spacing: 12) {
            if mode != .preview { editor }
            if mode != .write {
                PreviewWebView(markdown: model.content, dark: colorScheme == .dark, options: previewOptions)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.background))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
            }
        }
        .frame(minHeight: 280)
    }

    private var editor: some View {
        TextEditor(text: $model.content)
            .font(.body)
            .focused($editorFocused)
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10).fill(.background))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
            .overlay(alignment: .topLeading) {
                if model.content.isEmpty {
                    Text("支持 Markdown 语法；直接 ⌘V 粘贴或拖拽图片将自动上传到 NodeImage 图床…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("正文")
            .modifier(ImageDropModifier(uploads: app.uploads, editor: "compose", isStillValid: uploadTarget(), insert: append))
            .modifier(ImagePasteModifier(uploads: app.uploads, editor: "compose", isFocused: editorFocused,
                                         isStillValid: uploadTarget(), insert: append))
    }

    private var previewOptions: ReaderHTML.Options {
        ReaderHTML.Options(textSize: app.prefs.textSize, foldLongCode: false)
    }

    // MARK: - 底栏

    private var footer: some View {
        HStack {
            EditorTools(uploads: app.uploads, editor: "compose", isStillValid: uploadTarget(), insert: append,
                        showStickers: $showStickers, isFocused: editorFocused,
                        poll: ($showPoll, app.polls))
            if let error = model.error {
                Text(error).foregroundStyle(.red).font(.callout).lineLimit(2)
            } else if let hint = model.validationMessage, !model.title.isEmpty || !model.content.isEmpty {
                Text(hint).foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            Text("草稿自动保存 · ⌘↩ 发布").font(.caption).foregroundStyle(.secondary)
        }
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
