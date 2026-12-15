import AppKit
import Testing
import Foundation
@testable import NodeDesk

@MainActor
private func defaults() -> UserDefaults { UserDefaults(suiteName: "SettingsTests-\(UUID().uuidString)")! }

@MainActor
private func feedItem(_ id: Int, _ title: String, author: String = "a", category: String = "daily", pinned: Bool = false) -> FeedItem {
    FeedItem(postId: id, title: title, authorUid: 1, authorName: author, views: 0, comments: 0, lastCommenter: nil,
             lastActiveISO: nil, lastActiveText: "", categoryKey: category, categoryName: "", isPinned: pinned, isAward: false)
}

private func mdComment(_ id: Int, floor: Int, uid: Int, name: String, markdown: String = "", html: String = "", blocked: Bool = false) -> Comment {
    Comment(commentId: id, floor: floor, pinned: false, hot: false,
            poster: Poster(uid: uid, name: name, avatar: "", isOp: uid == 1, isMe: false),
            createdISO: "2026-12-15T02:00:00.000Z", createdText: "", markdown: markdown, html: html,
            upvotes: 0, likes: 0, blocked: blocked)
}

// MARK: - 偏好与屏蔽规则

@MainActor
@Suite struct PreferencesTests {
    @Test func defaultsPersistAndReset() {
        let d = defaults()
        let p = Preferences(defaults: d)
        #expect(p.textSize == .standard && p.foldLongCode && p.extendedLevel && !p.autoCheckIn)
        #expect(p.exportScope == .opOnly && p.imageFormat == .markdown && !p.hidePromotion)
        p.textSize = .xlarge
        p.autoCheckIn = true
        p.exportScope = .all
        try? p.addRule("aff", field: .title, isRegex: false)
        let again = Preferences(defaults: d)
        #expect(again.textSize == .xlarge && again.autoCheckIn && again.exportScope == .all)
        again.resetDisplay()
        #expect(again.textSize == .standard && !again.autoCheckIn && again.exportScope == .opOnly)
        #expect(again.rules.count == 1)                 // 恢复默认不清屏蔽规则
        d.set(Data("garbage".utf8), forKey: "filterRules")
        d.set("huge", forKey: "readerTextSize")
        let bad = Preferences(defaults: d)
        #expect(bad.rules.isEmpty && bad.textSize == .standard)
    }

    @Test func ruleValidation() {
        let p = Preferences(defaults: defaults())
        #expect(throws: Preferences.RuleError.empty) { try p.addRule("  ", field: .title, isRegex: false) }
        #expect(throws: Preferences.RuleError.tooLong) { try p.addRule(String(repeating: "x", count: 201), field: .title, isRegex: false) }
        #expect(throws: Preferences.RuleError.badRegex) { try p.addRule("(", field: .title, isRegex: true) }
        #expect(throws: Preferences.RuleError.tooSlow) { try p.addRule("(a+)+$", field: .title, isRegex: true) }
        try? p.addRule("AFF", field: .title, isRegex: false)
        #expect(throws: Preferences.RuleError.duplicate) { try p.addRule(" AFF ", field: .title, isRegex: false) }
        try? p.addRule("AFF", field: .author, isRegex: false)   // 字段不同不算重复
        #expect(p.rules.count == 2)
        try? p.blockUser("Alice")
        #expect(throws: Preferences.RuleError.duplicate) { try p.blockUser("alice") }
        p.unblockUser("Alice")
        #expect(p.blockedUsers.isEmpty)
    }

