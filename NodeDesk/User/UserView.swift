import AppKit
import SwiftUI

struct UserView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: UserModel

    var body: some View {
        Group {
            if let profile = model.profile {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header(profile)
                        tabBar(profile)
                        rows
                    }
                    .padding(20)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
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

    // MARK: - 头部

    private func header(_ p: UserProfile) -> some View {
        let color = LevelBadge.color(p.rank ?? 0)
        return VStack(alignment: .leading, spacing: 0) {
            // 按等级着色的横幅，头像压在横幅下沿
            LinearGradient(colors: [color.opacity(0.55), color.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(height: 64)
            HStack(alignment: .bottom, spacing: 14) {
                RingAvatar(uid: p.member_id, size: 76)
                    .offset(y: -30)
                    .padding(.bottom, -30)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(p.member_name).font(.title2.bold()).textSelection(.enabled)
                        if let rank = p.rank { LevelBadge(level: rank) }
                        ForEach(p.roles ?? [], id: \.self) { Tag(text: $0.display_text, color: .orange) }
                    }
                    if let joined = p.created_at.flatMap(TimeText.date) {
                        Label("加入于 \(joined.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))",
                              systemImage: "calendar")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 10)
                Spacer()
                if app.user != nil, app.user?.member_id != p.member_id {
                    HStack(spacing: 8) {
                        Button("发私信") { app.openConversation(p.member_id) }
                        if model.isFollowing == true {
                            Button("已关注") { model.toggleFollow() }
                                .help("取消关注")
                        } else {
                            Button { model.toggleFollow() } label: { Label("关注", systemImage: "plus") }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .disabled(model.isTogglingFollow)
                }
            }
            .padding(.horizontal, 18)
            if let bio = p.bio, !bio.isEmpty {
                Text(bio).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(.horizontal, 18).padding(.top, 10)
            }
            Divider().padding(.top, 14)
            HStack(spacing: 0) {
                StatItem(value: (p.coin ?? 0).grouped, label: "鸡腿")
                StatItem(value: (p.stardust ?? 0).grouped, label: "星辰")
                StatItem(value: (p.nPost ?? 0).grouped, label: "帖子")
                StatItem(value: (p.nComment ?? 0).grouped, label: "评论")
                StatItem(value: (p.follows ?? 0).grouped, label: "关注")
                StatItem(value: (p.fans ?? 0).grouped, label: "粉丝")
            }
            .padding(.vertical, 12)
        }
        .card(padding: 0)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func tabBar(_ p: UserProfile) -> some View {
        Picker("", selection: $model.tab) {
            Text("帖子 \((p.nPost ?? 0).grouped)").tag(UserModel.Tab.posts)
            Text("评论 \((p.nComment ?? 0).grouped)").tag(UserModel.Tab.comments)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    // MARK: - 列表

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            switch model.tab {
            case .posts:
                ForEach(model.posts) { post in
                    Button { app.openPost(post.post_id) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text").foregroundStyle(.secondary).frame(width: 16)
                            Text(post.title).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight()
                    .onAppear { if post.id == model.posts.last?.id { model.loadMore() } }
                }
            case .comments:
                ForEach(model.comments) { c in
                    Button { app.openPost(c.post_id, floor: c.floor_id) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(c.text).lineLimit(3).multilineTextAlignment(.leading)
                            Label(c.title, systemImage: "arrowshape.turn.up.left")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight()
                    .onAppear { if c.id == model.comments.last?.id { model.loadMore() } }
                }
            }
            if model.isLoading(model.tab) {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
            } else if model.tab == .posts ? model.posts.isEmpty : model.comments.isEmpty {
                Text("暂无\(model.tab.rawValue)").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(20)
            }
        }
        .card(padding: 6)
    }
}
