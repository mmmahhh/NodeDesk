import Testing
import Foundation
@testable import NodeDesk

@MainActor
private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "PaletteTests-\(UUID().uuidString)")!
}

@MainActor
private func feedItem(_ id: Int, _ title: String, author: String = "a") -> FeedItem {
    FeedItem(postId: id, title: title, authorUid: 1, authorName: author, views: 0, comments: 0, lastCommenter: nil,
             lastActiveISO: nil, lastActiveText: "", categoryKey: "daily", categoryName: "日常", isPinned: false, isAward: false)
}

private func read(_ id: Int, _ title: String) -> ReadingHistory.Entry {
    ReadingHistory.Entry(postId: id, title: title, categoryName: "日常", author: "op", readAt: Date(timeIntervalSince1970: 1_700_000_000))
}

@MainActor
@Suite struct SearchHistoryTests {
    @Test func recordsNewestFirstAndDedupes() {
        let h = SearchHistory(defaults: freshDefaults())
        h.record("vps", scope: nil)
        h.record("  甲骨文   优惠 ", scope: "daily")
        h.record("vps", scope: "daily")        // 范围不同，另记一条
        h.record("vps", scope: nil)            // 同词同范围：上移
        #expect(h.entries == [.init(query: "vps", scope: nil), .init(query: "vps", scope: "daily"),
                              .init(query: "甲骨文 优惠", scope: "daily")])
    }

    @Test func limitRemoveClearAndBadData() {
        let d = freshDefaults()
        let h = SearchHistory(defaults: d)
        for i in 0..<30 { h.record("q\(i)", scope: nil) }
        #expect(h.entries.count == SearchHistory.limit)
        #expect(h.entries.first?.query == "q29")
        h.remove(.init(query: "q29", scope: nil))
        #expect(h.entries.first?.query == "q28")
        h.record(String(repeating: "x", count: SiteClient.maxQueryLength + 1), scope: nil)   // 超长不记
        h.record("   ", scope: nil)
        #expect(h.entries.first?.query == "q28")
        h.clear()
        #expect(h.entries.isEmpty)
        d.set(Data("garbage".utf8), forKey: SearchHistory.key)
        #expect(h.entries.isEmpty)
    }
}

@MainActor
@Suite struct ReadingHistoryTests {
    @Test func dedupesByPostAndLimits() {
        let d = freshDefaults()
        let h = ReadingHistory(defaults: d)
        h.record(read(1, "a"))
        h.record(read(2, "b"))
        h.record(read(1, "a2"))
        #expect(h.entries.map(\.postId) == [1, 2])
        #expect(h.entries.first?.title == "a2")
        for i in 10..<80 { h.record(read(i, "t")) }
        #expect(h.entries.count == ReadingHistory.limit)
        d.set(Data("[{}]".utf8), forKey: ReadingHistory.key)
        #expect(h.entries.isEmpty)
    }
}

@MainActor
@Suite struct FuzzyTests {
    @Test func matchKinds() {
        #expect(Fuzzy.score("VPS", "便宜 vps 推荐") == Fuzzy.containsScore)
        #expect(Fuzzy.score("便宜vps", "便宜 vps 推荐") == Fuzzy.containsScore)   // 忽略空白
        #expect(Fuzzy.score("bwg", "搬瓦工 补货了") == Fuzzy.initialsScore)
        #expect(Fuzzy.score("rb", "查看热门榜单（热榜）") == Fuzzy.initialsScore)
        #expect(Fuzzy.score("vpj", "vps 推荐 jp") == Fuzzy.subsequenceScore)
        #expect(Fuzzy.score("xyz", "搬瓦工") == nil)
        #expect(Fuzzy.score("pb", "Peaksuperb") == nil)                       // 短词不做子序列
        #expect(Fuzzy.score("  ", "anything") == nil)
    }

    @Test func weightsAndBestField() {
        let s = Fuzzy.score("op", [Fuzzy.Field(text: "标题"), Fuzzy.Field(text: "op", weight: 0.7)])
        #expect(s == Fuzzy.containsScore * 0.7)
        #expect(Fuzzy.initials("Lv5 甲骨文!") == "lv5jgw")
    }
}

