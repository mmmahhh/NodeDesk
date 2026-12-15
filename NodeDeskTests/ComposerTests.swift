import Foundation
import Testing
@testable import NodeDesk

@MainActor
@Suite struct MarkdownPreviewTests {
    private func html(_ md: String) -> String { MarkdownPreview.html(md) }

    @Test func pollEmbedShowsPlaceholderCard() {
        let out = html(" nsapp://vote?id=3749 ")
        #expect(out.contains("class=\"nd-poll\"") && out.contains("投票 #3749") && !out.contains("nsapp://"))
        #expect(html("`nsapp://vote?id=1`").contains("<code>nsapp://vote?id=1</code>"))   // 代码里不转
        #expect(html("nsapp://vote?id=abc").contains("nsapp://vote?id=abc"))
    }

    @Test func blocks() {
        #expect(html("# 标题\n正文一\n正文二\n\n第二段") == "<h1>标题</h1>\n<p>正文一<br>正文二</p>\n<p>第二段</p>")
        #expect(html("- a\n- b\n1. c") == "<ul><li>a</li><li>b</li></ul>\n<ol><li>c</li></ol>")
        #expect(html("> 引用 **粗**\n> 第二行") == "<blockquote><p>引用 <strong>粗</strong><br>第二行</p></blockquote>")
        #expect(html("---") == "<hr>")
        #expect(html("```\n**不解析** <b>\n```") == "<pre><code>**不解析** &lt;b&gt;</code></pre>")
        #expect(html("```\n没闭合") == "<pre><code>没闭合</code></pre>")
    }

    @Test func inlineFormatting() {
        #expect(MarkdownPreview.inline("**粗** *斜* ~~删~~ `a*b*`") == "<strong>粗</strong> <em>斜</em> <del>删</del> <code>a*b*</code>")
        #expect(MarkdownPreview.inline("2*3*4") == "2*3*4")
        #expect(MarkdownPreview.inline(":nosuchsticker:") == ":nosuchsticker:")
    }

    @Test func escapesEverything() {
        #expect(html("<script>alert(1)</script>") == "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>")
        #expect(html("<img src=x onerror=alert(1)>") == "<p>&lt;img src=x onerror=alert(1)&gt;</p>")
        #expect(MarkdownPreview.inline("a & \"b\" 'c'") == "a &amp; &quot;b&quot; &#39;c&#39;")
        // 组合字符和 < / " 并成一个字素时也要转义（按 scalar 比，避免 String 的字素比较掩盖问题）
        let meta = html("\u{0600}<meta http-equiv=refresh content=0;url=https://x.invalid \u{0600}>")
        #expect(meta.utf8.filter { $0 == UInt8(ascii: "<") }.count == 2)          // 只剩 <p> 和 </p>
        let alt = MarkdownPreview.inline("![a\"\u{0301} onerror=x](https://i.com/p.png)")
        #expect(Array(alt.unicodeScalars) == Array("<img src=\"https://i.com/p.png\" alt=\"a&quot;\u{0301} onerror=x\">".unicodeScalars))
    }

    @Test func linksAndImages() {
        #expect(MarkdownPreview.inline("[站](https://a.com/x?a=1&b=2)") == "<a href=\"https://a.com/x?a=1&amp;b=2\">站</a>")
        #expect(MarkdownPreview.inline("[x](HTTP://A.com)") == "<a href=\"HTTP://A.com\">x</a>")
        #expect(MarkdownPreview.inline("[x](javascript:alert(1))") == "[x](javascript:alert(1))")
        #expect(MarkdownPreview.inline("[x](JavaScript:alert(1))") == "[x](JavaScript:alert(1))")
        // 引号进不了属性
        #expect(MarkdownPreview.inline("[x](https://a.com/\"onmouseover=alert(1))")
                == "<a href=\"https://a.com/&quot;onmouseover=alert(1\">x</a>)")
        #expect(MarkdownPreview.inline("![a\"b](https://i.com/p.png)") == "<img src=\"https://i.com/p.png\" alt=\"a&quot;b\">")
        // http 图片 CSP 不让加载：按文字显示
        #expect(MarkdownPreview.inline("![a](http://i.com/p.png)") == "![a](http://i.com/p.png)")
        // URL 里的 ** 和 :xx: 不会被插进标签
        #expect(MarkdownPreview.inline("[x](https://a.com/**b**/:ac01:)") == "<a href=\"https://a.com/**b**/:ac01:\">x</a>")
        // 链接包图片：图片照常显示，外层不生成指向图片的链接
        #expect(MarkdownPreview.inline("[![a](https://i.com/p.png)](https://l.com)")
                == "[<img src=\"https://i.com/p.png\" alt=\"a\">](https://l.com)")
        // 链接文字里的格式照常
        #expect(MarkdownPreview.inline("[**粗**](https://a.com)") == "<a href=\"https://a.com\"><strong>粗</strong></a>")
    }

    @Test func stickers() throws {
        let group = try #require(StickerGroup.all.first)
        let file = try #require(group.files.first)
        let code = group.code(file)
        let out = MarkdownPreview.inline("hi \(code)")
        #expect(out.hasPrefix("hi <img class=\"sticker\" src=\"https://www.nodeseek.com/static/image/sticker/"))
        #expect(out.contains("alt=\"\(code)\""))
    }
}

