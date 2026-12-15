import Foundation
import Testing
@testable import NodeDesk

/// 离线桩：记录请求，按 handler 返回；3xx 走真正的跳转回调，验证客户端拒绝跳转。
/// URLProtocol 回调在别的线程，共享状态用锁保护；用到它的套件都放在 UploadStubTests 下串行执行。
final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _requests: [URLRequest] = []
    nonisolated(unsafe) private static var _handler: @Sendable (URLRequest) -> (Int, [String: String], Data) = { _ in (200, [:], Data()) }

    static var requests: [URLRequest] {
        get { lock.withLock { _requests } }
        set { lock.withLock { _requests = newValue } }
    }

    static var handler: @Sendable (URLRequest) -> (Int, [String: String], Data) {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self._requests.append(request) }
        let (status, headers, body) = Self.handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        if (300..<400).contains(status), let location = headers["Location"], let url = URL(string: location) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: url), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func client() -> NodeImageClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return NodeImageClient(configuration: config)
    }
}

/// 等真实的后台读取 / URLSession 回调：按时间等，最多 5 秒
@MainActor
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

private let png = UploadFile(name: "a.png", mime: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))

/// 共享 StubProtocol 的套件都在这里，整体串行
@Suite(.serialized) struct UploadStubTests {

@Suite struct NodeImageClientTests {
    init() { StubProtocol.requests = [] }

