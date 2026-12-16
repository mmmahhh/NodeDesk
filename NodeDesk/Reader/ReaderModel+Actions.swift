import Foundation

struct VoteKey: Hashable, Sendable {
    let commentId: Int
    let kind: VoteKind
}

/// 写成功后的计数（站点没返回就沿用页面计数 + 1）和写序号
struct VoteMark: Equatable, Sendable {
    /// 站点返回的计数；没返回就是写成功时页面计数 + 1
    let count: Int
    let seq: Int
}

struct CollectMark: Equatable, Sendable {
    let collected: Bool
    let count: Int
    let seq: Int
}

/// 用户点击时固定下来的操作意图；执行前后都要和当前阅读状态核对
struct VoteIntent: Equatable, Sendable {
    let postId: Int
    let commentId: Int
    let floor: Int
    let kind: VoteKind
    let serial: Int
}

struct LikeConfirm: Equatable, Sendable, Identifiable {
    let intent: VoteIntent
    /// 今日剩余免费次数；查询失败为 nil
    let freeRemaining: Int?
    var id: Int { intent.commentId }

    var message: String {
        guard let freeRemaining else { return "投喂会消耗你的鸡腿（今日免费额度查询失败）。" }
        if freeRemaining > 0 {
            return "今天还有 \(freeRemaining) 次免费投喂。额度以站点为准，用完后会消耗你的鸡腿。"
        }
        return "今天的免费额度已用完，投喂会消耗你的鸡腿。"
    }
}

extension ReaderModel {
    // MARK: - 派生

    var isCollected: Bool { collectOverlay?.collected ?? info?.collected ?? false }
    var collectionCount: Int { collectOverlay?.count ?? info?.collectionCount ?? 0 }

    func applyOverlay(_ c: Comment) -> Comment {
        var c = c
        if let mark = voteOverlay[VoteKey(commentId: c.commentId, kind: .upvote)] {
            c.upvoted = true
            c.upvotes = mark.count
        }
        if let mark = voteOverlay[VoteKey(commentId: c.commentId, kind: .like)] {
            c.liked = true
            c.likes = mark.count
        }
        return c
    }

    // MARK: - 操作

    /// 点赞：不确认，直接发
    func upvote(floor: Int) {
        guard let intent = intent(.upvote, floor: floor) else { return }
        perform(intent)
    }

    /// 投喂：先查免费额度（不走缓存），再交给界面确认。同一时间只允许一个投喂。
    func requestLike(floor: Int) {
        guard !isLiking, let intent = intent(.like, floor: floor) else { return }
        isLiking = true
        spawnAction {
            let quota = try? await self.source.freeLikeQuota()
            guard self.isValid(intent) else { return }
            self.likeConfirm = LikeConfirm(intent: intent, freeRemaining: quota?.remaining)
        }
    }

    func confirmLike() {
        guard let confirm = likeConfirm else { return }
        likeConfirm = nil
        guard isValid(confirm.intent) else { isLiking = false; return }
        perform(confirm.intent)
    }

    func cancelLike() {
        likeConfirm = nil
        isLiking = false
    }

    func toggleCollected() {
        guard !isCollecting, let postId else { return }
        let serial = openSerial
        let was = isCollected
        let before = collectionCount
        isCollecting = true
        spawnAction {
            defer { if serial == self.openSerial { self.isCollecting = false } }
            do {
                let collected = try await self.source.setCollected(!was, postId: postId)
                guard serial == self.openSerial, postId == self.postId else { return }
                self.writeSeq += 1
                let count = collected == was ? before : max(before + (collected ? 1 : -1), 0)
                self.collectOverlay = CollectMark(collected: collected, count: count, seq: self.writeSeq)
            } catch {
                guard serial == self.openSerial else { return }
                self.report(error)
            }
        }
    }

    // MARK: - 内部