@MainActor
@Suite struct ReadLimitTests {
    @Test func options() {
        func ranks(_ level: Int?) -> [Int] { ReadLimit.options(myLevel: level).map(\.rank) }
        #expect(ranks(nil) == [0, 255])
        #expect(ranks(-3) == [0, 255])
        #expect(ranks(0) == [0, 255])
        #expect(ranks(1) == [0, 1, 255])
        #expect(ranks(20) == [0] + Array(1...20) + [255])
        #expect(ranks(21) == ranks(20) && ranks(999) == ranks(20))
        #expect(ReadLimit.options(myLevel: 2).map(\.title) == ["公开", "Lv1", "Lv2", "私有"])
        // 草稿里的限制即使等级资料还没到也要列出来
        #expect(ReadLimit.options(myLevel: nil, current: 3).map(\.rank) == [0, 3, 255])
        #expect(ReadLimit.options(myLevel: 2, current: 5).map(\.rank) == [0, 1, 2, 5, 255])
        #expect(ReadLimit.options(myLevel: 4, current: 2).map(\.rank) == [0, 1, 2, 3, 4, 255])
        #expect(ReadLimit.options(myLevel: 1, current: 300).map(\.rank) == [0, 1, 255])
    }

    @Test func validity() {
        for ok in [0, 1, 20, 255] { #expect(ReadLimit.isValid(ok)) }
        for bad in [-1, 21, 254, 256] { #expect(!ReadLimit.isValid(bad)) }
    }
}

@MainActor
@Suite struct ComposeDraftTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "ComposeDraftTests-\(UUID().uuidString)")! }

    @Test func savesPerOwnerAndRestores() {
        let d = defaults()
        let a = ComposeModel(source: FakeNewPostSource(), defaults: d)
        a.title = "访客时不存"
        #expect(d.object(forKey: ComposeModel.DraftKey.title) == nil)
        a.clear()
        a.setOwner(7)
        a.category = "tech"
        a.title = "标题"
        a.content = "正文"
        a.rank = 255
        let again = ComposeModel(source: FakeNewPostSource(), defaults: d)
        #expect(again.title.isEmpty)                          // 身份没确认前不读
        again.setOwner(7)
        #expect(again.title == "标题" && again.content == "正文" && again.category == "tech" && again.rank == 255)
    }

    @Test func otherAccountNeverSeesDraft() {
        let d = defaults()
        let a = ComposeModel(source: FakeNewPostSource(), defaults: d)
        a.setOwner(7)
        a.title = "A 的草稿"
        let b = ComposeModel(source: FakeNewPostSource(), defaults: d)
        b.setOwner(8)
        #expect(b.title.isEmpty && d.object(forKey: ComposeModel.DraftKey.title) == nil)

        a.setOwner(nil)                                       // 变访客：清内存
        #expect(a.title.isEmpty)
        a.setOwner(7)
        #expect(a.title.isEmpty)                              // 存档已被 B 删掉

        a.title = "又写了"
        a.setOwner(9)                                         // 直接换号
        #expect(a.title.isEmpty && d.object(forKey: ComposeModel.DraftKey.title) == nil)
    }

    @Test func clearAndResetDeleteStorage() {
        let d = defaults()
        let m = ComposeModel(source: FakeNewPostSource(), defaults: d)
        m.setOwner(7)
        m.title = "t"
        m.content = "c"
        m.clear()
        #expect(d.object(forKey: ComposeModel.DraftKey.content) == nil)
        m.title = "t2"
        m.reset()
        let again = ComposeModel(source: FakeNewPostSource(), defaults: d)
        again.setOwner(7)
        #expect(again.title.isEmpty)
        d.set(7, forKey: ComposeModel.DraftKey.owner)         // 存档里的 rank 坏了：回到公开
        d.set("x", forKey: ComposeModel.DraftKey.title)
        d.set(300, forKey: ComposeModel.DraftKey.rank)
        let bad = ComposeModel(source: FakeNewPostSource(), defaults: d)
        bad.setOwner(7)
        #expect(bad.title == "x" && bad.rank == ReadLimit.publicRank)
    }

    @Test func switchingAccountDropsPendingPost() async {
        let src = FakeNewPostSource()
        let m = ComposeModel(source: src, defaults: defaults())
        m.setOwner(7)
        m.category = ComposeModel.paidCategory
        m.title = "t"
        m.content = "c"
        m.submit { _ in }
        #expect(m.paidConfirm != nil)
        let serial = m.draftSerial
        m.setOwner(8)                                         // 没确认就换号
        #expect(m.paidConfirm == nil && m.draftSerial != serial && m.title.isEmpty)
        m.confirmPaid { _ in }
        for _ in 0..<20 { await Task.yield() }
        #expect(src.posts.isEmpty)

        let gate = Gate()                                     // 已经在发：换号后结果作废，不清新账号的草稿
        src.gate = gate
        m.category = "daily"
        m.title = "t2"
        m.content = "c2"
        m.submit { _ in Issue.record("旧账号的发帖回调不该执行") }
        await yieldUntil { gate.waiting == 1 }               // 请求已经在路上
        m.setOwner(9)
        #expect(!m.isSending)
        m.title = "新账号的"
        gate.openNext()
        for _ in 0..<20 { await Task.yield() }
        #expect(m.title == "新账号的")
    }

    @Test func inFlightResultIgnoredAfterSwitchingBack() async {
        let src = FakeNewPostSource()
        let gate = Gate()
        src.inFlightGate = gate
        let m = ComposeModel(source: src, defaults: defaults())
        m.setOwner(7)
        m.category = "daily"
        m.title = "t"
        m.content = "c"
        m.submit { _ in Issue.record("换过号的发帖回调不该执行") }
        await yieldUntil { gate.waiting == 1 }
        #expect(src.sent == 1)                               // 已经发出去了
        m.setOwner(8)
        m.setOwner(7)                                         // A→B→A
        m.title = "t"
        m.content = "c"                                       // 重新输入了同样的内容
        gate.openNext()
        for _ in 0..<20 { await Task.yield() }
        #expect(m.title == "t" && m.content == "c")          // 旧结果没把新草稿清掉
    }

    @Test func editsDuringSendKeepDraft() async {
        let src = FakeNewPostSource()
        let gate = Gate()
        src.gate = gate
        let m = ComposeModel(source: src, defaults: defaults())
        m.setOwner(7)
        m.title = "t"
        m.content = "c"
        var posted = 0
        m.submit { _ in posted += 1 }
        await yieldUntil { gate.waiting == 1 }
        m.rank = 255                                          // 发送途中只改了阅读限制
        gate.openNext()
        await yieldUntil { posted == 1 }
        #expect(m.title == "t" && m.rank == 255)
    }

    @Test func rankGoesIntoRequest() async {
        let src = FakeNewPostSource()
        let m = ComposeModel(source: src, defaults: defaults())
        m.setOwner(7)
        m.title = "t"
        m.content = "c"
        m.rank = 3
        m.submit { _ in }
        await yieldUntil { src.ranks.count == 1 }
        #expect(src.ranks == [3])
    }
}

