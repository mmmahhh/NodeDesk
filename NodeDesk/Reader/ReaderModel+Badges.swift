import Foundation

/// 楼层用户名后的等级和注册天数（站点 /api/account/getInfo/<uid>）
struct UserBadge: Sendable, Equatable {
    var rank: Int?
    var joinedAt: Date?

    /// 注册天数；时钟偏差导致的未来时间算 0 天
    func joinDays(now: Date = Date()) -> Int? {
        joinedAt.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
    }
}

extension ReaderModel {
    static let maxBadgesPerPage = 20
    static let badgePause: TimeInterval = 30

    /// 页面加载成功后：取这页未屏蔽楼层里还没有徽标的用户。
    /// 一次只发 1 个（站点桥共 2 个并发许可，留 1 个给用户操作）；攒齐一批再一次写入，页面只重载一次。
    func loadBadges(in comments: [Comment]) {
        guard !isBadgePaused else { return }
        var seen = Set<Int>()
        let batch = Array(comments.filter { !$0.blocked && $0.poster.uid > 0 }.map(\.poster.uid)
            .filter { seen.insert($0).inserted && userBadges[$0] == nil && !badgeTried.contains($0) }
            .prefix(Self.maxBadgesPerPage))
        guard !batch.isEmpty else { return }
        badgeTried.formUnion(batch)
        badgeBatchSerial += 1
        let key = badgeBatchSerial, epoch = badgeEpoch, previous = badgeTail
        let task = Task {
            await previous?.value                              // 一批接一批（含已取消的），同一时刻只有 1 个请求
            var got: [Int: UserBadge] = [:], failed: [Int] = []
            var stopped = false
            for uid in batch {
                // 排在前面的批次可能刚遇到限流：每个请求前都再看一次暂停
                guard !Task.isCancelled, epoch == self.badgeEpoch, !self.isBadgePaused else { break }
                guard self.userBadges[uid] == nil else { continue }   // 被换帖取消的上一批已经取到了
                do {
                    got[uid] = try await self.source.userBadge(uid: uid)
                } catch {
                    switch SiteError.from(error) {
                    case .cancelled: break
                    case .challenge, .rateLimited: stopped = true
                    default: failed.append(uid); continue
                    }
                    break
                }
            }
            // 退出 / 换号之后晚到的结果不要
            guard epoch == self.badgeEpoch else { return }
            if !got.isEmpty { self.userBadges.merge(got) { $1 } }
            // 批次还登记着（没被换帖取消）：没取到的放回，下次还能取；被取消的已在 cancelBadgeLoads 放回
            guard self.badgeBatches.removeValue(forKey: key) != nil else { return }
            self.badgeTried.subtract(batch.filter { got[$0] == nil && !failed.contains($0) })
            self.badgeFailed.formUnion(failed)
            if stopped { self.badgePausedUntil = Date().addingTimeInterval(Self.badgePause) }
        }
        badgeBatches[key] = (task, batch)
        badgeTail = task
    }

    var isBadgePaused: Bool { badgePausedUntil.map { $0 > Date() } ?? false }

    /// 换帖 / 关帖：停止继续取，没取到的 uid 立即放回（已取到的照样写入，与帖子无关）
    func cancelBadgeLoads() {
        for (_, b) in badgeBatches {
            b.task.cancel()
            badgeTried.subtract(b.uids.filter { userBadges[$0] == nil })
        }
        badgeBatches = [:]
    }

    /// 刷新：失败过的用户再取一次，解除限流暂停
    func retryFailedBadges() {
        badgeTried.subtract(badgeFailed)
        badgeFailed = []
        badgePausedUntil = nil
    }

    /// 退出 / 换号：清空，在途结果作废
    func clearBadges() {
        badgeEpoch += 1
        cancelBadgeLoads()
        userBadges = [:]
        badgeTried = []
        badgeFailed = []
        badgePausedUntil = nil
    }
}
