import Foundation

@MainActor
protocol PostSource: AnyObject {
    func post(id: Int, page: Int, force: Bool) async throws -> PostPage
    func reply(postId: Int, content: String) async throws
    func vote(_ kind: VoteKind, commentId: Int, postId: Int) async throws -> Int?
    func freeLikeQuota() async throws -> FreeLikeQuota
    func setCollected(_ collected: Bool, postId: Int) async throws -> Bool
    func pollInfo(id: Int) async throws -> PollInfo
    func votePoll(itemIds: [Int]) async throws
    func userBadge(uid: Int) async throws -> UserBadge
}

extension SiteClient: PostSource {}

/// 阅读区：分页、定位楼层、末页跳转、回复后刷新（Task 13，R2/R10/R11）。
@MainActor
final class ReaderModel: ObservableObject {
    enum Phase: Equatable {
        case empty, loading, ready
        case failed(String)
    }

    @Published private(set) var postId: Int?
    @Published private(set) var info: PostPage?
    /// 帖子第一次加载成功（记最近阅读）
    var onOpened: ((PostPage) -> Void)?
    @Published private(set) var loadedPages: [Int: [Comment]] = [:]
    @Published private(set) var loadingPages: Set<Int> = []
    @Published private(set) var phase: Phase = .empty
    @Published private(set) var pageError: String?
    @Published var opOnly = false
    /// 界面据此滚动；serial 变化即触发一次
    @Published private(set) var scrollTarget: ScrollRequest?
    /// 回复草稿，按帖子存在内存里
    @Published var drafts: [Int: String] = [:]
    /// 草稿被清空（发送成功 / 退出登录）时变化；图片上传写回前核对它
    private var draftEpochs: [Int: Int] = [:]
    private var draftGeneration = 0
    func draftEpoch(_ postId: Int) -> String { "\(draftGeneration).\(draftEpochs[postId] ?? 0)" }

    private(set) var perPage: Int?
    private(set) var pageCount = 1
    private var pageVersion: [Int: Int] = [:]
    private var loadToken = 0
    /// 在途的加载任务：换帖子、关闭、换代次时取消，取消经缓存传到底层 fetch，不占着并发许可
    private var loadTasks: [UUID: Task<Void, Never>] = [:]
    private var scrollSerial = 0
    let source: PostSource

    // MARK: 点赞 / 投喂 / 收藏（ReaderModel+Actions.swift）

    /// 每次 open / close 加一：写操作的意图绑定它，A→B→A 也会失效
    @Published var openSerial = 0
    /// 写成功计数；覆盖层条目和页面读取都记它，用来判断读取是否包含了写的结果
    var writeSeq = 0
    /// 当前 info 里收藏状态所来自读取的序号：更旧的读取晚到时不能覆盖收藏字段
    var infoSeq = 0
    /// 写成功后的状态，盖在页面数据上，避免写之前发出的读取晚到后把状态覆盖回去
    @Published var voteOverlay: [VoteKey: VoteMark] = [:]
    @Published var collectOverlay: CollectMark?
    @Published var pendingVotes: Set<VoteKey> = []
    @Published var isLiking = false
    @Published var isCollecting = false
    /// 等用户确认的投喂（带免费额度）
    @Published var likeConfirm: LikeConfirm?
    @Published var actionError: String?
    /// 写操作任务：open / close 时取消（refresh 不取消）
    var actionTasks: [UUID: Task<Void, Never>] = [:]

    // MARK: 帖子里的投票（ReaderModel+Polls.swift）

    @Published var polls: [Int: PollState] = [:]
    /// 每个投票只认最后一次发出的读取
    var pollReads: [Int: Int] = [:]
    var pollReadSeq = 0
    /// 每个投票在途的读取：重读时取消旧的，不占着站点的并发许可
    var pollTasks: [Int: Task<Void, Never>] = [:]
    /// 正在提交的投票（同一时间只投一个）和提交结果提示
    @Published var pollVoting: Int?
    @Published var pollVoteMessage: [Int: String] = [:]
    /// 投完（或结果不明）正在重读核实的投票：重读结果回来之前不能再投
    @Published var pollChecking: Set<Int> = []
    /// 提交后结果不明的投票：换帖再回来也记着（重读可能比站点落库早），只在换号 / 退出时清
    @Published var pollUnknown: Set<Int> = []

