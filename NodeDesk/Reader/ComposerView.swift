import SwiftUI

/// 点「引用」「回复」时要插入回复框的文字
enum ComposerInsert: Equatable {
    case quote(name: String, floor: Int, postId: Int, page: Int, snippet: String)
    case reply(name: String, floor: Int)

    static let snippetLength = 60

    var text: String {
        switch self {
        case let .quote(name, floor, postId, page, snippet):
            var s = "> @\(name) [#\(floor)](https://www.nodeseek.com/post-\(postId)-\(page)#\(floor))\n"
            if !snippet.isEmpty { s += "> \(snippet)\n" }
            return s + "\n"
        case let .reply(name, floor):
            return "@\(name) #\(floor) "
        }
    }

    /// 引用片段：正文第一行非空、非引用的文字，截断
    static func snippet(_ markdown: String) -> String {
        let line = markdown.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix(">") } ?? ""
        return line.count > snippetLength ? String(line.prefix(snippetLength)) + "…" : line
    }
}

struct ComposerView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var reader: ReaderModel
    let postId: Int
    @Binding var insert: ComposerInsert?
    @State private var isSending = false
    @State private var error: String?
    @State private var showStickers = false
    @State private var showPreview = false
    @State private var showPoll = false
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focused: Bool

    private var text: Binding<String> {
        Binding(get: { reader.drafts[postId] ?? "" }, set: { reader.drafts[postId] = $0 })
    }

    var body: some View {
        if reader.info?.locked == true {
            notice("帖子已锁定")
        } else if !app.canWrite {
            HStack {
                Text(app.isSigningOut ? "正在退出登录…" : "登录后回复").foregroundStyle(.secondary)
                if !app.isSigningOut { Button("登录") { app.showLogin = true } }
            }
            .frame(maxWidth: .infinity)
            .padding(12)
        } else {
            editor
        }
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: text)
                .font(.body)
                .focused($focused)
                .frame(height: isExpanded ? nil : Self.collapsedHeight)
                .frame(minHeight: isExpanded ? 80 : nil, maxHeight: isExpanded ? 160 : nil)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text("写下你的回复… 支持 ⌘V 粘贴或拖拽图片自动上传 NodeImage")
                            .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("回复内容")
                .modifier(ImageDropModifier(uploads: app.uploads, editor: editorKey, isStillValid: uploadTarget(), insert: append))
                .modifier(ImagePasteModifier(uploads: app.uploads, editor: editorKey, isFocused: focused,
                                             isStillValid: uploadTarget(), insert: append))
            if isExpanded && showPreview {
                PreviewWebView(markdown: text.wrappedValue, dark: colorScheme == .dark,
                               options: ReaderHTML.Options(textSize: app.prefs.textSize, foldLongCode: false))
                    .frame(height: 140)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            }
            if isExpanded {
            HStack {
                EditorTools(uploads: app.uploads, editor: editorKey, isStillValid: uploadTarget(), insert: append,
                            showStickers: $showStickers, isFocused: focused, preview: $showPreview,
                            poll: ($showPoll, app.polls))
                if let error { Text(error).foregroundStyle(.red).font(.callout).lineLimit(2) }
                Spacer()
                Text("⌘↩").font(.caption).foregroundStyle(.secondary)
                Button { send() } label: { Label(isSending ? "发送中…" : "发送", systemImage: "paperplane") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isSending || app.uploads.isUploading(editorKey)
                              || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            }
        }
        .padding(isExpanded ? 12 : 8)
        .animation(.easeOut(duration: 0.15), value: isExpanded)
        .onChange(of: insert) { _, value in
            guard let value else { return }
            let current = text.wrappedValue
            text.wrappedValue = current + (current.isEmpty || current.hasSuffix("\n") ? "" : "\n") + value.text
            insert = nil
            focused = true
        }
    }

    /// 平时一行；获得焦点、有内容或有错误时展开
    private static let collapsedHeight: CGFloat = 22
    private var isExpanded: Bool {
        focused || !text.wrappedValue.isEmpty || error != nil || showStickers || showPoll || showPreview || app.uploads.isUploading(editorKey)
    }

    private var editorKey: String { "reply:\(postId)" }

    /// 上传开始时记下会话、帖子和草稿代次；写回前三者都没变才插入
    private func uploadTarget() -> @MainActor () -> Bool {
        let session = app.sessionID, epoch = reader.draftEpoch(postId), post = postId
        return { [app, reader] in
            app.sessionID == session && reader.postId == post && reader.draftEpoch(post) == epoch
        }
    }

    private func append(_ snippet: String) {
        let current = text.wrappedValue
        text.wrappedValue = current + (current.isEmpty || current.hasSuffix("\n") || snippet.hasPrefix(":") ? "" : "\n") + snippet
    }

    private func notice(_ message: String) -> some View {
        Text(message).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(12)
    }

    private func send() {
        let content = text.wrappedValue
        let session = app.sessionID
        isSending = true
        error = nil
        Task {
            defer { isSending = false }
            do {
                try await reader.reply(content)
            } catch {
                guard session == app.sessionID else { return }
                let e = SiteError.from(error)
                self.error = e == .challenge ? "验证已完成，请重新发送" : e.localizedDescription
            }
        }
    }
}