@MainActor
@Suite struct SearchScopeTests {
    @Test func searchPathWithScope() throws {
        #expect(try SiteClient.searchPath(query: "vps", category: "daily", sort: .reply, page: 2)
                == "/search?q=vps&category=daily&page=2")
        #expect(try SiteClient.searchPath(query: "vps", category: "all", sort: .reply, page: 1)
                == SiteClient.searchPath(query: "vps", sort: .reply, page: 1))
        for bad in ["../x", "Daily", "a b", ""] {
            #expect(throws: SiteError.badPath) { try SiteClient.searchPath(query: "vps", category: bad, sort: .reply, page: 1) }
        }
    }

    @Test func scopesDoNotShareCache() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: "a")
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: "a", scope: "daily")
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: "a", scope: "daily")
        _ = try await client.feed(category: "all", sort: .reply, page: 1, query: "a", scope: "tech")
        #expect(t.calls.map(\.path) == ["/search?q=a&page=1", "/search?q=a&category=daily&page=1",
                                        "/search?q=a&category=tech&page=1"])
    }

    @Test func feedModelKeepsScopeUntilCleared() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: freshDefaults())
        model.search("vps", scope: "daily")
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [1, 2])
        await yieldUntil { model.phase != .loading }
        model.loadMore()
        await yieldUntil { src.waiting == 1 }
        src.complete(ids: [3])
        await yieldUntil { model.phase != .loadingMore }
        #expect(src.scopes == ["daily", "daily"])
        #expect(model.searchScope == "daily")

        model.search("vps", scope: "all")      // "all" 即全站
        #expect(model.searchScope == nil)
        model.search("vps", scope: "tech")
        model.select(category: "dev")          // 切频道清掉搜索和范围
        #expect(model.query == nil && model.searchScope == nil)
        model.search("vps", scope: "tech")
        model.clearSearch()
        #expect(model.searchScope == nil)
    }
}

@MainActor
@Suite struct ReadingRecordTests {
    @Test func recordsOncePerOpenOnFirstSuccess() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        var opened: [Int] = []
        model.onOpened = { opened.append($0.postId) }

        model.open(postId: 1)                  // 失败不记
        await yieldUntil { src.waiting == 1 }
        src.fail()
        await yieldUntil { src.waiting == 0 }
        for _ in 0..<10 { await Task.yield() }
        #expect(opened.isEmpty)

        model.open(postId: 2)                  // 旧请求晚到不记
        await yieldUntil { src.waiting == 1 }
        model.open(postId: 3)
        await yieldUntil { src.waiting == 2 }
        src.complete(postPage(3, page: 1, pageCount: 3, comments: [comment(1, floor: 0)]), at: 1)
        await yieldUntil { model.phase == .ready }
        src.complete(postPage(2, page: 1, pageCount: 1, comments: [comment(2, floor: 0)]), at: 0)
        for _ in 0..<10 { await Task.yield() }
        #expect(opened == [3])

        model.load(page: 2)                    // 翻页、刷新不再记
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(3, page: 2, pageCount: 3, comments: [comment(3, floor: 11)]))
        await yieldUntil { src.waiting == 0 }
        model.refresh()
        await yieldUntil { src.waiting >= 1 }
        while src.waiting > 0 { src.complete(postPage(3, page: 1, pageCount: 3, comments: [comment(1, floor: 0)])) ; await Task.yield() }
        for _ in 0..<10 { await Task.yield() }
        #expect(opened == [3])

        model.open(postId: 3)                  // 重新打开再记一次
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(3, page: 1, pageCount: 3, comments: [comment(1, floor: 0)]))
        await yieldUntil { model.phase == .ready }
        #expect(opened == [3, 3])
    }
}

@MainActor
@Suite struct PaletteTests {
    private let categories = [Category(key: "daily", cn_text: "日常", adminOnly: nil), Category(key: "tech", cn_text: "技术", adminOnly: nil)]