    @Test func uploadSendsKeyAndParsesLink() async throws {
        StubProtocol.handler = { _ in (200, [:], Data(#"{"success":true,"links":{"direct":"https://cdn.nodeimage.com/i/x.png"}}"#.utf8)) }
        let url = try await StubProtocol.client().upload(png, key: "k1")
        #expect(url.absoluteString == "https://cdn.nodeimage.com/i/x.png")
        let r = try #require(StubProtocol.requests.first)
        #expect(r.url == NodeImageClient.endpoint)
        #expect(r.httpMethod == "POST")
        #expect(r.value(forHTTPHeaderField: "X-API-Key") == "k1")
        #expect(r.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(r.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
    }

    @Test(arguments: [301, 302, 307, 308])
    func redirectsAreRefused(status: Int) async {
        StubProtocol.handler = { _ in (status, ["Location": "https://evil.example/steal"], Data()) }
        await #expect(throws: UploadError.redirected) { _ = try await StubProtocol.client().upload(png, key: "k1") }
        #expect(StubProtocol.requests.count == 1)
        #expect(StubProtocol.requests.allSatisfy { $0.url?.host == "api.nodeimage.com" })
    }

    @Test func responseShapes() throws {
        func parse(_ json: String, status: Int = 200) throws -> String {
            try NodeImageClient.imageURL(from: Data(json.utf8), status: status).absoluteString
        }
        #expect(try parse(#"{"url":"https://a.com/1.png"}"#) == "https://a.com/1.png")
        #expect(try parse(#"{"data":{"url":"https://a.com/2.png"}}"#) == "https://a.com/2.png")
        #expect(try parse(#"{"links":{"url":"https://a.com/3.png"}}"#) == "https://a.com/3.png")
        #expect(throws: UploadError.badResponse) { try parse(#"{"url":"http://a.com/1.png"}"#) }      // 非 https
        #expect(throws: UploadError.badResponse) { try parse(#"{"url":"javascript:alert(1)"}"#) }
        #expect(throws: UploadError.server("Invalid API key")) { try parse(#"{"success":false,"message":"Invalid API key"}"#, status: 401) }
        #expect(throws: UploadError.server("HTTP 500")) { try parse("oops", status: 500) }
        // 失败响应带了链接也不算成功
        #expect(throws: UploadError.server("bad key")) { try parse(#"{"message":"bad key","url":"https://a.com/x.png"}"#, status: 401) }
        #expect(throws: UploadError.server("quota")) { try parse(#"{"success":false,"message":"quota","url":"https://a.com/x.png"}"#) }
    }

    @Test func multipartBody() {
        let body = String(decoding: NodeImageClient.multipart(
            UploadFile(name: "a\"b\r\n.png", mime: "image/png", data: Data("PNG".utf8)), boundary: "B"), as: UTF8.self)
        #expect(body == "--B\r\nContent-Disposition: form-data; name=\"image\"; filename=\"a_b.png\"\r\nContent-Type: image/png\r\n\r\nPNG\r\n--B--\r\n")
    }
}

@MainActor
@Suite struct ImageUploadModelTests {
    init() {
        StubProtocol.requests = []
        StubProtocol.handler = { _ in (200, [:], Data(#"{"url":"https://cdn.nodeimage.com/x.png"}"#.utf8)) }
    }

    private func tempImage(_ name: String = "t.png", bytes: Int = 8) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nodedesk-\(UUID().uuidString)-\(name)")
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    @Test func insertsLinkWhenStillValid() async throws {
        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        var inserted: [String] = []
        model.upload([try tempImage()], editor: "e", isStillValid: { true }, insert: { inserted.append($0) })
        #expect(model.isUploading("e"))
        await waitUntil { !model.isUploading("e") }
        #expect(inserted == ["![image](https://cdn.nodeimage.com/x.png)"])
    }

    @Test func lateResultAfterDraftChangeIsDropped() async throws {
        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        final class Flag { var valid = true }
        let flag = Flag()
        var inserted: [String] = []
        model.upload([try tempImage()], editor: "e", isStillValid: { flag.valid }, insert: { inserted.append($0) })
        flag.valid = false                 // 发送成功清稿 / 切了编辑目标
        await waitUntil { !model.isUploading("e") }
        #expect(inserted.isEmpty)
    }

    @Test func cancelAllStopsUploads() async throws {
        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        var inserted: [String] = []
        model.upload([try tempImage(), try tempImage()], editor: "e", isStillValid: { true }, insert: { inserted.append($0) })
        model.cancelAll()                  // 退出登录
        for _ in 0..<50 { await Task.yield() }
        #expect(!model.isUploading("e"))
        #expect(inserted.isEmpty)
    }

    @Test func limitsAndKey() async throws {
        let noKey = ImageUploadModel(client: StubProtocol.client(), key: { nil })
        noKey.upload([try tempImage()], editor: "e", isStillValid: { true }, insert: { _ in })
        #expect(noKey.error == UploadError.noKey.localizedDescription)

        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        model.upload([try tempImage(bytes: NodeImageClient.maxBytes + 1)], editor: "e", isStillValid: { true }, insert: { _ in })
        await waitUntil { !model.isUploading("e") }
        #expect(model.error?.contains("超过") == true)
        model.upload(try (0..<10).map { _ in try tempImage() }, editor: "e", isStillValid: { true }, insert: { _ in })
        await waitUntil { !model.isUploading("e") }
        #expect(model.error == UploadError.tooMany.localizedDescription)
        model.upload([try tempImage("x.bmp")], editor: "e", isStillValid: { true }, insert: { _ in })
        await waitUntil { !model.isUploading("e") }
        #expect(model.error?.contains("不是支持的图片格式") == true)
        #expect(StubProtocol.requests.isEmpty)   // 超限的都没发出
    }

    @Test func badFileDoesNotStopGoodOnes() async throws {
        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        var inserted: [String] = []
        let files = [try tempImage("a.png"), try tempImage("big.png", bytes: NodeImageClient.maxBytes + 1), try tempImage("b.gif")]
        model.upload(files, editor: "e", isStillValid: { true }, insert: { inserted.append($0) })
        await waitUntil { !model.isUploading("e") }
        #expect(inserted.count == 2)
        #expect(model.error?.contains("big.png") == true)
        #expect(StubProtocol.requests.count == 2)
    }

    @Test func cancelledBatchDoesNotClobberNewBatch() async throws {
        // 上传请求故意放慢：新批次在旧批次收尾时一定还在传
        StubProtocol.handler = { _ in
            Thread.sleep(forTimeInterval: 0.5)
            return (200, [:], Data(#"{"url":"https://cdn.nodeimage.com/x.png"}"#.utf8))
        }
        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        var oldInserted = 0, newInserted = 0
        model.upload([try tempImage()], editor: "e", isStillValid: { true }, insert: { _ in oldInserted += 1 })
        model.cancelAll()
        model.upload([try tempImage(), try tempImage()], editor: "e", isStillValid: { true }, insert: { _ in newInserted += 1 })
        #expect(model.isUploading("e"))
        try await Task.sleep(for: .milliseconds(200))       // 旧批次读完文件、发现被取消、跑完收尾
        #expect(model.isUploading("e"))
        await waitUntil { !model.isUploading("e") }
        #expect(oldInserted == 0)
        #expect(newInserted == 2)
    }

    @Test func specialFilesAreRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nodedesk-dir-\(UUID().uuidString).png")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case .failure(.unreadable) = UploadFile.readOne(dir) else { Issue.record("目录不该被当成图片"); return }
    }
}

/// 第三方管理记录索引：只发 uid/mode/page/per_page，不带 cookie，拒绝跳转，返回当不可信输入
@MainActor
@Suite struct RulingIndexClientTests {
    init() { StubProtocol.requests = [] }

    private func client() -> RulingIndexClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return RulingIndexClient(configuration: config)
    }

    private static let sample = #"""
        {"success":true,"data":[{"id":31509,"request":"{\"target\":{\"id\":221999},\"postSummary\":{\"locked\":true}}",
          "admin_member_id":1,"admin_member_name":"Lloyd","target_member_id":1,"target_member_name":"Lloyd",
          "post_id":16700,"comment_id":221999,"floor_index":0,"created_at":"2026-08-24T15:29:48.000Z"}],
         "exactCount":13,"relatedCount":138,"total":13,"page":1,"perPage":20,"totalPages":1,
         "index":{"totalRecords":35206,"backfillComplete":true,"coveragePct":100}}
        """#

    @Test func querySendsOnlyUidModePage() async throws {
        let body = Data(Self.sample.utf8)
        StubProtocol.handler = { _ in (200, [:], body) }
        let page = try await client().query(uid: 30820, mode: .related, page: 2)
        let r = try #require(StubProtocol.requests.first)
        #expect(r.url?.absoluteString == "https://nsrule.bulo.top/api/ruling?uid=30820&mode=related&page=2&per_page=20")
        #expect(r.value(forHTTPHeaderField: "Cookie") == nil && r.value(forHTTPHeaderField: "Referer") == nil)
        #expect(page.exactCount == 13 && page.relatedCount == 138 && page.indexTotal == 35206 && page.indexComplete)
        #expect(page.records == [RulingRecord(id: 31509, targetUid: 1, targetName: "Lloyd", adminUid: 1, adminName: "Lloyd",
                                              postId: 16700, floor: 0, request: #"{"target":{"id":221999},"postSummary":{"locked":true}}"#,
                                              createdAt: "2026-08-24T15:29:48.000Z")])
        for (uid, p) in [(0, 1), (-3, 1), (5, 0), (5, 1001)] {
            await #expect(throws: SiteError.badPath) { _ = try await client().query(uid: uid, mode: .exact, page: p) }
        }
        #expect(StubProtocol.requests.count == 1)              // 非法参数不发请求
    }

    @Test func errorsAndRedirect() async throws {
        let cases: [(Int, [String: String], String, String)] = [
            (429, [:], "{}", "查询过于频繁，请稍后再试"),
            (500, [:], "{}", "管理记录服务响应异常（HTTP 500）"),
            (302, ["Location": "https://evil.example/x"], "", "管理记录服务响应异常（HTTP 302）"),
            (200, [:], "<html>", "管理记录服务返回格式异常"),
            (200, [:], #"{"success":false,"message":"维护中"}"#, "维护中"),
            (200, [:], #"{"success":false}"#, "查询管理记录失败"),
        ]
        for (status, headers, body, message) in cases {
            StubProtocol.handler = { _ in (status, headers, Data(body.utf8)) }
            await #expect(throws: RulingIndexClient.Failure(message: message, isRateLimited: status == 429)) {
                _ = try await client().query(uid: 1, mode: .exact, page: 1)
            }
        }
        #expect(StubProtocol.requests.allSatisfy { $0.url?.host == "nsrule.bulo.top" })   // 跳转没跟
        #expect(StubProtocol.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
        StubProtocol.handler = { _ in (200, [:], Data(count: RulingIndexClient.maxBytes + 1)) }
        await #expect(throws: RulingIndexClient.Failure(message: RulingIndexClient.tooLarge)) {
            _ = try await client().query(uid: 1, mode: .exact, page: 1)
        }
    }
}

}

@Suite struct KeychainTests {
    @Test func writeReadDelete() {
        let item = KeychainItem(service: "app.nodedesk.tests.\(UUID().uuidString)", account: "k")
        defer { item.delete() }
        #expect(item.read() == nil)
        #expect(item.write("  abc  "))
        #expect(item.read() == "abc")
        #expect(item.write("def"))
        #expect(item.read() == "def")
        #expect(item.write(""))                 // 空串等于删除
        #expect(item.read() == nil)
    }
}

@MainActor
final class FakeNewPostSource: NewPostSource {
    var gate: Gate?
    /// 模拟请求已经发出、正在等返回：先记下，再等，且不理会取消
    var inFlightGate: Gate?
    var sent = 0
    var posts: [(String, String, String)] = []
    var ranks: [Int] = []
    func newDiscussion(title: String, category: String, content: String, rank: Int) async throws -> Int? {
        if let inFlightGate {
            sent += 1
            try? await inFlightGate.wait()
            return 99
        }
        if let gate { try await gate.wait() }
        // 同 SiteBridge：等待就绪后、发出前检查取消
        try Task.checkCancellation()
        posts.append((title, category, content))
        ranks.append(rank)
        return 99
    }
}

@MainActor
@Suite struct ComposeModelTests {
    @Test func postsAndClears() async {
        let src = FakeNewPostSource()
        let model = ComposeModel(source: src, defaults: UserDefaults(suiteName: "ComposeTests-\(UUID().uuidString)")!)
        #expect(model.validationMessage == "请填写标题")
        model.title = "  标题 "
        model.content = "正文"
        model.category = "tech"
        var posted: Int??
        model.submit { posted = $0 }
        await yieldUntil { posted != nil }
        #expect(posted == 99)
        #expect(src.posts.first?.0 == "标题" && src.posts.first?.1 == "tech")
        #expect(model.title.isEmpty && model.content.isEmpty)
    }

    @Test func paidCategoryNeedsConfirmAndSessionCheck() async {
        let src = FakeNewPostSource()
        let model = ComposeModel(source: src, defaults: UserDefaults(suiteName: "ComposeTests-\(UUID().uuidString)")!)
        final class Session { var id = 1 }
        let session = Session()
        model.sessionProvider = { session.id }
        model.title = "t"; model.content = "c"; model.category = ComposeModel.paidCategory
        model.submit { _ in }
        #expect(model.paidConfirm != nil)
        #expect(src.posts.isEmpty)
        session.id = 2                            // 确认框开着时换了账号
        model.confirmPaid { _ in }
        for _ in 0..<10 { await Task.yield() }
        #expect(src.posts.isEmpty)
    }

    @Test func sessionChangeBeforeTaskRunsSendsNothing() async {
        let src = FakeNewPostSource()
        let model = ComposeModel(source: src, defaults: UserDefaults(suiteName: "ComposeTests-\(UUID().uuidString)")!)
        final class Session { var id = 1 }
        let session = Session()
        model.sessionProvider = { session.id }
        model.title = "t"; model.content = "c"
        model.submit { _ in }
        session.id = 2                            // 任务还没开始跑就换了账号
        for _ in 0..<10 { await Task.yield() }
        #expect(src.posts.isEmpty)
    }

    @Test func resetCancelsQueuedPost() async {
        let src = FakeNewPostSource()
        src.gate = Gate()
        let model = ComposeModel(source: src, defaults: UserDefaults(suiteName: "ComposeTests-\(UUID().uuidString)")!)
        model.title = "t"; model.content = "c"
        model.submit { _ in }
        await yieldUntil { src.gate!.waiting == 1 }
        model.reset()                             // 退出登录
        #expect(!model.isSending && model.title.isEmpty)
        src.gate!.openNext()
        for _ in 0..<10 { await Task.yield() }
        #expect(src.posts.isEmpty)                // 取消后不再发
    }

    @Test func editsDuringSendAreKept() async {
        let src = FakeNewPostSource()
        src.gate = Gate()
        let model = ComposeModel(source: src, defaults: UserDefaults(suiteName: "ComposeTests-\(UUID().uuidString)")!)
        model.title = "t"; model.content = "c"
        model.submit { _ in }
        await yieldUntil { src.gate!.waiting == 1 }
        model.content = "c 改了"
        src.gate!.openNext()
        await yieldUntil { !model.isSending }
        #expect(model.content == "c 改了")
    }
}

@Suite struct UnreadDiffTests {
    private func c(_ reply: Int, _ atMe: Int, _ message: Int) -> UnreadCounts {
        UnreadCounts(message: message, atMe: atMe, reply: reply, all: reply + atMe + message)
    }

    @Test func onlyIncreasesNotify() {
        #expect(UnreadDiff.notice(old: nil, new: c(3, 0, 0)) == nil)            // 首次只设基线
        #expect(UnreadDiff.notice(old: c(1, 0, 0), new: c(1, 0, 0)) == nil)
        #expect(UnreadDiff.notice(old: c(2, 1, 0), new: c(1, 0, 0)) == nil)     // 减少
        let n = UnreadDiff.notice(old: c(1, 0, 0), new: c(3, 0, 1))
        #expect(n?.body == "2 条新回复、1 条新私信")
        #expect(n?.tab == .reply)
        #expect(UnreadDiff.notice(old: c(0, 0, 0), new: c(0, 0, 2))?.tab == .messages)
    }
}

@MainActor
@Suite struct UnreadPollerTests {
    private func c(_ reply: Int) -> UnreadCounts { UnreadCounts(message: 0, atMe: 0, reply: reply, all: reply) }

    private final class Harness {
        var queue: [UnreadCounts] = []
        var notices: [UnreadNotice] = []
        var fetches = 0
        var sleepers: [CheckedContinuation<Void, Error>] = []
    }

    private func make(_ h: Harness) -> UnreadPoller {
        UnreadPoller(fetch: { h.fetches += 1; return h.queue.isEmpty ? UnreadCounts.zero : h.queue.removeFirst() },
                     onCounts: { _ in },
                     deliver: { h.notices.append($0) },
                     sleep: { _ in try await withCheckedThrowingContinuation { h.sleepers.append($0) } })
    }

    @Test func baselineAlwaysAdvances() {
        let h = Harness()
        let p = make(h)
        p.isForeground = false
        for n in [0, 1, 1, 0, 1] { p.record(c(n)) }
        // 0（基线）→1 通知 →1 不通知 →0 不通知 →1 通知
        #expect(h.notices.count == 2)
    }

    @Test func foregroundIncreaseIsNotRepeatedInBackground() {
        let h = Harness()
        let p = make(h)
        p.record(c(0))
        p.record(c(2))                         // 前台：只更新基线
        p.isForeground = false
        p.record(c(2))
        #expect(h.notices.isEmpty)
        p.notificationsEnabled = false
        p.record(c(3))                         // 关着通知也推进基线
        p.notificationsEnabled = true
        p.record(c(3))
        #expect(h.notices.isEmpty)
    }

    @Test func singleTaskAcrossQuickSwitches() async {
        let h = Harness()
        let p = make(h)
        p.enable()
        await yieldUntil { h.sleepers.count == 1 }
        p.setForeground(false)
        p.setForeground(true)
        p.setForeground(false)
        await yieldUntil { h.sleepers.count == 2 }
        // 中间两次被替换的任务还没跑就作废了：只有第一个和最后一个取了数
        #expect(h.fetches == 2)
        // 第一个任务醒来后发现序号变了，不再取数
        h.sleepers.removeFirst().resume()
        for _ in 0..<20 { await Task.yield() }
        #expect(h.fetches == 2)
        #expect(p.isRunning)
    }

    @Test func notStartedWhenLoggedOut() {
        let h = Harness()
        let p = make(h)
        p.setForeground(false)
        p.setForeground(true)                   // 未登录时激活 App
        #expect(!p.isRunning)
        p.enable()
        #expect(p.isRunning)
        p.reset()                               // 退出登录
        p.setForeground(true)
        #expect(!p.isRunning)
    }

    @Test func olderSampleReturningLateIsIgnored() async {
        let h = Harness()
        var pending: [CheckedContinuation<UnreadCounts, Error>] = []
        let p = UnreadPoller(fetch: { try await withCheckedThrowingContinuation { pending.append($0) } },
                             onCounts: { _ in }, deliver: { h.notices.append($0) },
                             sleep: { _ in try await withCheckedThrowingContinuation { h.sleepers.append($0) } })
        p.enable()                              // 轮询发出第 1 次
        await yieldUntil { pending.count == 1 }
        pending.removeFirst().resume(returning: c(0))
        await yieldUntil { h.sleepers.count == 1 }
        p.refreshNow()                          // 第 2 次（旧）
        p.refreshNow()                          // 第 3 次（新）
        await yieldUntil { pending.count == 2 }
        p.setForeground(false)
        await yieldUntil { pending.count == 3 } // 转后台重启轮询又发了一次；旧序号的两次作废
        pending[1].resume(returning: c(0))      // 新的先回来：作废（序号已变）
        pending[0].resume(returning: c(4))      // 旧的晚回来：作废
        for _ in 0..<20 { await Task.yield() }
        #expect(h.notices.isEmpty)
        #expect(p.baseline == c(0))
        pending[2].resume(returning: c(1))      // 当前轮询的结果：+1，后台发通知
        await yieldUntil { !h.notices.isEmpty }
        #expect(h.notices.first?.body == "1 条新回复")
    }

    @Test func backgroundWithNotificationsOffStops() {
        let h = Harness()
        let p = make(h)
        p.notificationsEnabled = false
        p.enable()
        p.setForeground(false)
        #expect(!p.isRunning)
    }

    @Test func resetDropsLateResultAndBaseline() async {
        let h = Harness()
        let p = make(h)
        p.isForeground = false
        p.record(c(0))
        p.reset()                              // 退出登录
        #expect(p.baseline == nil)
        p.record(c(5))                         // 新账号第一次：只设基线
        #expect(h.notices.isEmpty)
    }
}
