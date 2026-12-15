import Foundation

@MainActor
protocol PostSource: AnyObject {
    func post(id: Int, page: Int, force: Bool) async throws -> PostPage
    func reply(postId: Int, content: String) async throws
}

extension SiteClient: PostSource {}

/// 阅读区：分页、定位楼层、末页跳转、回复后刷新（Task 13，R2/R10/R11）。
@MainActor
final class ReaderModel: ObservableObject {
    enum Phase: Equatable {
        case empty, loading, ready
        case failed(String)
    }

    /// 站点默认每页 10 条；读到第一页后以页面为准
    static let defaultPerPage = 10

    @Published private(set) var postId: Int?
    @Published private(set) var info: PostPage?
    @Published private(set) var loadedPages: [Int: [Comment]] = [:]
    @Published private(set) var loadingPages: Set<Int> = []
    @Published private(set) var phase: Phase = .empty
    @Published private(set) var pageError: String?
    @Published var opOnly = false
    /// 界面据此滚动；serial 变化即触发一次
    @Published private(set) var scrollTarget: ScrollRequest?
    /// 回复草稿，按帖子存在内存里
    @Published var drafts: [Int: String] = [:]

    private(set) var perPage: Int?
    private(set) var pageCount = 1
    private var lastPerPage = ReaderModel.defaultPerPage
    private var pageVersion: [Int: Int] = [:]
    private var loadToken = 0
    private var scrollSerial = 0
    private let source: PostSource

    init(source: PostSource) {
        self.source = source
    }

    // MARK: - 派生

    /// 评论按页码升序拼接，同一 commentId 只保留第一次出现
    var comments: [Comment] {
        var seen = Set<Int>()
        return loadedPages.keys.sorted().flatMap { loadedPages[$0]! }.filter { seen.insert($0.commentId).inserted }
    }

    var maxLoadedPage: Int? { loadedPages.keys.max() }

    var nextPage: Int? {
        guard let last = maxLoadedPage, last < pageCount else { return nil }
        return last + 1
    }

    /// 已加载的最大页之前没加载的页段
    var gaps: [ClosedRange<Int>] {
        guard let last = maxLoadedPage else { return [] }
        var result: [ClosedRange<Int>] = []
        var start: Int?
        for p in 1...last {
            if loadedPages[p] == nil {
                if start == nil { start = p }
            } else if let s = start {
                result.append(s...(p - 1))
                start = nil
            }
        }
        return result
    }

    static func page(ofFloor floor: Int, perPage: Int) -> Int {
        max(floor - 1, 0) / max(perPage, 1) + 1
    }

    // MARK: - 操作

    func open(postId: Int, floor: Int? = nil, page: Int? = nil) {
        loadToken += 1
        let token = loadToken
        self.postId = postId
        info = nil
        loadedPages = [:]
        loadingPages = []
        pageVersion = [:]
        pageError = nil
        perPage = nil
        pageCount = 1
        opOnly = false
        phase = .loading
        let target = page ?? floor.map { Self.page(ofFloor: $0, perPage: lastPerPage) } ?? 1
        Task {
            await self.loadPage(target, force: false, token: token)
            guard token == self.loadToken, self.phase == .ready else { return }
            // 每页条数和预估不同时，补加载楼层真正所在的页
            if let floor, page == nil, let perPage = self.perPage {
                let real = Self.page(ofFloor: floor, perPage: perPage)
                if real != target, real <= self.pageCount {
                    await self.loadPage(real, force: false, token: token)
                }
            }
            if let floor { self.scroll(to: floor) }
        }
    }

    func close() {
        loadToken += 1
        postId = nil
        info = nil
        loadedPages = [:]
        loadingPages = []
        phase = .empty
        pageError = nil
    }

    /// 退出登录：清空帖子和草稿
    func reset() {
        close()
        drafts = [:]
    }

    func load(page: Int) {
        let token = loadToken
        Task { await self.loadPage(page, force: false, token: token) }
    }

    func loadNextPage() {
        if let next = nextPage { load(page: next) }
    }

    func jumpToLastPage() {
        let token = loadToken
        let last = pageCount
        Task {
            await self.loadPage(last, force: false, token: token)
            if token == self.loadToken, let floor = self.loadedPages[last]?.last?.floor { self.scroll(to: floor) }
        }
    }

    /// 强制重新加载所有已加载的页
    func refresh() {
        let token = loadToken
        let pages = loadedPages.keys.sorted()
        Task {
            for page in pages.isEmpty ? [1] : pages {
                await self.loadPage(page, force: true, token: token)
            }
        }
    }

    /// R11：回复成功后强制拉末页；页数变多就再拉新末页，并滚到最后一层
    func reply(_ content: String) async throws {
        guard let postId else { return }
        try await source.reply(postId: postId, content: content)
        drafts[postId] = nil
        let token = loadToken
        let lastKnown = pageCount
        await loadPage(lastKnown, force: true, token: token)
        if token == loadToken, pageCount > lastKnown {
            await loadPage(pageCount, force: true, token: token)
        }
        if token == loadToken, let floor = loadedPages[pageCount]?.last?.floor ?? comments.last?.floor {
            scroll(to: floor)
        }
    }

    func scroll(to floor: Int) {
        scrollSerial += 1
        scrollTarget = ScrollRequest(floor: floor, serial: scrollSerial)
    }

    // MARK: -

    private func loadPage(_ page: Int, force: Bool, token: Int) async {
        guard let postId, token == loadToken, page >= 1 else { return }
        let version = (pageVersion[page] ?? 0) + 1
        pageVersion[page] = version
        loadingPages.insert(page)
        pageError = nil
        defer {
            if token == loadToken, pageVersion[page] == version { loadingPages.remove(page) }
        }
        do {
            let result = try await source.post(id: postId, page: page, force: force)
            guard token == loadToken, pageVersion[page] == version else { return }
            info = result
            perPage = result.perPage
            lastPerPage = result.perPage
            pageCount = max(result.pageCount, 1)
            loadedPages[page] = result.comments
            phase = .ready
        } catch {
            guard token == loadToken, pageVersion[page] == version else { return }
            let e = SiteError.from(error)
            if e.isSilent { return }
            if phase == .loading {
                phase = .failed(e.localizedDescription)
            } else {
                pageError = "第 \(page) 页加载失败：\(e.localizedDescription)"
            }
        }
    }
}

struct ScrollRequest: Equatable {
    let floor: Int
    let serial: Int
}

extension ReaderModel {
    /// 映射成阅读模板的输入
    func document() -> ReaderDocument? {
        guard let info else { return nil }
        let pageOf = Dictionary(loadedPages.flatMap { page, list in list.map { ($0.commentId, page) } }, uniquingKeysWith: min)
        let floors = comments.map { c in
            ReaderFloor(floor: c.floor, page: pageOf[c.commentId] ?? 1, uid: c.poster.uid, name: c.poster.name,
                        avatarPath: c.poster.avatar, isOp: c.poster.uid == info.op.uid, timeText: TimeText.relative(iso: c.createdISO, fallback: c.createdText),
                        html: c.blocked ? "<p><em>该评论已被屏蔽</em></p>" : c.html)
        }
        return ReaderDocument(postId: info.postId, title: info.title, categoryName: info.categoryWord ?? info.category ?? "",
                              opUid: info.op.uid, floors: floors)
    }
}
