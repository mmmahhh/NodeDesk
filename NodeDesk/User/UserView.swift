import AppKit
import SwiftUI

struct UserView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: UserModel

    var body: some View {
        Group {
            if let profile = model.profile {
                List {
                    Section { header(profile) }
                    Section {
                        Picker("", selection: $model.tab) {
                            ForEach(UserModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        rows
                    }
                }
            } else if model.isLoading {
                ProgressView()
            } else if let error = model.error {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("重试") { if let uid = model.uid { model.open(uid: uid) } }
                }
            } else {
                ContentUnavailableView("没有用户", systemImage: "person")
            }
        }
        .navigationTitle(model.profile?.member_name ?? "")
        .toolbar {
            ToolbarItemGroup {
                Button { app.closeDetail() } label: { Label("关闭", systemImage: "xmark") }
                    .keyboardShortcut(.cancelAction)
                Button {
                    if let uid = model.uid, let url = URL(string: "https://www.nodeseek.com/space/\(uid)") {
                        NSWorkspace.shared.open(url)
                    }
                } label: { Label("在浏览器打开", systemImage: "safari") }
            }
        }
        .alert("操作失败", isPresented: Binding(get: { model.profile != nil && model.error != nil },
                                            set: { if !$0 { model.dismissError() } })) {
            Button("好") { model.dismissError() }
        } message: { Text(model.error ?? "") }
    }

    private func header(_ p: UserProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Avatar(uid: p.member_id, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(p.member_name).font(.title2.bold())
                        if let rank = p.rank { Tag(text: "Lv\(rank)", color: .accentColor) }
                        ForEach(p.roles ?? [], id: \.self) { Tag(text: $0.display_text, color: .orange) }
                    }
                    if let bio = p.bio, !bio.isEmpty { Text(bio).foregroundStyle(.secondary) }
                    HStack(spacing: 14) {
                        if let coin = p.coin { Label("鸡腿 \(coin)", systemImage: "fork.knife") }
                        if let stardust = p.stardust { Label("星辰 \(stardust)", systemImage: "sparkles") }
                        if let joined = p.created_at.flatMap(TimeText.date) {
                            Text("加入于 \(joined.formatted(date: .numeric, time: .omitted))")
                        }
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        Text("帖子 \(p.nPost ?? 0)")
                        Text("评论 \(p.nComment ?? 0)")
                        Text("关注 \(p.follows ?? 0)")
                        Text("粉丝 \(p.fans ?? 0)")
                    }
                    .font(.callout)
                }
                Spacer()
            }
            if app.user != nil, app.user?.member_id != p.member_id {
                HStack {
                    Button(model.isFollowing == true ? "取消关注" : "关注") { model.toggleFollow() }
                        .disabled(model.isTogglingFollow)
                    Button("发私信") { app.openConversation(p.member_id) }
                }
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var rows: some View {
        switch model.tab {
        case .posts:
            ForEach(model.posts) { post in
                Button { app.openPost(post.post_id) } label: {
                    Text(post.title).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onAppear { if post.id == model.posts.last?.id { model.loadMore() } }
            }
        case .comments:
            ForEach(model.comments) { c in
                Button { app.openPost(c.post_id, floor: c.floor_id) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.text).lineLimit(3)
                        Text(c.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onAppear { if c.id == model.comments.last?.id { model.loadMore() } }
            }
        }
        if model.isLoading(model.tab) {
            ProgressView().frame(maxWidth: .infinity)
        } else if model.tab == .posts ? model.posts.isEmpty : model.comments.isEmpty {
            Text("暂无\(model.tab.rawValue)").foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
    }
}