    @Test func filterMatching() {
        let f = ContentFilter(rules: [FilterRule(text: "aff", field: .title, isRegex: false),
                                      FilterRule(text: "^\\[卖\\]", field: .title, isRegex: true),
                                      FilterRule(text: "bot", field: .author, isRegex: false)],
                              blockedUsers: ["Spammer"])
        #expect(f.hides(title: "便宜 VPS 带 AFF", author: "x"))
        #expect(f.hides(title: "[卖] 一台机器", author: "x"))
        #expect(!f.hides(title: "我想 [卖] 东西", author: "x"))
        #expect(f.hides(title: "正常", author: "robot1"))
        #expect(f.hides(title: "正常", author: "spammer"))
        #expect(!f.hides(title: "正常", author: "alice"))
        #expect(f.isBlocked(user: "SPAMMER"))
    }

    @Test func slowRegexIsStoppedAndDisabled() {
        let slow = FilterRule(text: "(x+x+)+y", field: .title, isRegex: true)
        let f = ContentFilter(rules: [slow], blockedUsers: [])
        let started = Date()
        #expect(!f.hides(title: String(repeating: "x", count: 40), author: "a"))
        #expect(Date().timeIntervalSince(started) < 1)
        #expect(f.slowRules.contains(slow))
    }

    @Test func disablingSlowRuleDropsCachedHits() {
        let rule = FilterRule(text: "(x+x+)+y|promo", field: .title, isRegex: true)
        let f = ContentFilter(rules: [rule], blockedUsers: [])
        #expect(f.hides(title: "promo", author: "a"))
        #expect(!f.hides(title: String(repeating: "x", count: 40), author: "a"))
        #expect(f.slowRules.contains(rule))
        #expect(!f.hides(title: "promo", author: "a") && !f.hides(title: "promo2", author: "a"))
    }

    @Test func pasteShortcutIgnoresCapsLock() {
        #expect(PastedImages.isPasteShortcut(.command))
        #expect(PastedImages.isPasteShortcut([.command, .capsLock, .function]))
        #expect(!PastedImages.isPasteShortcut([.command, .shift]))
        #expect(!PastedImages.isPasteShortcut([.command, .option]))
    }

    @Test func blockRulesCountAsFiltering() {
        let model = FeedModel(source: FakeFeedSource(), defaults: defaults())
        model.contentFilter = ContentFilter(rules: [FilterRule(text: "aff", field: .title, isRegex: false)], blockedUsers: ["bad"])
        #expect(model.isFiltering && model.hasBlockRules)
        model.hidePromotion = true
        #expect(model.hasBlockRules)
    }
}

@MainActor
@Suite struct FeedBlockTests {
    private func settle(_ model: FeedModel) async {
        await yieldUntil { model.phase != .loading && model.phase != .loadingMore }
    }

    @Test func visibleItemsApplyRules() async {
        let src = FakeFeedSource()
        let model = FeedModel(source: src, defaults: defaults())
        model.reload()
        await yieldUntil { src.waiting == 1 }
        src.complete(items: [feedItem(1, "便宜 AFF"), feedItem(2, "正常"), feedItem(3, "推广帖", category: "promotion"),
                             feedItem(4, "置顶 aff", pinned: true), feedItem(5, "被屏蔽的人发的", author: "Bad")])
        await settle(model)
        #expect(model.visibleItems(keeping: nil).count == 5)
        model.contentFilter = ContentFilter(rules: [FilterRule(text: "aff", field: .title, isRegex: false)], blockedUsers: ["bad"])
        model.hidePromotion = true
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [2])
        #expect(model.visibleItems(keeping: 1).map(\.postId) == [1, 2])   // 正在看的保留
        model.search("x")                                                   // 搜索时不藏推广
        await yieldUntil { src.waiting == 1 }
        src.complete(items: [feedItem(3, "推广帖", category: "promotion")])
        await settle(model)
        #expect(model.visibleItems(keeping: nil).map(\.postId) == [3])
    }
}

// MARK: - 阅读页

@MainActor
@Suite struct ReaderOptionsTests {
    private func doc(_ floors: [ReaderFloor]) -> ReaderDocument {
        ReaderDocument(postId: 1, title: "t", categoryName: "c", opUid: 1, floors: floors)
    }

