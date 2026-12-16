import Testing
import Foundation
import WebKit
import CryptoKit
@testable import NodeDesk

/// 阅读页的投票卡片（只读）：清洗占位、接口、状态、卡片、链接
@MainActor
@Suite struct PollReaderTests {
    private func poll(_ id: Int = 7, voted: Bool = false, locked: Bool = false, counts: [Int] = [3, 1]) -> PollInfo {
        PollInfo(id: id, title: "选<哪个>", isPublic: false, multiple: true, locked: locked,
                 items: counts.enumerated().map { i, c in .init(id: 100 + i, text: "项\(i)&", count: c, voted: voted && i == 0) })
    }

    private func comment(_ id: Int, floor: Int, html: String, blocked: Bool = false) -> NodeDesk.Comment {
        NodeDesk.Comment(commentId: id, floor: floor, pinned: false, hot: false,
                         poster: Poster(uid: 2, name: "u", avatar: "/avatar/2.png", isOp: false, isMe: false),
                         createdISO: nil, createdText: "", markdown: "", html: html, upvotes: 0, likes: 0, blocked: blocked)
    }

    private func marker(_ id: Int) -> String { "<span class=\"nd-poll-\(id)\">nsapp://vote?id=\(id)</span>" }

    // MARK: - nodedesk.js

    @Test func sanitizerTurnsFirstFiveNsappLinksIntoPollMarkers() async throws {
        let r = JSRunner()
        try await r.start()
        let links = [
            "<a href=\"javascript://void(0)\" data-href=\"nsapp://vote?id=11\">任意文字</a>",
            "<!-- <span class=\"nd-poll-99\">x</span> -->",
            "<span class=\"nd-poll-98 keep\">y</span>",
            "<a href=\"javascript://void(0)\" data-href=\"nsapp://stardust-receive?ref_id=1\">s</a>",   // 非投票也占名额
            "<a data-href=\"nsapp://vote?id=abc\">bad</a>",
            "<a data-href=\"nsapp://vote?id=12\">12</a>",
            "<a data-href=\"nsapp://vote?id=13\">13</a>",
            "<a data-href=\"nsapp://vote?id=14\">14</a>",                                              // 第 6 个
        ].joined(separator: " ")
        let html = try Fixture.text("post-xss.html")
            .replacingOccurrences(of: "<article class=\"post-content\"><p>正常开头</p>",
                                  with: "<article class=\"post-content\"><p>正常开头 \(links)</p>")
        let post: PostPage = try await r.call("return JSON.stringify(NodeDesk.parsePost(html, 1130443));", args: ["html": html])
        let body = post.comments[0].html
        #expect(ReaderHTML.pollIds(in: body) == [11, 12, 13])
        #expect(body.contains(marker(11)))
        #expect(!body.contains("nd-poll-99") && !body.contains("nd-poll-98") && !body.contains("<!--"))
        #expect(body.contains("<span class=\"keep\">y</span>"))
        #expect(body.contains("<a>14</a>"))                    // 超出 5 个：保持清洗后的普通文字
        #expect(!body.contains("data-href") && !body.contains("javascript:"))
    }

    // MARK: - 接口