@MainActor
@Suite struct PollModelTests {
    @MainActor final class FakeCreate {
        let gate = Gate()
        var calls = 0
        var result: Result<Int, Error> = .success(42)
        func create(_ draft: PollDraft) async throws -> Int {
            calls += 1
            try? await gate.wait()
            return try result.get()
        }
    }

    @MainActor final class Ref<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    let draft = PollDraft(title: "t", items: ["a", "b"])

    private func make(_ fake: FakeCreate, session: @escaping @MainActor () -> Int = { 1 }) -> PollModel {
        let m = PollModel(create: { try await fake.create($0) })
        m.sessionProvider = session
        return m
    }

    private func run(_ m: PollModel, _ fake: FakeCreate, editor: String = "e", valid: @escaping @MainActor () -> Bool = { true },
                     insert: @escaping @MainActor (String) -> Void = { _ in }) async {
        m.submit(draft, editor: editor, isStillValid: valid, insert: insert, onInserted: {})
        await yieldUntil { fake.gate.waiting == 1 }
        fake.gate.openNext()
        await yieldUntil { !m.isCreating }
    }

    @Test func insertsOnceOnSuccess() async {
        let fake = FakeCreate()
        let m = make(fake)
        var inserted: [String] = [], done = 0
        m.submit(draft, editor: "e", isStillValid: { true }, insert: { inserted.append($0) }, onInserted: { done += 1 })
        m.submit(draft, editor: "e", isStillValid: { true }, insert: { inserted.append($0) }, onInserted: { done += 1 })  // 连点
        await yieldUntil { fake.gate.waiting == 1 }
        fake.gate.openNext()
        await yieldUntil { !m.isCreating }
        #expect(fake.calls == 1 && inserted == [" nsapp://vote?id=42 "] && done == 1 && m.outcomes.isEmpty)
    }

