import SwiftUI

struct FeedListView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var app: AppModel
    @ObservedObject var feed: FeedModel
    @ObservedObject var reader: ReaderModel
    @State private var searchText = ""
    @State private var isSearchInvalid = false

    var body: some View {
        List(selection: selectionBinding) {
            ForEach(feed.items) { item in
                FeedRow(item: item, showCategory: feed.query != nil || feed.category == "all" || feed.category == "award",
                        newReplies: feed.newReplies(item), prefetch: { await app.client.prefetch(postId: item.postId) },
                        openAuthor: { app.openUser(item.authorUid) })
                    .tag(item.postId)
                    .onAppear { if item.postId == feed.items.last?.postId { feed.loadMore() } }
            }
            footer
        }
        .listStyle(.inset)
        .overlay { emptyState }
        // 排序放在列表上方而不是工具栏：工具栏有搜索框后放不下，会被挤进溢出菜单
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("排序", selection: Binding(get: { feed.sort }, set: { feed.setSort($0) })) {
                Text("回复").tag(FeedSort.reply)
                Text("发布").tag(FeedSort.postTime)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("按最后回复或发布时间排序")
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .navigationTitle(feed.query.map { "搜索：\($0)" } ?? app.categoryName(feed.category))
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索帖子")
        .onSubmit(of: .search) {
            isSearchInvalid = !feed.search(searchText)
        }
        .onChange(of: searchText) { _, text in
            // 点了搜索框的清除按钮：回到原频道
            if text.isEmpty, feed.query != nil { feed.search("") }
        }
        .onChange(of: feed.query) { _, query in if query == nil { searchText = "" } }
        .alert("搜索词太长", isPresented: $isSearchInvalid) {
            Button("好") {}
        } message: { Text("最多 \(SiteClient.maxQueryLength) 个字。") }
        .navigationSubtitle(feed.items.isEmpty ? "" : "\(feed.items.count) 条")
        .toolbar {
            ToolbarItemGroup {
                Button { openWindow(id: "compose") } label: { Label("发新帖", systemImage: "square.and.pencil") }
                    .help("发新帖（⌘N）")
                Button { feed.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .disabled(feed.phase == .loading)
            }
        }
        .navigationSplitViewColumnWidth(min: 320, ideal: 404, max: 560)
    }

    private var selectionBinding: Binding<Int?> {
        Binding(get: { app.detail == .post ? reader.postId : nil },
                set: { if let id = $0, !(app.detail == .post && id == reader.postId) { app.openPost(id) } })
    }

    @ViewBuilder private var footer: some View {
        switch feed.phase {
        case .loadingMore:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        case .failed(let message) where !feed.items.isEmpty:
            HStack {
                Text(message).foregroundStyle(.secondary)
                Button("重试") { feed.retry() }
            }
            .frame(maxWidth: .infinity)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var emptyState: some View {
        if feed.items.isEmpty {
            switch feed.phase {
            case .loading:
                ProgressView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("重试") { feed.retry() }
                    if feed.query != nil, app.user == nil { Button("登录") { app.showLogin = true } }
                }
            default:
                if let query = feed.query {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView("暂无帖子", systemImage: "tray")
                }
            }
        }
    }
}

private struct FeedRow: View {
    static let prefetchDelay: Duration = .milliseconds(250)

    let item: FeedItem
    let showCategory: Bool
    let newReplies: Int?
    let prefetch: () async -> Void
    let openAuthor: () -> Void
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if showCategory { Tag(text: item.categoryName, color: .secondary) }
                if item.isPinned { Tag(text: "置顶", color: .orange) }
                if item.isAward { Tag(text: "精华", color: .yellow) }
                Text(TimeText.relative(iso: item.lastActiveISO, fallback: item.lastActiveText)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                replies
            }
            Text(item.title)
                .font(.body.weight(.medium))
                .lineLimit(2)
                .foregroundStyle(newReplies == nil ? .primary : .secondary)
            HStack(spacing: 6) {
                Button(action: openAuthor) {
                    HStack(spacing: 6) {
                        Avatar(uid: item.authorUid, size: 16)
                        Text(item.authorName)
                    }
                }
                .buttonStyle(.plain)
                .help("查看 \(item.authorName) 的主页")
                Spacer()
                Label("\(item.views)", systemImage: "eye").labelStyle(.titleAndIcon)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { inside in
            hoverTask?.cancel()
            guard inside else { return }
            hoverTask = Task {
                try? await Task.sleep(for: Self.prefetchDelay)
                if !Task.isCancelled { await prefetch() }
            }
        }
        .onDisappear { hoverTask?.cancel() }
    }

    @ViewBuilder private var replies: some View {
        HStack(spacing: 2) {
            Image(systemName: "bubble.right")
            Text("\(item.comments)")
            if let newReplies, newReplies > 0 {
                Text("+\(newReplies)").foregroundStyle(Color.accentColor).fontWeight(.semibold)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(color == .secondary ? Color.secondary : color)
    }
}
