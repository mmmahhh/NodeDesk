import AppKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var app: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var showAccount = false

    var body: some View {
        // 顶部、底部和列表分开排：用 safeAreaInset 时列表会滚到底栏下面，和按钮叠在一起
        VStack(spacing: 0) {
            header
            List(selection: $app.selection) {
                Section("频道") {
                    channelRow(row("全部讨论", icon: "globe", color: .blue), key: "all")
                    channelRow(row("精品推荐", icon: "star.fill", color: .yellow), key: "award")
                    channelRow(row("热门榜单", icon: "flame.fill", color: .orange), key: FeedModel.hotChannel)
                    channelRow(row("抽奖福利", icon: "gift.fill", color: .pink), key: FeedModel.lotteryChannel)
                    row("社区广场", icon: "person.2.fill", color: .teal).tag(SidebarItem.community)
                }
                Section("版块") {
                    ForEach(app.categories) { category in
                        channelRow(dotRow(category.cn_text, color: Self.color(for: category.key)), key: category.key)
                    }
                }
            }
            .listStyle(.sidebar)
            footer
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
    }

    // MARK: 顶部：发新讨论 + 搜索

    private var header: some View {
        VStack(spacing: 8) {
            Button { openWindow(id: "compose") } label: {
                Label("发新讨论", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .help("发新讨论（⌘N）")
            SidebarSearchField(app: app, feed: app.feed)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    // MARK: 底部：通知 / 主题 / 设置 + 账户卡片

    private var footer: some View {
        VStack(spacing: 8) {
            Divider().padding(.horizontal, -12)
            HStack {
                Button { app.selection = .inbox } label: {
                    Image(systemName: app.selection == .inbox ? "bell.fill" : "bell")
                        .overlay(alignment: .topTrailing) {
                            if app.unread.all > 0 {
                                Text(app.unread.all > 99 ? "99+" : "\(app.unread.all)")
                                    .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 3).background(Capsule().fill(.red))
                                    .offset(x: 8, y: -6)
                            }
                        }
                }
                .help("收件箱")
                .accessibilityLabel("收件箱")
                .disabled(app.user == nil)
                Spacer()
                Button { app.appearance = colorScheme == .dark ? .light : .dark } label: {
                    Image(systemName: colorScheme == .dark ? "sun.max" : "moon")
                }
                .help("切换浅色 / 深色")
                .accessibilityLabel("切换浅色 / 深色")
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .help("设置（⌘,）")
                    .accessibilityLabel("设置")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 22)
            accountCard
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var accountCard: some View {
        if let user = app.user {
            Button { showAccount.toggle() } label: {
                HStack(spacing: 10) {
                    Avatar(uid: user.member_id, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(user.member_name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            if let rank = app.myProfile?.rank { LevelBadge(level: rank, compact: true) }
                        }
                        Text(app.myProfile?.coin.map { "🍗 \($0.grouped)" } ?? " ").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(8)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showAccount, arrowEdge: .trailing) {
                AccountMenu(app: app, user: user) { showAccount = false }
            }
        } else {
            Button { app.showLogin = true } label: {
                Label("登录", systemImage: "person.crop.circle").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
    }

    // MARK: 行

    /// 频道：彩色小方块图标（和账户菜单同一种样式），宽度固定保证文字对齐
    private func row(_ title: String, icon: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            IconTile(systemName: icon, color: color, size: 20).frame(width: 22)
        }
    }

    /// 频道行：再点当前频道时回到频道（搜索中 List 选中项不变，不会触发切换）
    private func channelRow(_ label: some View, key: String) -> some View {
        label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                if app.selection == .channel(key) { app.feed.reselect(category: key) }
            })
            .tag(SidebarItem.channel(key))
    }

    /// 版块：彩色圆点，和频道图标同宽
    private func dotRow(_ title: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            Circle().fill(color.gradient).frame(width: 8, height: 8).frame(width: 22)
        }
    }

    static func color(for key: String) -> Color {
        switch key {
        case "daily": .blue
        case "tech": .indigo
        case "info": .teal
        case "review": .orange
        case "trade": .green
        case "carpool": .purple
        case "promotion": .pink
        case "life": Color(red: 0.52, green: 0.8, blue: 0.09)
        case "dev": Color(red: 0.15, green: 0.39, blue: 0.92)
        case "photo-share": Color(red: 0.98, green: 0.45, blue: 0.09)
        case "expose": .red
        case "inside": Color(white: 0.4)
        case "sandbox": Color(white: 0.6)
        default: .gray
        }
    }
}

/// 侧栏的搜索入口：点击或 ⌘K 打开命令面板；正在搜索时显示搜索词，× 清除（回到原频道）
private struct SidebarSearchField: View {
    @ObservedObject var app: AppModel
    @ObservedObject var feed: FeedModel

    var body: some View {
        HStack(spacing: 6) {
            Button { app.showPalette = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text(feed.query.map { "搜索：\($0)" } ?? "搜索帖子")
                        .foregroundStyle(feed.query == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("搜索帖子、版块、用户或命令（⌘K）")
            if feed.query != nil {
                Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清除搜索")
            } else {
                Text("⌘K").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(.background.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.separator))
    }

    /// 在帖子列表里回到原频道；不在列表里只清搜索词，不在后台加载（回到频道时会重新加载）
    private func clear() {
        if app.isOnFeed { feed.search("") } else { feed.clearSearch() }
    }
}

/// 站点头像：/avatar/{uid}.png。没设头像的用户站点返回的是 SVG，AsyncImage 解不了，所以用 NSImage 解码
struct Avatar: View {
    let uid: Int
    var size: CGFloat = 20
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: uid) { image = await ImageCache.shared.image(uid: uid) }
    }
}

/// 站点图片（头像、表情）的内存缓存。用 NSImage 解码：默认头像是挂在 .png 地址下的 SVG，AsyncImage 解不了。
@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSURL, NSImage>()
    private var inflight: [URL: Task<NSImage?, Never>] = [:]

    func image(uid: Int) async -> NSImage? {
        guard uid > 0, let url = URL(string: "https://www.nodeseek.com/avatar/\(uid).png") else { return nil }
        return await image(url: url)
    }

    func image(url: URL) async -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        if let task = inflight[url] { return await task.value }
        let task = Task<NSImage?, Never> {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return NSImage(data: data)
        }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}