    @Test func staleOrCancelledSendsNothing() async {
        let fake = FakeCreate()
        let m = make(fake)
        m.submit(draft, editor: "e", isStillValid: { false }, insert: { _ in Issue.record("不该插入") }, onInserted: {})
        m.submit(PollDraft(), editor: "e", isStillValid: { true }, insert: { _ in }, onInserted: {})   // 校验不过
        m.submit(draft, editor: "e", isStillValid: { true }, insert: { _ in Issue.record("不该插入") }, onInserted: {})
        m.cancel()                                             // 任务开始前换号
        for _ in 0..<10 { await Task.yield() }
        #expect(fake.calls == 0 && !m.isCreating && m.outcomes.isEmpty)
    }

    @Test func lateResultAfterCancelIsDropped() async {
        let fake = FakeCreate()
        let m = make(fake)
        m.submit(draft, editor: "e", isStillValid: { true }, insert: { _ in Issue.record("不该插入") }, onInserted: {})
        await yieldUntil { fake.gate.waiting == 1 }
        m.cancel()
        var inserted = 0
        m.submit(draft, editor: "e2", isStillValid: { true }, insert: { _ in inserted += 1 }, onInserted: {})
        await yieldUntil { fake.gate.waiting == 2 }
        fake.gate.openNext()                                   // 旧的先回来：不改新任务的状态
        for _ in 0..<10 { await Task.yield() }
        #expect(m.creating == "e2")
        fake.gate.openNext()
        await yieldUntil { !m.isCreating }
        #expect(inserted == 1)
    }

    @Test func sessionChangeAndEditorChange() async {
        let fake = FakeCreate()
        let session = Ref(1)
        let m = make(fake, session: { session.value })
        m.submit(draft, editor: "e", isStillValid: { true }, insert: { _ in Issue.record("不该插入") }, onInserted: {})
        await yieldUntil { fake.gate.waiting == 1 }
        session.value = 2
        fake.gate.openNext()
        await yieldUntil { !m.isCreating }
        #expect(m.outcomes.isEmpty)
        let valid = Ref(true)
        m.submit(draft, editor: "e", isStillValid: { valid.value }, insert: { _ in Issue.record("不该插入") }, onInserted: {})
        await yieldUntil { fake.gate.waiting == 1 }
        valid.value = false                                    // 发出去后草稿清了 / 切帖了
        fake.gate.openNext()
        await yieldUntil { !m.isCreating }
        #expect(m.outcomes["e"] == .orphaned(id: 42))
        #expect(m.message(for: "e")?.text.contains("nsapp://vote?id=42") == true && m.message(for: "other") == nil)
    }

    @Test func failureKindsAndPerEditorOutcomes() async {
        #expect(PollModel.outcome(for: PollRejected(message: "太频繁")) == .failed("太频繁"))
        #expect(PollModel.outcome(for: SiteError.notLoggedIn) == .failed("请先登录"))
        #expect(PollModel.outcome(for: SiteError.network("请求超时")) == .unknown)
        #expect(PollModel.outcome(for: SiteError.structureChanged) == .unknown)
        #expect(PollModel.outcome(for: SiteError.bridgeUnavailable) == .unknown)   // 可能发生在请求发出之后
        let fake = FakeCreate()
        fake.result = .failure(SiteError.bridgeUnavailable)
        let m = make(fake)
        await run(m, fake, editor: "A")
        #expect(m.isUnknown(for: "A") && m.message(for: "A")?.isWarning == true)
        fake.result = .success(7)
        var inserted = 0
        await run(m, fake, editor: "B", insert: { _ in inserted += 1 })
        #expect(inserted == 1 && m.isUnknown(for: "A") && m.message(for: "B") == nil)   // B 不冲掉 A
        m.cancel()
        #expect(m.outcomes.isEmpty)
    }
}