    private func floor(_ n: Int, name: String, html: String) -> ReaderFloor {
        ReaderFloor(floor: n, page: 1, uid: n == 0 ? 1 : 2, name: name, avatarPath: "", isOp: n == 0, timeText: "", html: html)
    }

    @Test func sizeClassAndBlockedFloors() {
        let d = doc([floor(0, name: "bad", html: "<p>主楼</p>"), floor(1, name: "Bad<x>", html: "<p>回复</p>"), floor(2, name: "ok", html: "<p>好</p>")])
        let html = ReaderHTML.document(d, dark: false, opOnly: false,
                                       options: .init(textSize: .large, isBlocked: { $0.lowercased().hasPrefix("bad") }))
        #expect(html.contains("class=\"light size-large\""))
        #expect(html.contains("<details class=\"blocked\"><summary>已屏蔽 Bad&lt;x&gt; 的回复（点开查看）</summary><p>回复</p></details>"))
        #expect(!html.contains("已屏蔽 bad 的回复"))                          // 主楼不折叠
        #expect(html.contains("<article class=\"post-content\"><p>好</p></article>"))
    }

    @Test func longCodeIsFolded() {
        let short = "<pre><code>" + Array(repeating: "x", count: 18).joined(separator: "\n") + "</code></pre>"
        let long = "<pre class=\"a\"><code>" + Array(repeating: "y", count: 19).joined(separator: "\n") + "</code></pre>"
        let out = ReaderHTML.foldLongCode("<p>前</p>" + short + long + "<p>后</p>")
        #expect(out == "<p>前</p>" + short + "<details class=\"code-fold\"><summary>代码 · 19 行（点开）</summary>" + long + "</details><p>后</p>")
        #expect(ReaderHTML.foldLongCode("<p>没有代码</p>") == "<p>没有代码</p>")
        // 18 行加结尾换行不算 19 行
        let trailing = "<pre><code>" + Array(repeating: "z", count: 18).joined(separator: "\n") + "\n</code></pre>"
        #expect(ReaderHTML.foldLongCode(trailing) == trailing)
        // 开头空行算一行：空行 + 18 行 = 19 行，要折叠
        let leading = "<pre><code>\n" + Array(repeating: "z", count: 18).joined(separator: "\n") + "</code></pre>"
        #expect(ReaderHTML.foldLongCode(leading).hasPrefix("<details class=\"code-fold\"><summary>代码 · 19 行"))
    }

    @Test func extendedLevel() {
        #expect(LevelProgress(coin: 10_000).level == 6 && LevelProgress(coin: 10_000).nextThreshold == nil)
        let ext = LevelProgress(coin: 10_000, extended: true)
        #expect(ext.level == 10 && ext.nextThreshold == 12_100)
        #expect(LevelProgress(coin: 1_000_000, extended: true).level == LevelProgress.extendedMaxLevel)
        #expect(LevelProgress(coin: 3_599, extended: true).level == 5)
    }
}

// MARK: - 导出

@MainActor
@Suite struct MarkdownExportTests {
    private let op = PostPage.Op(uid: 1, name: "op")

