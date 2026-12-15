import AppKit
import SwiftUI

/// 社区广场（中间栏）：管理记录 / 合作商家 / 友站 / 找人
struct CommunityView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: CommunityModel

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 8) {
                    Picker("分类", selection: $model.tab) {
                        ForEach(CommunityModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if model.tab == .find { findField }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .navigationTitle("社区广场")
            .navigationSubtitle(model.tab.rawValue)
    }

    @ViewBuilder private var content: some View {
        if let error = model.error {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("重试") { model.load(force: true) }
            }
        } else if model.isLoading && isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch model.tab {
            case .ruling: rulingList
            case .providers: linkGrid(model.providers, empty: "没有合作商家")
            case .friends: linkGrid(model.friends, empty: "没有友站")
            case .find: findResults
            }
        }
    }

    private var isEmpty: Bool {
        switch model.tab {
        case .ruling: model.rulings.isEmpty
        case .providers: model.providers.isEmpty
        case .friends: model.friends.isEmpty
        case .find: model.found?.isEmpty ?? true
        }
    }

    // MARK: 管理记录

    @ViewBuilder private var rulingList: some View {
        if model.rulings.isEmpty {
            ContentUnavailableView {
                Label("暂无管理记录", systemImage: "checkmark.shield")
            } actions: {
                if model.rulingPage > 1 { Button("回到第 1 页") { model.setRulingPage(1) } }
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.rulings) { RulingCard(app: app, record: $0) }
                    pager
                }
                .padding(12)
            }
            .overlay(alignment: .top) { if model.isLoading { ProgressView().controlSize(.small).padding(6) } }
        }
    }

    private var pager: some View {
        HStack {
            Button { model.setRulingPage(model.rulingPage - 1) } label: { Label("上一页", systemImage: "chevron.left") }
                .disabled(model.rulingPage <= 1 || model.isLoading)
            Spacer()
            Text("第 \(model.rulingPage) / \(model.rulingPages) 页")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button { model.setRulingPage(model.rulingPage + 1) } label: {
                Label("下一页", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle())
            }
            .disabled(model.rulingPage >= model.rulingPages || model.isLoading)
        }
        .controlSize(.small)
        .padding(.top, 4)
    }

    // MARK: 合作商家 / 友站

    @ViewBuilder private func linkGrid(_ links: [SiteLink], empty: String) -> some View {
        if links.isEmpty {
            ContentUnavailableView(empty, systemImage: "square.grid.2x2")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    ForEach(links) { link in
                        Button { open(link) } label: { LinkTile(link: link) }
                            .buttonStyle(.plain)
                            .help(link.uid != nil ? "查看 \(link.name) 的主页" : link.href)
                    }
                }
                .padding(12)
            }
        }
    }

    /// 商家点开站内主页；友站用默认浏览器打开，只放行 http / https
    private func open(_ link: SiteLink) {
        if let uid = link.uid {
            app.openUser(uid)
        } else if let url = URL(string: link.href), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 找人

    private var findField: some View {
        HStack(spacing: 6) {
            TextField("输入用户名，回车查找", text: $model.findName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.search() }
            Button("查找") { model.search() }
                .disabled(model.findName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder private var findResults: some View {
        if let found = model.found {
            if found.isEmpty {
                ContentUnavailableView.search(text: model.findName)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(found, id: \.uid) { member in
                            Button { app.openUser(member.uid) } label: { MemberRow(member: member) }
                                .buttonStyle(.plain)
                        }
                    }
                    .card(padding: 4)
                    .padding(12)
                }
            }
        } else {
            ContentUnavailableView("找人", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("按用户名查找站内用户"))
        }
    }
}

struct RulingCard: View {
    let app: AppModel
    let record: RulingRecord
    /// 在弹窗里用：跳转前先关掉弹窗
    var onNavigate: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Avatar(uid: record.targetUid, size: 22)
                Button(record.targetName) { onNavigate(); app.openUser(record.targetUid) }
                    .buttonStyle(.plain).fontWeight(.semibold)
                    .disabled(record.targetUid <= 0)
                Spacer()
                Text("#\(String(record.id))").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            FlowPills(actions: Ruling.actions(record.request, categoryName: app.categoryName))
            HStack(spacing: 6) {
                Text("处理人：").foregroundStyle(.secondary)
                Button(record.adminName) { onNavigate(); app.openUser(record.adminUid) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .disabled(record.adminUid <= 0)
                if let time = record.createdAt {
                    Text("· " + TimeText.relative(time)).foregroundStyle(.tertiary)
                }
                Spacer()
                if record.postId > 0 {
                    Button(record.floor > 0 ? "查看 #\(record.floor) 楼" : "查看帖子") {
                        onNavigate()
                        app.openPost(record.postId, floor: record.floor > 0 ? record.floor : nil)
                    }
                    .buttonStyle(.link)
                }
            }
            .font(.caption)
        }
        .card(padding: 12)
    }
}

/// 操作标签，处罚类标红
private struct FlowPills: View {
    let actions: [String]

    var body: some View {
        // 标签数量少（通常 1～3 个），竖排比自绘流式布局省事
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                let warn = Ruling.isWarning(action)
                Text(action)
                    .font(.callout)
                    .foregroundStyle(warn ? Color.red : Color.primary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill((warn ? Color.red : Color.secondary).opacity(0.12)))
                    .textSelection(.enabled)
            }
        }
    }
}

/// 图片站有防盗链（站外请求一律跳转到警告页），只显示首字母
private struct LinkTile: View {
    let link: SiteLink

    var body: some View {
        VStack(spacing: 6) {
            Text(String(link.name.prefix(1)).uppercased())
                .font(.title2.bold()).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
            Text(link.name).font(.callout).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .card(padding: 10)
        .hoverHighlight()
    }
}

private struct MemberRow: View {
    let member: FanMember

    var body: some View {
        HStack(spacing: 10) {
            Avatar(uid: member.uid, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(member.name).fontWeight(.medium)
                    if let rank = member.rank { LevelBadge(level: rank, compact: true) }
                }
                Text("UID \(String(member.uid))" + (member.coin.map { " · 🍗 \($0.grouped)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
        .hoverHighlight()
    }
}
