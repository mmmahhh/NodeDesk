import SwiftUI

struct SidebarView: View {
    @ObservedObject var app: AppModel

    var body: some View {
        List(selection: $app.selection) {
            Section("频道") {
                Label("全部讨论", systemImage: "bubble.left.and.bubble.right").tag(SidebarItem.channel("all"))
                Label("精品推荐", systemImage: "star").tag(SidebarItem.channel("award"))
            }
            Section("版块") {
                ForEach(app.categories) { category in
                    Label(category.cn_text, systemImage: "number").tag(SidebarItem.channel(category.key))
                }
            }
            if app.user != nil {
                Section("我的") {
                    Label("收件箱", systemImage: "tray")
                        .badge(app.unread.all)
                        .tag(SidebarItem.inbox)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let user = app.user {
                Avatar(uid: user.member_id, size: 24)
                Text(user.member_name).lineLimit(1)
            } else {
                Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(.secondary)
                Text("未登录").foregroundStyle(.secondary)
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
        .background(.bar)
    }
}

/// 站点头像：/avatar/{uid}.png
struct Avatar: View {
    let uid: Int
    var size: CGFloat = 20

    var body: some View {
        AsyncImage(url: URL(string: "https://www.nodeseek.com/avatar/\(uid).png")) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Circle().fill(.quaternary)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
