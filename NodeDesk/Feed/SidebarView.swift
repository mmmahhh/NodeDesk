import AppKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var app: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        List(selection: $app.selection) {
            Section("频道") {
                row("全部讨论", icon: "tray.full").tag(SidebarItem.channel("all"))
                row("精品推荐", icon: "sparkles").tag(SidebarItem.channel("award"))
            }
            Section("版块") {
                ForEach(app.categories) { category in
                    row(category.cn_text, icon: Self.icon(for: category.key)).tag(SidebarItem.channel(category.key))
                }
            }
            if app.user != nil {
                Section("我的") {
                    row("收件箱", icon: "bell")
                        .badge(app.unread.all)
                        .tag(SidebarItem.inbox)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
    }

    /// 单色小图标，和 Linear 风格的侧栏一致
    private func row(_ title: String, icon: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
        }
    }

    static func icon(for key: String) -> String {
        switch key {
        case "daily": "cup.and.saucer"
        case "tech": "cpu"
        case "info": "newspaper"
        case "review": "checkmark.seal"
        case "trade": "arrow.left.arrow.right"
        case "carpool": "person.2"
        case "promotion": "megaphone"
        case "life": "leaf"
        case "dev": "chevron.left.forwardslash.chevron.right"
        case "photo-share": "photo"
        case "expose": "exclamationmark.bubble"
        case "sandbox": "shippingbox"
        default: "number"
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            SidebarSearchField(app: app, feed: app.feed)
            account
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var account: some View {
        HStack(spacing: 8) {
            if let user = app.user {
                Avatar(uid: user.member_id, size: 24)
                Text(user.member_name).lineLimit(1)
            } else {
                Button { app.showLogin = true } label: {
                    Label("登录", systemImage: "person.crop.circle")
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            Button { openWindow(id: "compose") } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless)
                .help("发新帖（⌘N）")
                .accessibilityLabel("发新帖")
            Menu {
                Picker("外观", selection: $app.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                Divider()
                if let user = app.user {
                    Button("我的主页") { app.openUser(user.member_id) }
                }
                SettingsLink { Text("设置…") }
                Divider()
                if app.user == nil {
                    Button("登录…") { app.showLogin = true }
                } else {
                    Button("退出登录") { Task { await app.signOut() } }
                        .disabled(app.isSigningOut)
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

/// 侧栏底部的搜索框：回车搜索当前频道，清空回到频道；在收件箱里搜索会先切回帖子列表
private struct SidebarSearchField: View {
    @ObservedObject var app: AppModel
    @ObservedObject var feed: FeedModel
    @State private var text = ""
    @State private var isInvalid = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索帖子", text: $text)
                .textFieldStyle(.plain)
                .onSubmit(submit)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
        .onChange(of: text) { _, value in
            // 清空了：回到原频道
            if value.isEmpty, feed.query != nil { feed.search("") }
        }
        .onChange(of: feed.query) { _, query in if query == nil { text = "" } }
        .alert("搜索词太长", isPresented: $isInvalid) {
            Button("好") {}
        } message: { Text("最多 \(SiteClient.maxQueryLength) 个字。") }
    }

    private func submit() {
        if case .channel = app.selection {} else { app.selection = .channel(feed.category) }
        isInvalid = !feed.search(text)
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