    func resetActions() {
        actionTasks.values.forEach { $0.cancel() }
        actionTasks = [:]
        openSerial += 1
        voteOverlay = [:]
        collectOverlay = nil
        infoSeq = 0
        pendingVotes = []
        isLiking = false
        isCollecting = false
        likeConfirm = nil
        actionError = nil
        pollTasks.values.forEach { $0.cancel() }
        pollTasks = [:]
        polls = [:]
        pollReads = [:]
        // 投票请求还在路上就离开：可能已经投上，记成结果不明（换号 / 退出时调用方随后清掉）
        if let id = pollVoting { pollUnknown.insert(id) }
        pollVoteTask?.cancel()
        pollVoteTask = nil
        pollVoting = nil
        pollVoteMessage = [:]
        pollChecking = []
        cancelBadgeLoads()
    }

    /// 读取在写成功之后才发出（readSeq ≥ 条目序号）→ 读取结果已包含这次写，覆盖层可以撤掉
    func dropOverlay(coveredBy page: PostPage, readSeq: Int) {
        let ids = Set(page.comments.map(\.commentId))
        let covered = voteOverlay.filter { ids.contains($0.key.commentId) && $0.value.seq <= readSeq }
        if !covered.isEmpty { voteOverlay = voteOverlay.filter { covered[$0.key] == nil } }
        // 收藏状态是帖子级的，每页读取都带一份：写之后发出的读取撤销覆盖层，
        // 比已采用的更旧的读取由 loadPage 的 infoSeq 水位挡住，不会回滚。
        if let mark = collectOverlay, mark.seq <= readSeq { collectOverlay = nil }
    }

    private func intent(_ kind: VoteKind, floor: Int) -> VoteIntent? {
        guard let postId, let c = comments.first(where: { $0.floor == floor }), !c.blocked else { return nil }
        let key = VoteKey(commentId: c.commentId, kind: kind)
        let done = kind == .upvote ? c.upvoted : c.liked
        guard !done, !pendingVotes.contains(key) else { return nil }
        return VoteIntent(postId: postId, commentId: c.commentId, floor: floor, kind: kind, serial: openSerial)
    }

    func isValid(_ intent: VoteIntent) -> Bool {
        intent.serial == openSerial && intent.postId == postId
    }

    private func perform(_ intent: VoteIntent) {
        let key = VoteKey(commentId: intent.commentId, kind: intent.kind)
        pendingVotes.insert(key)
        spawnAction {
            defer {
                if intent.serial == self.openSerial {
                    self.pendingVotes.remove(key)
                    if intent.kind == .like { self.isLiking = false }
                }
            }
            // 确认之后、发出之前最后核对一次（真正发出前 SiteBridge 还会检查任务是否已取消）
            guard self.isValid(intent) else { return }
            do {
                let current = try await self.source.vote(intent.kind, commentId: intent.commentId, postId: intent.postId)
                guard self.isValid(intent) else { return }
                let page = self.loadedPages.values.lazy.flatMap { $0 }.first { $0.commentId == intent.commentId }
                // 页面已显示投过（并行刷新先回来了）就沿用页面计数，否则 +1
                let shown = (intent.kind == .upvote ? page?.upvotes : page?.likes) ?? 0
                let already = (intent.kind == .upvote ? page?.upvoted : page?.liked) ?? false
                let fallback = already ? shown : shown + 1
                self.writeSeq += 1
                self.voteOverlay[key] = VoteMark(count: current ?? fallback, seq: self.writeSeq)
            } catch {
                guard self.isValid(intent) else { return }
                self.report(error)
            }
        }
    }

    private func report(_ error: Error) {
        let e = SiteError.from(error)
        if !e.isSilent { actionError = e.localizedDescription }
    }

    private func spawnAction(_ body: @escaping @MainActor () async -> Void) {
        let id = UUID()
        actionTasks[id] = Task {
            await body()
            self.actionTasks[id] = nil
        }
    }
}