    @Test func pastedPostLinkOpensDirectly() {
        for (q, hint) in [(" https://www.nodeseek.com/post-1132575-1 ", "第 1 页"), ("www.nodeseek.com/post-9-2#15", "第 15 楼")] {
            let items = Palette.flat(Palette.sections(Palette.Input(query: q)))
            #expect(items.count == 1 && items[0].hint == hint && items[0].title.hasPrefix("打开帖子 #"))
            #expect(items[0].action == .openLink(q.trimmingCharacters(in: .whitespaces)))
        }
        let other = Palette.flat(Palette.sections(Palette.Input(query: "https://example.com/post-1-1")))
        #expect(other.first?.id == "search")                   // 别的网站：照常搜索
    }

    @Test func emptyQueryShowsHistoryReadingAndCommands() {
        var input = Palette.Input(history: (0..<12).map { .init(query: "q\($0)", scope: $0 == 0 ? "daily" : nil) },
                                  reading: [read(1, "搬瓦工补货")], categories: categories)
        input.scopeName = { $0 == "daily" ? "日常" : $0 }
        let sections = Palette.sections(input)
        #expect(sections.map(\.kind) == [.history, .reading, .commands])
        #expect(sections[0].items.count == Palette.emptyHistoryLimit)
        #expect(sections[0].items[0].hint == "日常")
        #expect(sections[0].items[0].action == .search(query: "q0", scope: "daily"))
        #expect(sections[1].items[0].action == .openPost(1))
        // 未登录：账号类命令照样列出，标"需登录"（执行时弹登录）
        #expect(sections[2].items.first { $0.action == .account(.credit) }?.hint == "需登录")

        let bare = Palette.sections(Palette.Input())
        #expect(bare.map(\.kind) == [.commands])
    }

    @Test func queryPutsScopedSearchFirst() {
        var input = Palette.Input(query: " bwg ", scope: "tech", history: [.init(query: "搬瓦工", scope: nil)],
                                  reading: [read(1, "搬瓦工补货")],
                                  loaded: [feedItem(1, "搬瓦工补货"), feedItem(2, "搬瓦工 DC9"), feedItem(3, "无关")],
                                  categories: categories)
        input.scopeName = { $0 == "tech" ? "技术" : $0 }
        let items = Palette.flat(Palette.sections(input))
        #expect(items[0].action == .search(query: "bwg", scope: "tech"))
        #expect(items[0].title.contains("技术"))
        #expect(items[1].action == .search(query: "搬瓦工", scope: nil))   // 匹配的搜索历史
        let posts = items.compactMap { if case .openPost(let id) = $0.action { id } else { nil } }
        #expect(posts == [1, 2])                                           // 去重，无关的不出现
        #expect(items.last?.action == .community(.find, findName: "bwg"))
    }

    @Test func commandsMatchByKeywordsAndLogin() {
        var input = Palette.Input(query: "qd", categories: categories)
        input.checkedInToday = true                       // 未登录时不算已签
        #expect(Palette.flat(Palette.sections(input)).first { $0.action == .checkIn }?.hint == "需登录")
        input.isLoggedIn = true
        input.checkedInToday = true
        let hit = Palette.flat(Palette.sections(input)).first { $0.action == .checkIn }
        #expect(hit?.hint == "已完成")
        input.query = "技术"
        #expect(Palette.flat(Palette.sections(input)).contains { $0.action == .channel("tech") })
    }

    @Test func selectionFollowsItemIdAndWraps() {
        let items = ["a", "b", "c"].map { PaletteItem(id: $0, title: $0, icon: .history, action: .inbox) }
        #expect(Palette.selectedIndex(nil, in: items) == 0)
        #expect(Palette.moved(nil, by: 1, in: items) == "b")
        #expect(Palette.moved("a", by: -1, in: items) == "c")       // 循环
        #expect(Palette.moved("c", by: 1, in: items) == "a")
        // 选中的条目被删掉（清空历史）：回到第一条，不会停在越界的位置
        let shorter = Array(items.prefix(1))
        #expect(Palette.selectedIndex("c", in: shorter) == 0)
        // 前面的条目被删：仍选中原来那条
        #expect(Palette.selectedIndex("c", in: Array(items.dropFirst())) == 1)
        #expect(Palette.moved("x", by: 1, in: []) == nil)
    }
}