    // MARK: 楼层徽标（ReaderModel+Badges.swift）

    @Published var userBadges: [Int: UserBadge] = [:]
    /// 已请求过（含失败）的用户；失败的在 badgeFailed，刷新时重试
    var badgeTried: Set<Int> = []
    var badgeFailed: Set<Int> = []
    /// 在途批次：key → (任务, 还没取到的 uid)；换帖时同步放回这些 uid
    var badgeBatches: [Int: (task: Task<Void, Never>, uids: [Int])] = [:]
    var badgeBatchSerial = 0
    /// 最后一个批次（含已取消的）：新批次等它结束，保证同一时刻只有 1 个资料请求
    var badgeTail: Task<Void, Never>?
    /// 限流 / 验证后暂停到这个时间（刷新时清掉）
    var badgePausedUntil: Date?
    /// 退出 / 换号时加一，晚到的结果作废
    var badgeEpoch = 0
    var pollVoteTask: Task<Void, Never>?

    init(source: PostSource) {
        self.source = source
    }

    // MARK: - 派生

    /// 评论按页码升序拼接，同一 commentId 只保留第一次出现
    var comments: [Comment] {
        var seen = Set<Int>()
        return loadedPages.keys.sorted().flatMap { loadedPages[$0]! }
            .filter { seen.insert($0.commentId).inserted }
            .map(applyOverlay)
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
        cancelLoads()
        resetActions()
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
        scrollTarget = nil
        phase = .loading
        // 每页条数因帖子而异：只给楼层时先读第 1 页拿到 perPage，再算楼层所在页
        let target = page ?? 1
        spawn {
            await self.loadPage(target, force: false, token: token)
            guard token == self.loadToken, self.phase == .ready else { return }
            if let floor, page == nil, let perPage = self.perPage {
                let real = Self.page(ofFloor: floor, perPage: perPage)
                if real != target, real <= self.pageCount {
                    await self.loadPage(real, force: false, token: token)
                }
            }
            guard token == self.loadToken else { return }
            if let floor { self.scroll(to: floor) }
        }
    }

    func close() {
        cancelLoads()
        resetActions()
        loadToken += 1
        postId = nil
        info = nil
        loadedPages = [:]
        loadingPages = []
        scrollTarget = nil
        phase = .empty
        pageError = nil
    }

    /// 退出登录：清空帖子和草稿
    func reset() {
        close()
        pollUnknown = []
        clearBadges()
        drafts = [:]
        draftGeneration += 1
    }

    func load(page: Int) {
        let token = loadToken
        spawn { await self.loadPage(page, force: false, token: token) }
    }

    func loadNextPage() {
        if let next = nextPage { load(page: next) }
    }

    func jumpToLastPage() {
        let token = loadToken
        let last = pageCount
        spawn {
            await self.loadPage(last, force: false, token: token)
            if token == self.loadToken, let floor = self.loadedPages[last]?.last?.floor { self.scroll(to: floor) }
        }
    }

    /// 强制重新加载已加载和加载中的页。换代次（R10），旧请求晚到一律丢弃
    func refresh() {
        let pages = Set(loadedPages.keys).union(loadingPages).sorted()
        let token = newGeneration()
        reloadPolls()
        retryFailedBadges()
        spawn {
            for page in pages.isEmpty ? [1] : pages {
                await self.loadPage(page, force: true, token: token)
            }
        }
    }