    @Test func documentScopesAndCleanup() {
        let comments = [mdComment(3, floor: 2, uid: 1, name: "op", markdown: "楼主补充"),
                        mdComment(1, floor: 0, uid: 1, name: "op", markdown: "主楼 \u{1B}[31m红\u{1B}[0m"),
                        mdComment(2, floor: 1, uid: 2, name: "u2", html: "<p>a &amp; b<br>c</p>"),
                        mdComment(4, floor: 3, uid: 3, name: "u3", blocked: true)]
        let now = Date(timeIntervalSince1970: 1_765_764_000)
        let main = MarkdownExport.document(title: "标题", postId: 9, category: "日常", op: op, comments: comments, scope: .main, truncated: false, now: now)
        #expect(main.hasPrefix("# 标题\n\n> 来源：https://www.nodeseek.com/post-9-1 · 版块：日常 · 楼主：op"))
        #expect(main.contains("## #0 op（楼主） · 2026-12-15 10:00\n\n主楼 红\n"))
        #expect(!main.contains("#1") && !main.contains("楼主补充"))
        let opOnly = MarkdownExport.document(title: "t", postId: 9, category: "", op: op, comments: comments, scope: .opOnly, truncated: true, now: now)
        #expect(opOnly.contains("楼主补充") && !opOnly.contains("u2") && opOnly.contains("只导出了前 100 页"))
        let all = MarkdownExport.document(title: "t", postId: 9, category: "", op: op, comments: comments, scope: .all, truncated: false, now: now)
        #expect(all.contains("a & b\nc") && all.contains("*该评论已被屏蔽*"))
        #expect(all.range(of: "#0")!.lowerBound < all.range(of: "#1")!.lowerBound)
        let indented = mdComment(9, floor: 0, uid: 1, name: "op", markdown: "\n    let x = 1\n    let y = 2\n")
        #expect(MarkdownExport.body(indented) == "    let x = 1\n    let y = 2")
    }

    @Test func fileNames() {
        #expect(MarkdownExport.fileName(title: "a/b:c?\n d", postId: 1) == "a b c d.md")
        #expect(MarkdownExport.fileName(title: " ..//.. ", postId: 7) == "post-7.md")
        #expect(MarkdownExport.fileName(title: String(repeating: "长", count: 100), postId: 1).count == 83)
    }

    private func page(_ n: Int, count: Int, comments: [Comment]) -> PostPage {
        PostPage(postId: 9, title: "t", category: "daily", categoryWord: "日常", page: n, pageCount: count, perPage: 10,
                 views: 0, locked: false, op: op, comments: comments, user: nil)
    }

    @Test func mainScopeReadsOnlyFirstPage() async {
        let src = FakePostSource()
        let model = ExportModel(source: src)
        var written: String?
        model.export(postId: 9, scope: .main, to: URL(fileURLWithPath: "/tmp/x.md"), write: { text, _ in written = text })
        await yieldUntil { src.waiting == 1 }
        src.complete(page(1, count: 5, comments: [mdComment(1, floor: 0, uid: 1, name: "op", markdown: "主楼")]))
        await yieldUntil { !model.isExporting }
        #expect(src.requests.map(\.page) == [1])
        #expect(written?.contains("主楼") == true && model.message?.hasPrefix("已导出") == true)
    }

    @Test func allPagesInOrderDedupedAndPageMismatchFails() async {
        let src = FakePostSource()
        let model = ExportModel(source: src)
        var written: String?
        model.export(postId: 9, scope: .all, to: URL(fileURLWithPath: "/tmp/x.md"), write: { text, _ in written = text })
        await yieldUntil { src.waiting == 1 }
        src.complete(page(1, count: 2, comments: [mdComment(1, floor: 0, uid: 1, name: "op", markdown: "主楼"),
                                                  mdComment(2, floor: 1, uid: 2, name: "u2", markdown: "一楼")]))
        await yieldUntil { src.waiting == 1 }
        src.complete(page(2, count: 2, comments: [mdComment(2, floor: 1, uid: 2, name: "u2", markdown: "一楼"),
                                                  mdComment(3, floor: 2, uid: 3, name: "u3", markdown: "二楼")]))
        await yieldUntil { !model.isExporting }
        #expect(src.requests.map(\.page) == [1, 2])
        #expect(written?.components(separatedBy: "一楼").count == 2)        // 去重
        #expect(written?.contains("二楼") == true)

        written = nil
        model.export(postId: 9, scope: .all, to: URL(fileURLWithPath: "/tmp/x.md"), write: { text, _ in written = text })
        await yieldUntil { src.waiting == 1 }
        src.complete(page(1, count: 3, comments: [mdComment(1, floor: 0, uid: 1, name: "op")]))
        await yieldUntil { src.waiting == 1 }
        src.complete(page(3, count: 3, comments: []))                       // 要第 2 页却回了第 3 页
        await yieldUntil { !model.isExporting }
        #expect(written == nil && model.message?.hasPrefix("导出失败") == true)
    }

