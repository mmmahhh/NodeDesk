import AppKit
import SwiftUI

struct ConversationView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var inbox: InboxModel
    @State private var isSending = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if let history = inbox.current {
                messages(history)
            } else if let error = inbox.error {
                ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            if let peer = inbox.currentPeer { input(peer) }
        }
        .navigationTitle(inbox.current?.talkTo.member_name ?? "私信")
        // 消息里的链接只放行站内帖子和 http(s) 外链
        .environment(\.openURL, OpenURLAction { url in
            switch ReaderNavigationPolicy.route(url) {
            case let .openPost(id, page, floor)?:
                app.openPost(id, floor: floor, page: floor == nil ? page : nil)
                return .handled
            case .external(let url)?:
                return .systemAction(url)
            default:
                return .discarded
            }
        })
        .toolbar {
            Button { app.closeDetail() } label: { Label("关闭", systemImage: "xmark") }
                .keyboardShortcut(.cancelAction)
            if let peer = inbox.currentPeer {
                Button { app.openUser(peer) } label: { Label("查看主页", systemImage: "person.crop.circle") }
            }
        }
    }

    private func messages(_ history: ConversationHistory) -> some View {
        let peer = history.talkTo.member_id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(history.msgArray) { message in
                        Bubble(message: message, mine: message.sender_id != peer).id(message.id)
                    }
                }
                .padding(16)
            }
            .onAppear { proxy.scrollTo(history.msgArray.last?.id, anchor: .bottom) }
            .onChange(of: history.msgArray.last?.id) { _, id in proxy.scrollTo(id, anchor: .bottom) }
        }
    }

    private func input(_ peer: Int) -> some View {
        let text = Binding(get: { inbox.drafts[peer] ?? "" }, set: { inbox.drafts[peer] = $0 })
        return VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: text)
                .frame(minHeight: 48, maxHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                .disabled(!app.canWrite)
                .accessibilityLabel("私信内容")
            HStack {
                if let error { Text(error).foregroundStyle(.red).font(.callout) }
                Spacer()
                Button(isSending ? "发送中…" : "发送") { send(text.wrappedValue, to: peer) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!app.canWrite || isSending || text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private func send(_ content: String, to peer: Int) {
        let session = app.sessionID
        isSending = true
        error = nil
        Task {
            defer { isSending = false }
            do {
                try await inbox.send(content, to: peer)
            } catch {
                guard session == app.sessionID else { return }
                let e = SiteError.from(error)
                self.error = e == .challenge ? "验证已完成，请重新发送" : e.localizedDescription
            }
        }
    }
}

private struct Bubble: View {
    let message: Message
    let mine: Bool

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 60) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
                Text(content)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(mine ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(mine ? Color.white : Color.primary)
                Text(TimeText.relative(message.created_at)).font(.caption2).foregroundStyle(.secondary)
            }
            if !mine { Spacer(minLength: 60) }
        }
    }

    /// markdown 只渲染行内格式；解析失败显示纯文本
    private var content: AttributedString {
        guard message.is_markdown,
              let parsed = try? AttributedString(markdown: message.content,
                                                 options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(message.content) }
        return parsed
    }
}