    /// R11：回复成功后强制拉末页；页数变多就再拉新末页，并滚到最后一层
    func reply(_ content: String) async throws {
        guard let postId else { return }
        let before = loadToken
        try await source.reply(postId: postId, content: content)
        // 发送期间又输入了新内容就保留
        if drafts[postId] == content {
            drafts[postId] = nil
            draftEpochs[postId, default: 0] += 1
        }
        // 发送期间切换了帖子：后续刷新不碰别的帖子
        guard before == loadToken, postId == self.postId else { return }
        let token = newGeneration()
        let lastKnown = pageCount
        // 登记为可取消的加载：切帖时不占着并发许可
        await spawn {
            await self.loadPage(lastKnown, force: true, token: token)
            if token == self.loadToken, self.pageCount > lastKnown {
                await self.loadPage(self.pageCount, force: true, token: token)
            }
            if token == self.loadToken, let floor = self.loadedPages[self.pageCount]?.last?.floor ?? self.comments.last?.floor {
                self.scroll(to: floor)
            }
        }.value
    }

    func scroll(to floor: Int) {
        scrollSerial += 1
        scrollTarget = ScrollRequest(floor: floor, serial: scrollSerial)
    }

    // MARK: -

    @discardableResult
    private func spawn(_ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task {
            await body()
            self.loadTasks[id] = nil
        }
        loadTasks[id] = task
        return task
    }

    private func cancelLoads() {
        loadTasks.values.forEach { $0.cancel() }
        loadTasks = [:]
    }

    /// 同一帖子内换代次：在途的旧请求结果全部作废
    private func newGeneration() -> Int {
        cancelLoads()
        loadToken += 1
        loadingPages = []
        return loadToken
    }

    private func loadPage(_ page: Int, force: Bool, token: Int) async {
        guard let postId, token == loadToken, page >= 1 else { return }
        let version = (pageVersion[page] ?? 0) + 1
        pageVersion[page] = version
        loadingPages.insert(page)
        pageError = nil
        defer {
            if token == loadToken, pageVersion[page] == version { loadingPages.remove(page) }
        }
        let readSeq = writeSeq
        do {
            let result = try await source.post(id: postId, page: page, force: force)
            guard token == loadToken, pageVersion[page] == version else { return }
            dropOverlay(coveredBy: result, readSeq: readSeq)
            let isFirstLoad = info == nil
            if readSeq >= infoSeq {
                infoSeq = readSeq
                info = result
            } else {
                var merged = result
                merged.collected = info?.collected ?? result.collected
                merged.collectionCount = info?.collectionCount ?? result.collectionCount
                info = merged
            }
            if isFirstLoad { onOpened?(result) }
            perPage = result.perPage
            pageCount = max(result.pageCount, 1)
            // 超出范围时站点可能返回别的页：按实际页码存
            loadedPages[result.page >= 1 ? result.page : page] = result.comments
            phase = .ready
            loadPolls(in: result.comments)
            loadBadges(in: result.comments)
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
        let now = Date()
        let floors = comments.map { c in
            ReaderFloor(floor: c.floor, page: pageOf[c.commentId] ?? 1, uid: c.poster.uid, name: c.poster.name,
                        avatarPath: c.poster.avatar, isOp: c.poster.uid == info.op.uid, timeText: TimeText.relative(iso: c.createdISO, fallback: c.createdText),
                        html: c.blocked ? "<p><em>该评论已被屏蔽</em></p>" : c.html,
                        upvotes: c.upvotes, likes: c.likes, upvoted: c.upvoted, liked: c.liked,
                        upvotePending: pendingVotes.contains(VoteKey(commentId: c.commentId, kind: .upvote)),
                        likePending: pendingVotes.contains(VoteKey(commentId: c.commentId, kind: .like))
                            || likeConfirm?.intent.commentId == c.commentId,
                        canVote: !c.blocked,
                        rank: userBadges[c.poster.uid]?.rank,
                        joinDays: userBadges[c.poster.uid]?.joinDays(now: now))
        }
        return ReaderDocument(postId: info.postId, title: info.title, categoryName: info.categoryWord ?? info.category ?? "",
                              opUid: info.op.uid, floors: floors)
    }
}