    @Test func sessionChangeOrCancelWritesNothing() async {
        let src = FakePostSource()
        let model = ExportModel(source: src)
        var session = 1
        model.sessionProvider = { session }
        var written = false
        model.export(postId: 9, scope: .main, to: URL(fileURLWithPath: "/tmp/x.md"), write: { _, _ in written = true })
        await yieldUntil { src.waiting == 1 }
        session = 2                                                          // 换号
        src.complete(page(1, count: 1, comments: [mdComment(1, floor: 0, uid: 1, name: "op")]))
        for _ in 0..<20 { await Task.yield() }
        #expect(!written && model.message == nil)

        session = 3
        model.export(postId: 9, scope: .main, to: URL(fileURLWithPath: "/tmp/x.md"), write: { _, _ in written = true })
        await yieldUntil { src.waiting == 1 }
        model.cancel()
        #expect(!model.isExporting)
        for _ in 0..<20 { await Task.yield() }
        #expect(!written)
    }
}

// MARK: - 自动签到

@MainActor
@Suite struct AutoCheckInTests {
    @Test func ledgerTriesOncePerAccountPerDay() {
        var ledger = AutoCheckInLedger()
        let day1 = Date(timeIntervalSince1970: 1_765_764_000)           // 北京 12-15 10:00
        let day2 = day1.addingTimeInterval(86_400)
        var calls = 0
        func run(_ enabled: Bool, _ uid: Int?, done: Bool = false, _ now: Date, accept: Bool = true) -> Bool {
            ledger.run(enabled: enabled, uid: uid, isDoneToday: done, now: now) { calls += 1; return accept }
        }
        var results: [Bool] = []
        results.append(run(false, 7, day1))
        results.append(run(true, nil, day1))
        results.append(run(true, 7, done: true, day1))
        #expect(calls == 0)
        results.append(run(true, 7, day1, accept: false))              // 忙：不记
        results.append(run(true, 7, day1))
        results.append(run(true, 7, day1))                             // 同日不再试
        results.append(run(true, 8, day1))                             // 别的账号
        results.append(run(true, 7, day2))                             // 第二天
        #expect(results == [false, false, false, false, true, false, true, true])
        #expect(calls == 4)
    }

    @Test func checkInReportsBusyAndAutoCanBeCancelled() async {
        let src = FakeAccountSource()
        let model = AccountModel(source: src, defaults: defaults())
        let accepted = model.checkIn(random: true, uid: 7, stillWanted: { true })
        let busy = model.checkIn(random: true, uid: 7)                  // 忙
        #expect(accepted && !busy)
        model.cancelAutoCheckIn()                                         // 还没发出：不再发
        for _ in 0..<20 { await Task.yield() }
        #expect(src.checkIns.isEmpty && !model.isCheckingIn)

        // 发出前开关已关
        let acceptedAgain = model.checkIn(random: true, uid: 7, stillWanted: { false })
        #expect(acceptedAgain)
        for _ in 0..<20 { await Task.yield() }
        #expect(src.checkIns.isEmpty)

        model.checkIn(random: true, uid: 7, stillWanted: { true })
        await yieldUntil { src.waiting == 1 }
        model.cancelAutoCheckIn()                                         // 已发出：结果作废
        src.finish(.success(.done(gain: 5, current: 10)))
        for _ in 0..<20 { await Task.yield() }
        #expect(!model.isCheckedInToday(uid: 7) && model.checkInMessage == nil)

        model.checkIn(random: false, uid: 7)                              // 手动的不受取消影响
        await yieldUntil { src.waiting == 1 }
        model.cancelAutoCheckIn()
        #expect(model.isCheckingIn)
        src.finish(.success(.alreadyDone))
        await yieldUntil { !model.isCheckingIn }
        #expect(model.isCheckedInToday(uid: 7))
    }
}

