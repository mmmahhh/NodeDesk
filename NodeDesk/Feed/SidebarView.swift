import AppKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var app: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var showAccount = false

    var body: some View {
        List(selection: $app.selection) {
            Section("频道") {
                row("全部讨论", icon: "globe").tag(SidebarItem.channel("all"))
                row("精品推荐", icon: "sparkle").tag(SidebarItem.channel("award"))
            }
            Section("版块") {
                ForEach(app.categories) { category in
                    dotRow(category.cn_text, color: Self.color(for: category.key)).tag(SidebarItem.channel(category.key))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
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
            Divider()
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
                    VStack(alignment: .leading, spacing: 1) {
                        Text(user.member_name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(levelLine).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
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

    private var levelLine: String {
        guard let p = app.myProfile else { return " " }
        return [p.rank.map { "Lv\($0)" }, p.coin.map { "\($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: 行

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

    /// 版块：彩色圆点
    private func dotRow(_ title: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9).frame(width: 18)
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

/// 点账户卡片弹出的菜单
private struct AccountMenu: View {
    @ObservedObject var app: AppModel
    let user: CurrentUser
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Avatar(uid: user.member_id, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.member_name).font(.headline)
                    if let p = app.myProfile {
                        HStack(spacing: 10) {
                            if let coin = p.coin { Text("🍗 \(coin)") }
                            if let stardust = p.stardust { Text("✦ \(stardust)") }
                            if let rank = p.rank { Text("Lv\(rank)") }
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            CheckInRow(account: app.account, uid: user.member_id)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            Divider()
            VStack(spacing: 0) {
                item("个人空间", icon: "person") { app.openUser(user.member_id) }
                item("今日进度与等级", icon: "chart.bar") { app.openAccount(.progress) }
                item("鸡腿与星辰账簿", icon: "list.bullet.rectangle") { app.openAccount(.credit) }
                item("关注与粉丝", icon: "person.2") { app.openAccount(.fans) }
            }
            .padding(.vertical, 6)
            Divider()
            VStack(spacing: 0) {
                link("在浏览器中打开个人空间", "https://www.nodeseek.com/space/\(user.member_id)")
                link("账号设置", "https://www.nodeseek.com/setting")
                link("邀请好友", "https://www.nodeseek.com/invite")
                link("官方邮箱 seek.li", "https://seek.li/")
            }
            .padding(.vertical, 6)
            Divider()
            item("退出登录", icon: nil, role: .destructive) { Task { await app.signOut() } }
                .disabled(app.isSigningOut)
                .padding(.vertical, 6)
        }
        .frame(width: 260)
    }

    private func link(_ title: String, _ address: String) -> some View {
        item(title, icon: "arrow.up.right.square") {
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        }
    }

    private func item(_ title: String, icon: String?, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role) {
            dismiss()
            action()
        } label: {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon).frame(width: 18) }
                Text(title)
                Spacer()
            }
            .foregroundStyle(role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 账户菜单里的签到：今天签过就显示已签到；点了不关菜单，结果显示在下面
private struct CheckInRow: View {
    @ObservedObject var account: AccountModel
    let uid: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if account.isCheckedInToday(uid: uid) {
                Label("今日已签到", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                HStack(spacing: 8) {
                    Button("随机签到") { account.checkIn(random: true, uid: uid) }
                        .buttonStyle(.borderedProminent)
                        .help("随机获得鸡腿")
                    Button("固定 +5") { account.checkIn(random: false, uid: uid) }
                        .help("固定获得 5 个鸡腿")
                    if account.isCheckingIn { ProgressView().controlSize(.small) }
                }
                .disabled(account.isCheckingIn)
            }
            if let message = account.checkInMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 侧栏的搜索框：回车搜索当前频道，清空回到频道；在收件箱里搜索会先切回帖子列表。⌘K 聚焦。
private struct SidebarSearchField: View {
    @ObservedObject var app: AppModel
    @ObservedObject var feed: FeedModel
    @State private var text = ""
    @State private var isInvalid = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索帖子", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(submit)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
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
        .onChange(of: text) { _, value in
            // 清空了：回到原频道
            if value.isEmpty, feed.query != nil { feed.search("") }
        }
        .onChange(of: feed.query) { _, query in if query == nil { text = "" } }
        .onChange(of: app.searchFocusToken) { _, _ in focused = true }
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