    @Test func pollInfoDecodesNestedResponse() async throws {
        let t = FakeTransport()
        t.responses["/api/vote/info/7"] = """
            {"success":true,"vote":{"id":7,"title":"t","uid":3,"isPublic":1,"multiple":0,"locked":true,
             "items":[{"vote_item_id":1,"text":"a","count":5,"voted":1,"voters":[3]},
                      {"vote_item_id":2,"text":"b","count":null},{"vote_item_id":3,"text":"c","count":-4,"voted":false}]}}
            """
        let client = SiteClient(transport: t)
        let p = try await client.pollInfo(id: 7)
        #expect(p == PollInfo(id: 7, title: "t", isPublic: true, multiple: false, locked: true,
                              items: [.init(id: 1, text: "a", count: 5, voted: true), .init(id: 2, text: "b"), .init(id: 3, text: "c")]))
        #expect(t.calls == [.init(path: "/api/vote/info/7", method: "GET", body: nil, csrf: nil)])
        #expect(t.signedPaths == ["/api/vote/info/7"])            // 站点投票接口要签名
        _ = try await client.pollInfo(id: 7)
        #expect(t.calls.count == 2)                            // 不缓存
    }

    @Test func pollInfoRejectsBadInput() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        await #expect(throws: SiteError.badPath) { _ = try await client.pollInfo(id: 0) }
        t.responses["/api/vote/info/1"] = #"{"success":true}"#
        await #expect(throws: SiteError.structureChanged) { _ = try await client.pollInfo(id: 1) }
        t.responses["/api/vote/info/2"] = #"{"success":false,"message":"投票不存在"}"#
        await #expect(throws: SiteError.network("投票不存在")) { _ = try await client.pollInfo(id: 2) }
        #expect(t.calls.map(\.path) == ["/api/vote/info/1", "/api/vote/info/2"])
    }

    @Test func percentAndTotalStayInRange() {
        #expect(poll(counts: [0, 0]).percent(poll(counts: [0, 0]).items[0]) == 0)
        let p = poll(counts: [2, 1])
        #expect(p.total == 3 && p.percent(p.items[0]) == 67 && p.percent(p.items[1]) == 33)
        let huge = poll(counts: [Int.max, Int.max, Int.max])
        #expect(huge.items[0].count == PollInfo.Item.maxCount)
        #expect(huge.total == 3 * PollInfo.Item.maxCount)
        #expect(huge.percent(huge.items[0]) == 33)
        #expect(PollInfo.Item(id: 1, text: "", count: -9).count == 0)
    }

    // MARK: - 卡片

    @Test func cardShowsResultsOnlyAfterVoting() {
        for (voted, locked) in [(false, false), (false, true), (true, false), (true, true)] {
            let card = ReaderHTML.pollCard(id: 7, state: .loaded(poll(voted: voted, locked: locked)), floor: 4)
            #expect(card.contains("选&lt;哪个&gt;") && card.contains("项0&amp;") && !card.contains("<哪个>"))
            #expect(card.contains("多选 · 匿名"))
            #expect(card.contains("href=\"nodedesk://webpoll?floor=4\""))
            #expect(card.contains("已锁定") == locked)
            #expect(card.contains("3 · 75%") == voted)
            #expect(card.contains("width:75%") == voted)
            #expect(card.contains("共 4 票") == voted)
            #expect(card.contains("nodedesk://pollvote?floor=4&amp;id=7") == (!voted && !locked))   // 只有能投时才给投票按钮
            #expect(card.contains("✓ 项0") == voted)
            #expect(!card.contains("<div") && !card.contains("<ul"))   // 卡片常插在 <p> 里
        }
    }

    @Test func cardForLoadingAndFailure() {
        let loading = ReaderHTML.pollCard(id: 7, state: .loading, floor: 1)
        #expect(loading.contains("投票 #7") && loading.contains("nodedesk://webpoll?floor=1"))
        let failed = ReaderHTML.pollCard(id: 7, state: .failed("<b>x</b>"), floor: 1)
        #expect(failed.contains("&lt;b&gt;x&lt;/b&gt;") && failed.contains("nodedesk://webpoll?floor=1"))
    }

    @Test func markersAreReplacedPerState() {
        let html = "<p>a \(marker(7)) b \(marker(8))</p>"
        let out = ReaderHTML.pollCards(in: html, floor: 2, polls: [7: .loading])
        #expect(out.hasPrefix("<p>a <span class=\"nd-poll\">"))
        #expect(out.hasSuffix(" b \(marker(8))</p>"))           // 没有状态的保持原样
        #expect(ReaderHTML.pollCards(in: "<p>x</p>", floor: 2, polls: [7: .loading]) == "<p>x</p>")
        #expect(ReaderHTML.pollIds(in: "\(marker(3))\(marker(3))\(marker(1))") == [3, 1])
        #expect(ReaderHTML.pollIds(in: marker(9_007_199_254_740_991)) == [9_007_199_254_740_991])   // JS 最大安全整数
        #expect(ReaderHTML.pollIds(in: "<span class=\"nd-poll-12345678901234567\">x</span>").isEmpty)

        let floor = ReaderFloor(floor: 2, page: 1, uid: 2, name: "u", avatarPath: "/a.png", isOp: false, timeText: "", html: html)
        let doc = ReaderDocument(postId: 9, title: "t", categoryName: "c", opUid: 1, floors: [floor])
        let page = ReaderHTML.document(doc, dark: false, opOnly: false, options: .init(polls: [8: .failed("e")]))
        #expect(page.contains("投票 #8") && page.contains(marker(7)))
    }

    // MARK: - 链接

    @Test func webPollLinkNeedsKnownFloor() {
        func decide(_ s: String) -> ReaderNavigationPolicy.Decision {
            ReaderNavigationPolicy.decide(type: .linkActivated, isMainFrame: true, url: URL(string: s)!, isInitialLoad: false, floors: [2])
        }
        #expect(decide("nodedesk://webpoll?floor=2") == .action(.webPoll(floor: 2)))
        #expect(decide("nodedesk://webpoll?floor=3") == .cancel)
        #expect(decide("nodedesk://webpoll?id=2") == .cancel)
        #expect(decide("nodedesk://pollvote?floor=2&id=7") == .action(.pollVote(floor: 2, id: 7)))
        #expect(decide("nodedesk://pollvote?floor=3&id=7") == .cancel)
        #expect(decide("nodedesk://pollvote?floor=2&id=0") == .cancel)
        #expect(decide("nodedesk://pollvote?floor=2") == .cancel)
    }

    // MARK: - 阅读状态

    private func openPage(_ src: FakePostSource, _ model: ReaderModel, comments: [NodeDesk.Comment], postId: Int = 5) async {
        model.open(postId: postId)
        await yieldUntil { src.waiting == 1 }
        src.complete(postPage(postId, page: 1, pageCount: 1, comments: comments))
        await yieldUntil { model.phase == .ready }
    }

    @Test func loadedPageReadsItsPolls() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        let markers = (1...7).map(marker).joined()
        await openPage(src, model, comments: [comment(1, floor: 0, html: "<p>\(marker(4))\(marker(4))</p>"),
                                              comment(2, floor: 1, html: marker(99), blocked: true),
                                              comment(3, floor: 2, html: markers)])
        await yieldUntil { src.pollWaiting == 5 }
        #expect(src.pollCalls == [4, 1, 2, 3, 5])               // 去重、跳过屏蔽、每页最多 5 个
        #expect(model.polls[4] == .loading)
        src.completePoll(poll(4))
        src.failPoll(SiteError.notLoggedIn)
        src.failPoll(SiteError.http(500))
        src.failPoll(CancellationError())
        src.completePoll(poll(5))
        await yieldUntil { model.polls[5] != .loading }
        #expect(model.polls[4] == .loaded(poll(4)))
        #expect(model.polls[1] == .failed(ReaderModel.pollFailure(.notLoggedIn)))
        #expect(model.polls[2] == .failed("读取失败：站点返回错误（HTTP 500）"))
        #expect(model.polls[3] == .failed("读取已取消，刷新后重试"))
    }

    @Test func pollResultAfterSwitchingPostIsDropped() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        await openPage(src, model, comments: [comment(1, floor: 0, html: marker(4))])
        await yieldUntil { src.pollWaiting == 1 }
        await openPage(src, model, comments: [comment(1, floor: 0, html: "<p>x</p>")], postId: 6)
        src.completePoll(poll(4))
        for _ in 0..<20 { await Task.yield() }
        #expect(model.polls.isEmpty)
    }

    @Test func refreshRereadsPollsAndDropsOlderReads() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        await openPage(src, model, comments: [comment(1, floor: 0, html: marker(4))])
        await yieldUntil { src.pollWaiting == 1 }
        src.completePoll(poll(4, counts: [1, 1]))
        await yieldUntil { model.polls[4] != .loading }

        model.refresh()                                        // 立即重读，旧卡片保留
        await yieldUntil { src.pollWaiting == 1 && src.waiting == 1 }
        #expect(model.polls[4] == .loaded(poll(4, counts: [1, 1])))
        model.refresh()                                        // 再刷新：上一次读取作废并被取消
        await yieldUntil { src.pollWaiting == 2 && src.cancelledPollReads == 1 }
        #expect(src.cancelledPollReads == 1)
        src.completePoll(poll(4, counts: [9, 9]), at: 0)       // 旧读取晚到
        for _ in 0..<20 { await Task.yield() }
        #expect(model.polls[4] == .loaded(poll(4, counts: [1, 1])))
        src.completePoll(poll(4, counts: [2, 2]))
        await yieldUntil { model.polls[4] == .loaded(poll(4, counts: [2, 2])) }
        #expect(model.polls[4] == .loaded(poll(4, counts: [2, 2])))

        src.fail()                                             // 页面刷新失败：卡片还在
        src.fail()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.polls[4] == .loaded(poll(4, counts: [2, 2])))
        #expect(src.pollCalls == [4, 4, 4])                    // 已知投票不因页面重载重复读取
    }

    // MARK: - 投票

    @Test func voteWritesSignedOnce() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        try await client.votePoll(itemIds: [101, 102])
        #expect(t.calls.last?.path == "/api/vote/voteforitem" && t.calls.last?.method == "POST")
        #expect(try JSONSerialization.jsonObject(with: Data(t.calls.last!.body!.utf8)) as? [String: AnyHashable] == ["ids": [101, 102]])
        #expect(t.signedPaths == ["/api/vote/voteforitem"])
        let before = t.calls.count
        for bad in [[], [0], [5, 5]] { await #expect(throws: SiteError.badPath) { try await client.votePoll(itemIds: bad) } }
        #expect(t.calls.count == before)
        t.responses["/api/vote/voteforitem"] = #"{"success":false,"message":"已经投过了"}"#
        await #expect(throws: PollRejected(message: "已经投过了")) { try await client.votePoll(itemIds: [1]) }
    }

    private func openWithPoll(_ src: FakePostSource, _ model: ReaderModel, _ info: PollInfo) async {
        await openPage(src, model, comments: [comment(1, floor: 0, html: marker(info.id))])
        await yieldUntil { src.pollWaiting == 1 }
        src.completePoll(info)
        await yieldUntil { model.polls[info.id] == .loaded(info) }
    }

    @Test func voteThenRereads() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        let single = PollInfo(id: 7, title: "t", multiple: false, items: [.init(id: 100, text: "a"), .init(id: 101, text: "b")])
        await openWithPoll(src, model, single)
        model.votePoll(7, itemIds: [100, 101], serial: model.openSerial)                 // 单选投两个：不发
        model.votePoll(7, itemIds: [999], serial: model.openSerial)                      // 不是这个投票的选项：不发
        for _ in 0..<10 { await Task.yield() }
        #expect(src.voteCalls.isEmpty)
        let gate = Gate()
        src.pollVoteGate = gate
        var closed = 0
        model.votePoll(7, itemIds: [101], serial: model.openSerial) { closed += 1 }
        model.votePoll(7, itemIds: [101], serial: model.openSerial)                      // 连点：只发一次
        await yieldUntil { gate.waiting == 1 }
        #expect(model.pollVoting == 7)
        gate.openNext()
        await yieldUntil { src.pollWaiting == 1 }              // 投完重读
        #expect(src.voteCalls == [[101]] && closed == 1 && model.pollVoting == nil)
        #expect(model.canVote(7) == nil)                       // 重读回来之前不能再投
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        for _ in 0..<10 { await Task.yield() }
        #expect(src.voteCalls.count == 1)
        // 已投过 / 锁了：不能再投
        let voted = PollInfo(id: 7, title: "t", items: [.init(id: 100, text: "a"), .init(id: 101, text: "b", count: 1, voted: true)])
        src.completePoll(voted)
        await yieldUntil { model.polls[7] == .loaded(voted) }
        #expect(model.canVote(7) == nil)
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        for _ in 0..<10 { await Task.yield() }
        #expect(src.voteCalls.count == 1)
    }

    @Test func voteFailures() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        let info = PollInfo(id: 7, title: "t", multiple: true, items: [.init(id: 100, text: "a")])
        await openWithPoll(src, model, info)
        src.pollVoteError = PollRejected(message: "已经投过了")      // 明确拒绝：说原因，不重读
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        await yieldUntil { model.pollVoting == nil && model.pollVoteMessage[7] != nil }
        #expect(model.pollVoteMessage[7] == "已经投过了" && src.pollWaiting == 0)
        src.pollVoteError = SiteError.network("请求超时")           // 结果不明：提示并重读，不自动重发
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        await yieldUntil { src.pollWaiting == 1 }
        #expect(model.pollVoteMessage[7]?.contains("不确定") == true && src.voteCalls.count == 2)
        model.votePoll(7, itemIds: [100], serial: model.openSerial)   // 重读中：不发
        for _ in 0..<10 { await Task.yield() }
        #expect(src.voteCalls.count == 2 && model.canVote(7) == nil)
        src.completePoll(info)                                 // 站点说没投上：允许用户自己再试
        await yieldUntil { !model.pollChecking.contains(7) }
        #expect(model.canVote(7) == info)
        model.votePoll(7, itemIds: [100], serial: model.openSerial)   // 再次不明，重读也失败：不留「未投」状态
        await yieldUntil { src.pollWaiting == 1 }
        src.failPoll(CancellationError())
        await yieldUntil { !model.pollChecking.contains(7) }
        #expect(model.canVote(7) == nil && model.polls[7] == .failed("读取已取消，刷新后重试"))
    }

    @Test func voteResultAfterSwitchingPostIsDropped() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        await openWithPoll(src, model, PollInfo(id: 7, title: "t", items: [.init(id: 100, text: "a")]))
        let gate = Gate()
        src.pollVoteGate = gate
        model.votePoll(7, itemIds: [100], serial: model.openSerial) { Issue.record("换帖后不该回调") }
        await yieldUntil { gate.waiting == 1 }
        await openPage(src, model, comments: [comment(1, floor: 0, html: "<p>x</p>")], postId: 6)
        gate.openNext()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.pollVoting == nil && model.pollVoteMessage.isEmpty && src.pollWaiting == 0)
    }

    @Test func staleSheetSerialSendsNothing() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        let info = PollInfo(id: 7, title: "t", items: [.init(id: 100, text: "a")])
        await openWithPoll(src, model, info)
        let sheetSerial = model.openSerial                     // 面板在这时打开
        await openPage(src, model, comments: [comment(1, floor: 0, html: "<p>x</p>")], postId: 6)
        await openWithPoll(src, model, info)                   // A→B→A：同一个投票又出现了
        model.votePoll(7, itemIds: [100], serial: sheetSerial)
        for _ in 0..<10 { await Task.yield() }
        #expect(src.voteCalls.isEmpty && model.pollVoting == nil)
    }

    @Test func unreadableVoteResponseIsNotSuccess() async throws {
        let t = FakeTransport()
        let client = SiteClient(transport: t)
        for text in ["", "<html>", "{}", #"{"message":"x"}"#] {
            t.responses["/api/vote/voteforitem"] = text
            await #expect(throws: SiteError.structureChanged) { try await client.votePoll(itemIds: [1]) }
        }
        #expect(PollModel.outcome(for: SiteError.structureChanged) == .unknown)   // 当结果不明，重读核实
    }

    // MARK: - nodedesk.js 签名

    /// 截下 fetch，返回发出去的 headers；不联网
    private func signedFetch(_ r: JSRunner, path: String, method: String, body: String?, breakDigest: Bool = false) async throws -> [String: String] {
        try await r.call("""
            const sent = [];
            window.fetch = async (url, opts) => { sent.push({url, opts}); return {
              url, status: 200, headers: new Headers({'Content-Type': 'application/json'}), text: async () => '{"success":true}' }; };
            if (breakDigest) crypto.subtle.digest = () => Promise.reject(new Error('no'));
            let error = null;
            try { await NodeDesk.request('t', path, method, body, {'x-dynamic-sign': ''}); } catch (e) { error = String(e); }
            return JSON.stringify({count: String(sent.length), sign: sent[0]?.opts.headers['x-dynamic-sign'] ?? '',
                                   url: sent[0]?.url ?? '', ua: navigator.userAgent, error: error ?? ''});
            """, args: ["path": path, "method": method, "body": body ?? NSNull(), "breakDigest": breakDigest])
    }

    private func sha1Hex(_ text: String) -> String {
        Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func dynamicSignMatchesSiteAlgorithm() async throws {
        let r = JSRunner()
        try await r.start()
        let get = try await signedFetch(r, path: "/api/vote/info/3108", method: "GET", body: nil)
        let url = "https://www.nodeseek.com/api/vote/info/3108"
        #expect(get["count"] == "1" && get["url"] == url)
        #expect(get["sign"] == sha1Hex(["GET", url, get["ua"]!, ""].joined(separator: "\n\n")))
        let body = #"{"title":"中文 \"引号\"","items":["a"]}"#
        let post = try await signedFetch(r, path: "/api/vote/info", method: "POST", body: body)
        #expect(post["sign"] == sha1Hex(["POST", "https://www.nodeseek.com/api/vote/info", post["ua"]!, body].joined(separator: "\n\n")))
        #expect(post["sign"]?.count == 40)
    }

    @Test func signFailureSendsNothing() async throws {
        let r = JSRunner()
        try await r.start()
        let out = try await signedFetch(r, path: "/api/vote/voteforitem", method: "POST", body: #"{"ids":[1]}"#, breakDigest: true)
        #expect(out["count"] == "0" && !out["error"]!.isEmpty)
    }

    @Test func unknownVoteIsRememberedAcrossPostSwitch() async {
        let src = FakePostSource()
        let model = ReaderModel(source: src)
        let info = PollInfo(id: 7, title: "t", items: [.init(id: 100, text: "a")])
        await openWithPoll(src, model, info)
        src.pollVoteError = CancellationError()                // 发出后才被丢弃：也当结果不明
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        await yieldUntil { src.pollWaiting == 1 }
        #expect(model.pollVoteMessage[7]?.contains("不确定") == true && model.pollUnknown == [7])
        src.completePoll(info)                                 // 重读：站点（暂时）显示未投
        await yieldUntil { !model.pollChecking.contains(7) }
        await openPage(src, model, comments: [comment(1, floor: 0, html: "<p>x</p>")], postId: 6)
        await openWithPoll(src, model, info)                   // 换回来：站点还显示未投
        #expect(model.canVote(7) == info && model.pollUnknown == [7])   // 允许投，但面板会提示上次结果不明
        src.pollVoteError = nil
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        await yieldUntil { src.voteCalls.count == 2 && model.pollVoting == nil }
        #expect(model.pollUnknown.isEmpty)                     // 这次投上了
        model.pollUnknown = [7]
        model.reset()                                          // 退出登录清掉
        #expect(model.pollUnknown.isEmpty)
    }

    @Test func switchingPostWhileVoteInFlightRemembersUnknown() async {
        let src = FakePostSource()
        let gate = Gate()
        src.pollVoteGate = gate
        let model = ReaderModel(source: src)
        let info = PollInfo(id: 7, title: "t", items: [.init(id: 100, text: "a")])
        await openWithPoll(src, model, info)
        model.votePoll(7, itemIds: [100], serial: model.openSerial)
        await yieldUntil { gate.waiting == 1 }                 // 请求已发出，还没回来
        await openPage(src, model, comments: [comment(1, floor: 0, html: "<p>x</p>")], postId: 6)
        #expect(model.pollUnknown == [7] && model.pollVoting == nil)
        gate.openNext(CancellationError())                     // 旧请求被取消返回：记录不丢
        await openWithPoll(src, model, info)                   // 回到原帖：站点还显示未投
        #expect(model.canVote(7) == info && model.pollUnknown == [7])   // 能投，但面板会提示上次结果不明
        #expect(src.voteCalls.count == 1)
        model.reset()
        #expect(model.pollUnknown.isEmpty)
    }
}
