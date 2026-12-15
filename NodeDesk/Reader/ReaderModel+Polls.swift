import Foundation

/// 帖子里一个投票的读取状态
enum PollState: Equatable, Sendable {
    case loading
    case loaded(PollInfo)
    case failed(String)
}

extension ReaderModel {
    /// 同站点前端：每页最多处理 5 个（nodedesk.js 已经限过，这里兜底）
    static let maxPollsPerPage = 5

    /// 页面加载成功后：读取这页里新出现的投票
    func loadPolls(in comments: [Comment]) {
        let ids = ReaderHTML.pollIds(in: comments.filter { !$0.blocked }.map(\.html).joined())
        for id in ids.prefix(Self.maxPollsPerPage) where polls[id] == nil {
            readPoll(id)
        }
    }

    /// 刷新：已知投票立刻重读（旧读取作废），保留当前显示，刷新失败时旧卡片还在
    func reloadPolls() {
        for id in polls.keys.sorted() { readPoll(id, showLoading: false) }
    }

    func readPoll(_ id: Int, showLoading: Bool = true) {
        pollReadSeq += 1
        let seq = pollReadSeq
        let serial = openSerial
        pollReads[id] = seq
        if showLoading { polls[id] = .loading }
        pollTasks[id]?.cancel()
        pollTasks[id] = Task {
            let isCurrent = { serial == self.openSerial && self.pollReads[id] == seq }
            defer { if isCurrent() { self.pollTasks[id] = nil } }
            do {
                let info = try await self.source.pollInfo(id: id)
                guard isCurrent() else { return }
                self.polls[id] = .loaded(info)
                self.pollChecking.remove(id)
            } catch {
                guard isCurrent() else { return }
                let e = SiteError.from(error)
                // 核实中的读取失败：不留旧的「未投」状态，免得再投一次
                if e.isSilent, self.polls[id] != .loading, !self.pollChecking.contains(id) { return }
                self.polls[id] = .failed(e.isSilent ? "读取已取消，刷新后重试" : Self.pollFailure(e))
                self.pollChecking.remove(id)
            }
        }
    }

    nonisolated static func pollFailure(_ e: SiteError) -> String {
        e == .notLoggedIn ? "读不到这个投票（可能需要登录）" : "读取失败：\(e.localizedDescription)"
    }

    /// 还能投：已读到、没锁、还没投过、不在核实上一次提交
    func canVote(_ id: Int) -> PollInfo? {
        guard !pollChecking.contains(id), case .loaded(let p) = polls[id], !p.locked, !p.hasVoted else { return nil }
        return p
    }

    /// 提交投票（用户已确认；提交后不可修改）。serial 是打开投票面板时的 openSerial：换帖 / 刷新账号后旧面板的确认作废。
    /// 不自动重发：成功或结果不明都重新读取投票状态，重读回来之前不能再投，以站点为准
    func votePoll(_ id: Int, itemIds: [Int], serial: Int, onDone: @escaping @MainActor () -> Void = {}) {
        guard serial == openSerial, pollVoting == nil, let p = canVote(id) else { return }
        let valid = Set(p.items.map(\.id))
        guard !itemIds.isEmpty, Set(itemIds).count == itemIds.count, itemIds.allSatisfy(valid.contains),
              p.multiple || itemIds.count == 1 else { return }
        pollVoting = id
        pollVoteMessage[id] = nil
        pollVoteTask = Task {
            defer { if serial == self.openSerial { self.pollVoting = nil; self.pollVoteTask = nil } }
            // 关帖 / 换帖 / 退出（resetActions）之后：不发；已经发了的结果也不管
            guard serial == self.openSerial, !Task.isCancelled else { return }
            do {
                try await self.source.votePoll(itemIds: itemIds)
                guard serial == self.openSerial else { return }
                self.pollUnknown.remove(id)
                self.pollChecking.insert(id)
                self.readPoll(id, showLoading: false)
                onDone()
            } catch {
                guard serial == self.openSerial else { return }
                self.pollVoteMessage[id] = Self.voteFailure(error)
                if case .unknown = PollModel.outcome(for: error) {
                    self.pollUnknown.insert(id)
                    self.pollChecking.insert(id)
                    self.readPoll(id, showLoading: false)
                }
            }
        }
    }

    /// 站点明确拒绝 / 没发出去：直接说原因；其他：不确定有没有投上，重新读一次以站点为准
    /// 取消也当结果不明：桥可能在请求发出后才丢弃（换会话时），这一票未必没投上
    nonisolated static func voteFailure(_ error: Error) -> String {
        switch PollModel.outcome(for: error) {
        case .failed(let message): return message == "验证已完成，请重新生成" ? "验证已完成，请重新投票" : message
        case .unknown, .orphaned: return "不确定有没有投上，已重新读取投票状态；没投上再试一次"
        }
    }
}
