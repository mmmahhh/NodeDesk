import SwiftUI

@MainActor
enum TimeText {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func date(_ text: String) -> Date? {
        iso.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// ISO 时间 → 「3 分钟前」；解析不了就原样返回
    static func relative(_ text: String, now: Date = Date()) -> String {
        guard let date = date(text) else { return text }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: now)
    }

    /// 站点给的是英文相对时间（如 11h ago），有 ISO 时间就换成中文
    static func relative(iso: String?, fallback: String, now: Date = Date()) -> String {
        guard let iso, date(iso) != nil else { return fallback }
        return relative(iso, now: now)
    }
}

struct InboxListView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var inbox: InboxModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("分类", selection: $inbox.tab) {
                ForEach(InboxModel.Tab.allCases) { tab in
                    Text(title(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)
            if let error = inbox.error {
                Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 10)
            }
            list
        }
        .navigationTitle("收件箱")
        .toolbar {
            ToolbarItemGroup {
                if let kind = kind(inbox.tab) {
                    Button("全部已读") { Task { await inbox.markAllViewed(kind) } }
                        .disabled(!app.canWrite || !inbox.items(kind).contains { !$0.viewed })
                }
                Button { inbox.load(inbox.tab) } label: { Label("刷新", systemImage: "arrow.clockwise") }
            }
        }
        .onChange(of: inbox.tab) { _, tab in inbox.load(tab) }
        .navigationSplitViewColumnWidth(min: 320, ideal: 404, max: 560)
    }

    private func title(_ tab: InboxModel.Tab) -> String {
        let count = switch tab {
        case .reply: app.unread.reply
        case .atMe: app.unread.atMe
        case .messages: app.unread.message
        }
        return count > 0 ? "\(tab.title) \(count)" : tab.title
    }

    private func kind(_ tab: InboxModel.Tab) -> NotificationKind? {
        switch tab {
        case .reply: .reply
        case .atMe: .atMe
        case .messages: nil
        }
    }

    @ViewBuilder private var list: some View {
        if let kind = kind(inbox.tab) {
            let items = inbox.items(kind)
            List(items) { item in
                Button { open(item, kind: kind) } label: { NotificationRow(item: item, kind: kind) }
                    .buttonStyle(.plain)
            }
            .listStyle(.inset)
            .overlay { placeholder(isEmpty: items.isEmpty) }
        } else {
            let me = app.user?.member_id ?? 0
            List(inbox.conversations, id: \.max_id) { summary in
                let peer = summary.peer(me: me)
                Button { app.openConversation(peer.uid) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Avatar(uid: peer.uid, size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(peer.name).fontWeight(unreadFromPeer(summary, me: me) ? .bold : .regular)
                                Spacer()
                                Text(TimeText.relative(summary.created_at)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(summary.content).lineLimit(1).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
            .overlay { placeholder(isEmpty: inbox.conversations.isEmpty) }
        }
    }

    private func unreadFromPeer(_ s: ConversationSummary, me: Int) -> Bool {
        !s.viewed && s.sender_id != me
    }

    @ViewBuilder private func placeholder(isEmpty: Bool) -> some View {
        if isEmpty {
            if inbox.isLoading { ProgressView() } else { ContentUnavailableView("没有消息", systemImage: "tray") }
        }
    }

    private func open(_ item: NotificationItem, kind: NotificationKind) {
        if app.canWrite { Task { await inbox.markViewed(item, kind: kind) } }
        app.openPost(item.post_id, floor: item.floor_id)
    }
}

private struct NotificationRow: View {
    let item: NotificationItem
    let kind: NotificationKind

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(item.viewed ? Color.clear : Color.accentColor).frame(width: 7, height: 7).padding(.top, 6)
            Avatar(uid: item.commenter_id, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("\(item.commenter_name) \(kind == .reply ? "回复了你" : "提到了你")\(item.floor_id.map { " #\($0)" } ?? "")")
                        .fontWeight(item.viewed ? .regular : .bold)
                    Spacer()
                    Text(TimeText.relative(item.created_at)).font(.caption).foregroundStyle(.secondary)
                }
                Text(item.title).lineLimit(2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