// MARK: - 粘贴图片

@MainActor
@Suite struct PasteTests {
    private func board() -> NSPasteboard { NSPasteboard(name: .init("NodeDeskTests-\(UUID().uuidString)")) }

    private func tinyPNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    @Test func recognizesClipboardContents() {
        let png = tinyPNG()
        let pb = board()
        pb.clearContents()
        pb.setData(png, forType: .png)
        #expect(PastedImages.read(pb) == .image(png))

        pb.clearContents()
        pb.setString("文字", forType: .string)
        #expect(PastedImages.read(pb) == nil)

        pb.clearContents()                                               // 文字 + 图片：按文字粘贴
        pb.declareTypes([.string, .png], owner: nil)
        pb.setString("网页片段", forType: .string)
        pb.setData(png, forType: .png)
        #expect(PastedImages.read(pb) == nil)

        let img = URL(fileURLWithPath: "/tmp/a.PNG"), doc = URL(fileURLWithPath: "/tmp/b.pdf")
        pb.clearContents()
        pb.writeObjects([img as NSURL])
        #expect(PastedImages.read(pb) == .files([img]))
        pb.clearContents()
        pb.writeObjects([img as NSURL, doc as NSURL])                    // 混了别的文件：不拦
        #expect(PastedImages.read(pb) == nil)
        pb.releaseGlobally()
    }

    @Test func encodesForUpload() throws {
        let png = tinyPNG()
        #expect(try PastedImages.encode(png, name: "p").get() == UploadFile(name: "p.png", mime: "image/png", data: png))
        let tiff = try #require(NSBitmapImageRep(data: png)?.tiffRepresentation)
        let converted = try PastedImages.encode(tiff, name: "p").get()
        #expect(converted.mime == "image/png" && converted.data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(throws: UploadError.unreadable("p.png")) { try PastedImages.encode(Data("junk".utf8), name: "p").get() }
        let brokenPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("not really a png".utf8)
        #expect(throws: UploadError.unreadable("p.png")) { try PastedImages.encode(brokenPNG, name: "p").get() }
        // 头部完好、尾部被截断：不原样上传，重新编码成完整的 PNG
        let truncated = Data(png.prefix(png.count - 16))
        let reencoded = try PastedImages.encode(truncated, name: "p").get()
        #expect(reencoded.data != truncated && reencoded.data.suffix(12).elementsEqual(PastedImages.pngTrailer))
        // 只看头部尺寸就拒绝，不解码
        #expect(throws: UploadError.tooLarge("p.png")) { try PastedImages.encode(png, name: "p", maxPixels: 3).get() }
        #expect(ImageInsertFormat.url.text(for: URL(string: "https://i.example/a.png")!) == "https://i.example/a.png")
        #expect(ImageInsertFormat.markdown.text(for: URL(string: "https://i.example/a.png")!) == "![image](https://i.example/a.png)")
    }
}

@MainActor
@Suite struct MessageDraftTests {
    @Test func sendingClearsDraftAndBumpsGeneration() async throws {
        let src = FakeInboxSource()
        let model = InboxModel(source: src)
        model.drafts[7] = "hi"
        let before = model.draftGeneration[7]
        try await model.send("hi", to: 7)
        #expect(model.drafts[7] == nil && model.draftGeneration[7] != before)
        model.drafts[7] = "new"                                         // 发送期间改过的草稿保留，代次不变
        let kept = model.draftGeneration[7]
        try await model.send("old", to: 7)
        #expect(model.drafts[7] == "new" && model.draftGeneration[7] == kept)
    }
}
