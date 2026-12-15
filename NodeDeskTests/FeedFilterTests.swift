import Testing
import Foundation
@testable import NodeDesk

@MainActor
@Suite struct FeedFilterTests {
    let defaults = UserDefaults(suiteName: "FeedFilterTests-\(UUID().uuidString)")!

    private func item(_ id: Int, _ title: String = "t", comments: Int = 0, pinned: Bool = false) -> FeedItem {
        FeedItem(postId: id, title: title, authorUid: 1, authorName: "a", views: 0, comments: comments, lastCommenter: nil,
                 lastActiveISO: nil, lastActiveText: "", categoryKey: "trade", categoryName: "交易", isPinned: pinned, isAward: false)
    }

    private func loaded(_ items: [FeedItem], query: String? = nil) async -> (FeedModel, FakeFeedSource) {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults)
        if let query { model.search(query) } else { model.select(category: "trade") }
        await yieldUntil { src.waiting == 1 }
        src.complete(items: items)
        await yieldUntil { model.phase == .idle }
        return (model, src)
    }

    @Test func soldPattern() {
        for t in ["[已出] 甲骨文 ARM", "出 HK 小鸡 已出", "【已售】域名", "收 VPS（已收）", "拼车 已满", "抽奖 结束", "出完了 谢谢"] {
            #expect(FeedModel.isSold(t), "\(t)")
        }
        for t in ["出售 HK 小鸡", "收一台 VPS", "已出现问题求助", "结束语", "满了吗？", "已售价格"] {
            #expect(!FeedModel.isSold(t), "\(t)")
        }
    }

    @Test func hideSoldKeepsOpenPostAndPersists() async {
        let (model, _) = await loaded([item(1, "[已出] a"), item(2, "出售 b"), item(3, "c 已售")])
        model.hideSold = true
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [2])
        #expect(model.visibleItems(keeping: 3).map(\.postId) == [2, 3])
        #expect(FeedModel(source: FakeFeedSource(), defaults: defaults).hideSold)
    }

    @Test func unreadOnlyHidesReadWithoutNewReplies() async {
        let (model, _) = await loaded([item(1, comments: 5), item(2, comments: 8), item(3, comments: 2, pinned: true), item(4)])
        model.markRead(item(1, comments: 5))   // 读过，无新回复
        model.markRead(item(2, comments: 6))   // 读过，有 2 条新回复
        model.markRead(item(3, comments: 2))   // 读过但置顶
        model.unreadOnly = true
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [2, 3, 4])
        #expect(model.visibleItems(keeping: 1).map(\.postId) == [1, 2, 3, 4])
    }

    @Test func unreadOnlyIgnoredInSearch() async {
        let (model, _) = await loaded([item(1, comments: 5)], query: "vps")
        model.markRead(item(1, comments: 5))
        model.unreadOnly = true
        #expect(!model.isFiltering)
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [1])
    }

    @Test func wholePageFilteredCanStillLoadMore() async {
        let (model, src) = await loaded([item(1, "a 已出"), item(2, "b 已出")])
        model.hideSold = true
        #expect(model.visibleItems(keeping: nil).isEmpty && model.hasMore)
        model.loadMore()
        await yieldUntil { src.waiting == 1 }
        #expect(src.requests.last?.page == 2)
    }
}
