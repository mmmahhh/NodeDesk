import AppKit
import SwiftUI

struct ReaderView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var reader: ReaderModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var composerInsert: ComposerInsert?
    @State private var votingPoll: PollSheetItem?

    struct PollSheetItem: Identifiable { let id: Int; let serial: Int }
    @State private var rulingUser: RulingLookupModel?

    var body: some View {
        Group {
            switch reader.phase {
            case .empty:
                ContentUnavailableView("选择一个帖子", systemImage: "doc.text")
            case .loading:
                ProgressView()
            case .failed(let message):
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("重试") { if let id = reader.postId { reader.open(postId: id) } }
                }
            case .ready:
                content
            }
        }
        .navigationTitle(reader.info?.title ?? "")
        .toolbar { toolbar }
        .alert("投喂鸡腿", isPresented: Binding(get: { reader.likeConfirm != nil }, set: { if !$0 { reader.cancelLike() } }),
               presenting: reader.likeConfirm) { _ in
            Button("投喂") { reader.confirmLike() }
            Button("取消", role: .cancel) { reader.cancelLike() }
        } message: { confirm in
            Text(confirm.message)
        }
        .sheet(item: $rulingUser) { model in
            RulingLookupSheet(app: app, model: model) { rulingUser = nil }
        }
        .sheet(item: $votingPoll) { item in
            PollVoteSheet(reader: reader, id: item.id, serial: item.serial) { votingPoll = nil }
        }
        .alert("操作失败", isPresented: Binding(get: { reader.actionError != nil }, set: { if !$0 { reader.actionError = nil } }),
               presenting: reader.actionError) { _ in
            Button("好") { reader.actionError = nil }
        } message: { Text($0) }
    }

    private var htmlOptions: ReaderHTML.Options {
        let filter = app.feed.contentFilter
        return ReaderHTML.Options(textSize: app.prefs.textSize, foldLongCode: app.prefs.foldLongCode,
                                  isBlocked: { filter.isBlocked(user: $0) }, polls: reader.polls)
    }

    @ViewBuilder private var content: some View {
        if let postId = reader.postId, let doc = reader.document() {
            VStack(spacing: 0) {
                if let gap = reader.gaps.first {
                    banner("第 \(gap.lowerBound)\(gap.count > 1 ? "–\(gap.upperBound)" : "") 页未加载", action: "加载") {
                        reader.load(page: gap.lowerBound)
                    }
                }
                ReaderWebView(postId: postId,
                              html: ReaderHTML.document(doc, dark: colorScheme == .dark, opOnly: reader.opOnly, options: htmlOptions),
                              floors: Set(doc.floors.map(\.floor)),
                              scrollTarget: reader.scrollTarget,
                              onAction: { handle($0, doc: doc) })
                if showsPager { pager }
                Divider()
                ComposerView(app: app, reader: reader, postId: postId, insert: $composerInsert)
            }
        }
    }

    /// 只有一页且全部加载完、没出错时不占地方
    private var showsPager: Bool {
        reader.pageCount > 1 || reader.pageError != nil || !reader.loadingPages.isEmpty
    }

    private var pager: some View {
        HStack(spacing: 12) {
            let loaded = reader.loadedPages.count
            Text("已加载 \(loaded)/\(reader.pageCount) 页").foregroundStyle(.secondary)
            if let error = reader.pageError {
                Text(error).foregroundStyle(.red).lineLimit(1)
            }
            Spacer()
            if !reader.loadingPages.isEmpty { ProgressView().controlSize(.small) }
            if let next = reader.nextPage {
                Button("加载第 \(next) 页") { reader.loadNextPage() }
                    .disabled(reader.loadingPages.contains(next))
            }
            if reader.loadedPages[reader.pageCount] == nil {
                Button("直达末页") { reader.jumpToLastPage() }
                    .disabled(reader.loadingPages.contains(reader.pageCount))
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func banner(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(text).foregroundStyle(.secondary)
            Button(action, action: perform)
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // 导航（关闭、上一篇、下一篇）和帖子操作分成两组
        ToolbarItemGroup(placement: .navigation) {
            Button { app.closeDetail() } label: { Label("关闭", systemImage: "xmark") }
                .keyboardShortcut(.cancelAction)
                .help("关闭（Esc）")
            Button { app.step(-1) } label: { Label("上一篇", systemImage: "chevron.up") }
                .disabled(app.adjacentPost(-1) == nil)
                .help("上一篇（K）")
            Button { app.step(1) } label: { Label("下一篇", systemImage: "chevron.down") }
                .disabled(app.adjacentPost(1) == nil)
                .help("下一篇（J）")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $reader.opOnly) { Label("只看楼主", systemImage: "person") }
                .help("只看楼主")
            Button { reader.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .help("刷新")
            Button {
                guard app.user != nil else { app.showLogin = true; return }
                reader.toggleCollected()
            } label: {
                Label(reader.isCollected ? "取消收藏" : "收藏", systemImage: reader.isCollected ? "star.fill" : "star")
            }
            .disabled(reader.isCollecting || reader.info == nil)
            .help(reader.isCollected ? "取消收藏（\(reader.collectionCount) 人收藏）" : "收藏（\(reader.collectionCount) 人收藏）")
            Button {
                if let id = reader.postId, let url = URL(string: "https://www.nodeseek.com/post-\(id)-1") {
                    NSWorkspace.shared.open(url)
                }
            } label: { Label("在浏览器打开", systemImage: "safari") }
                .help("在浏览器打开")
        }
    }

    private func handle(_ action: ReaderAction, doc: ReaderDocument) {
        switch action {
        case .quote(let floor):
            guard let f = doc.floors.first(where: { $0.floor == floor }) else { return }
            let snippet = reader.comments.first { $0.floor == floor }.map { ComposerInsert.snippet($0.markdown) } ?? ""
            composerInsert = .quote(name: f.name, floor: floor, postId: doc.postId, page: f.page, snippet: snippet)
        case .reply(let floor):
            guard let f = doc.floors.first(where: { $0.floor == floor }) else { return }
            composerInsert = .reply(name: f.name, floor: floor)
        case .upvote(let floor):
            guard app.user != nil else { app.showLogin = true; return }
            reader.upvote(floor: floor)
        case .like(let floor):
            guard app.user != nil else { app.showLogin = true; return }
            reader.requestLike(floor: floor)
        case .user(let floor):
            if let f = doc.floors.first(where: { $0.floor == floor }) { app.openUser(f.uid) }
        case .openPost(let id, let page, let floor):
            app.openPost(id, floor: floor, page: floor == nil ? page : nil)
        case .webPoll(let floor):
            guard let f = doc.floors.first(where: { $0.floor == floor }),
                  let url = URL(string: "https://www.nodeseek.com/post-\(doc.postId)-\(f.page)#\(floor)") else { return }
            NSWorkspace.shared.open(url)
        case .ruling(let floor):
            guard let f = doc.floors.first(where: { $0.floor == floor }), f.uid > 0 else { return }
            let model = RulingLookupModel(uid: f.uid, name: f.name, service: app.rulingIndex)
            rulingUser = model
            model.load()
        case .pollVote(_, let id):
            guard app.user != nil else { app.showLogin = true; return }
            guard reader.canVote(id) != nil else { return }
            votingPoll = PollSheetItem(id: id, serial: reader.openSerial)
        case .external(let url):
            NSWorkspace.shared.open(url)
        }
    }
}
