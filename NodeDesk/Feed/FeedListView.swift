import SwiftUI

struct FeedListView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var feed: FeedModel
    @ObservedObject var reader: ReaderModel

    var body: some View {
        let visible = feed.visibleItems(keeping: app.detail == .post ? reader.postId : nil)
        let hidden = feed.items.count - visible.count
        List(selection: selectionBinding) {
            ForEach(Array(visible.enumerated()), id: \.element.postId) { index, item in
                FeedRow(item: item, showCategory: feed.query != nil || ["all", "award", FeedModel.hotChannel, FeedModel.lotteryChannel].contains(feed.category),
                        rank: feed.isHot ? index + 1 : nil, ended: feed.isLottery && Lottery.isEnded(item),
                        newReplies: feed.newReplies(item), prefetch: { await app.client.prefetch(postId: item.postId) },
                        openAuthor: { app.openUser(item.authorUid) })
                    .tag(item.postId)
                    // 按可见列表的最后一行翻页：被过滤掉的行不会出现，用原列表会停在半路
                    .onAppear { if item.postId == visible.last?.postId { feed.loadMore() } }
            }
            footer(hidden: hidden, isEmpty: visible.isEmpty)
        }
        .listStyle(.inset)
        .overlay { emptyState(isEmpty: visible.isEmpty, hidden: hidden) }
        // 排序放在列表上方而不是工具栏：工具栏有搜索框后放不下，会被挤进溢出菜单
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                if feed.isHot {
                    Picker("时间范围", selection: Binding(get: { feed.hotRange }, set: { feed.setHotRange($0) })) {
                        ForEach(HotRange.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("按回复、浏览和活跃时间综合排名")
                } else {
                    Picker("排序", selection: Binding(get: { feed.sort }, set: { feed.setSort($0) })) {
                        Text("回复").tag(FeedSort.reply)
                        Text("发布").tag(FeedSort.postTime)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("按最后回复或发布时间排序")
                }
                Spacer()
                if feed.isLottery {
                    Picker("状态", selection: $feed.lotteryStatus) {
                        ForEach(LotteryStatus.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("按标题里的已开奖、已结束等字样和帖子是否锁定判断")
                } else {
                    Toggle("藏已出", isOn: $feed.hideSold)
                        .help("隐藏标题里写着已出、已售、已收等的帖子")
                }
                if !feed.isHot {
                    Toggle("只看未读", isOn: $feed.unreadOnly)
                        .help("隐藏读过且没有新回复的帖子（置顶除外，搜索时不生效）")
                }
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .navigationTitle(feed.query.map { "搜索：\($0)" + (feed.searchScope.map { " · \(app.categoryName($0))" } ?? "") }
                         ?? app.categoryName(feed.category))
        .navigationSubtitle(feed.items.isEmpty ? "" : "\(visible.count) 条" + (hidden > 0 ? " · 已隐藏 \(hidden) 条" : ""))
        .toolbar {
            ToolbarItemGroup {
                Button { app.openClipboardLink() } label: { Label("打开链接", systemImage: "link") }
                    .help("打开帖子链接：剪贴板里有就直接打开，没有就粘贴（⌘L）")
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

    @ViewBuilder private func footer(hidden: Int, isEmpty: Bool) -> some View {
        switch feed.phase {
        case .loadingMore:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        case .failed(let message) where !feed.items.isEmpty:
            HStack {
                Text(message).foregroundStyle(.secondary)
                Button("重试") { feed.retry() }
            }
            .frame(maxWidth: .infinity)
        case .idle where (hidden > 0 || feed.isLottery) && feed.hasMore && !isEmpty:
            // 新加载的一页可能全被过滤，最后一行不会再次出现：给个按钮接着翻
            Button(hidden > 0 ? "已隐藏 \(hidden) 条 · 加载更多" : "加载更多") { feed.loadMore() }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func emptyState(isEmpty: Bool, hidden: Int) -> some View {
        if isEmpty, hidden > 0, feed.phase == .idle {
            ContentUnavailableView {
                Label("这一页都被过滤了", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("已隐藏 \(hidden) 条" + (feed.hasBlockRules ? "（含设置里的屏蔽规则）" : ""))
            } actions: {
                if feed.hasMore { Button("加载更多") { feed.loadMore() } }
                // "显示全部"只解除临时开关；屏蔽规则要去设置里改，不提供绕过
                if feed.hideSold || feed.unreadOnly || (feed.isLottery && feed.lotteryStatus != .all) {
                    Button("显示全部") {
                        feed.hideSold = false
                        feed.unreadOnly = false
                        feed.lotteryStatus = .all
                    }
                }
                if feed.hasBlockRules { SettingsLink { Text("调整屏蔽规则") } }
            }
        } else if feed.items.isEmpty {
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
                if feed.isLottery, feed.hasMore {
                    ContentUnavailableView {
                        Label("这一页没有抽奖帖", systemImage: "gift")
                    } actions: {
                        Button("加载更多") { feed.loadMore() }
                    }
                } else if let query = feed.query {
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
    /// 热门榜单的名次
    let rank: Int?
    /// 抽奖已结束
    let ended: Bool
    let newReplies: Int?
    let prefetch: () async -> Void
    let openAuthor: () -> Void
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if let rank { RankBadge(rank: rank) }
                if showCategory { Tag(text: item.categoryName, color: .secondary) }
                if ended { Tag(text: "已结束", color: .secondary) }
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

/// 热门名次：前三名着色
private struct RankBadge: View {
    let rank: Int

    var body: some View {
        let color: Color = switch rank {
        case 1: .red
        case 2: .orange
        case 3: .yellow
        default: .secondary
        }
        Text("\(rank)")
            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(rank <= 3 ? .white : .secondary)
            .frame(minWidth: 18, minHeight: 16)
            .background(RoundedRectangle(cornerRadius: 4).fill(rank <= 3 ? AnyShapeStyle(color.gradient) : AnyShapeStyle(.quaternary)))
            .accessibilityLabel("第 \(rank) 名")
    }
}
