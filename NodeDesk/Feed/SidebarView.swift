import AppKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var app: AppModel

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
            Menu {
                Picker("外观", selection: $app.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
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
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
        .task(id: uid) { image = await AvatarCache.shared.image(uid: uid) }
    }
}

@MainActor
final class AvatarCache {
    static let shared = AvatarCache()
    private let cache = NSCache<NSNumber, NSImage>()
    private var inflight: [Int: Task<NSImage?, Never>] = [:]

    func image(uid: Int) async -> NSImage? {
        guard uid > 0 else { return nil }
        if let hit = cache.object(forKey: uid as NSNumber) { return hit }
        if let task = inflight[uid] { return await task.value }
        let task = Task<NSImage?, Never> {
            guard let url = URL(string: "https://www.nodeseek.com/avatar/\(uid).png"),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return NSImage(data: data)
        }
        inflight[uid] = task
        let image = await task.value
        inflight[uid] = nil
        if let image { cache.setObject(image, forKey: uid as NSNumber) }
        return image
    }
}
