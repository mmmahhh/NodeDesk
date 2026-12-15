import Foundation
import Testing
@testable import NodeDesk

/// 离线桩：记录请求，按 handler 返回；3xx 走真正的跳转回调，验证客户端拒绝跳转
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var handler: (URLRequest) -> (Int, [String: String], Data) = { _ in (200, [:], Data()) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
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

private let png = UploadFile(name: "a.png", mime: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))

@Suite(.serialized) struct NodeImageClientTests {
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
    }

    @Test func multipartBody() {
        let body = String(decoding: NodeImageClient.multipart(
            UploadFile(name: "a\"b\r\n.png", mime: "image/png", data: Data("PNG".utf8)), boundary: "B"), as: UTF8.self)
        #expect(body == "--B\r\nContent-Disposition: form-data; name=\"image\"; filename=\"a_b.png\"\r\nContent-Type: image/png\r\n\r\nPNG\r\n--B--\r\n")
    }
}

@MainActor
@Suite(.serialized) struct ImageUploadModelTests {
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
        await yieldUntil { !model.isUploading("e") }
        #expect(inserted == ["![](https://cdn.nodeimage.com/x.png)"])
    }

    @Test func lateResultAfterDraftChangeIsDropped() async throws {
        let model = ImageUploadModel(client: StubProtocol.client(), key: { "k" })
        final class Flag { var valid = true }
        let flag = Flag()
        var inserted: [String] = []
        model.upload([try tempImage()], editor: "e", isStillValid: { flag.valid }, insert: { inserted.append($0) })
        flag.valid = false                 // 发送成功清稿 / 切了编辑目标
        await yieldUntil { !model.isUploading("e") }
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
        await yieldUntil { !model.isUploading("e") }
        #expect(model.error?.contains("超过") == true)
        model.upload(try (0..<10).map { _ in try tempImage() }, editor: "e", isStillValid: { true }, insert: { _ in })
        await yieldUntil { !model.isUploading("e") }
        #expect(model.error == UploadError.tooMany.localizedDescription)
        model.upload([try tempImage("x.bmp")], editor: "e", isStillValid: { true }, insert: { _ in })
        await yieldUntil { !model.isUploading("e") }
        #expect(model.error?.contains("不是支持的图片格式") == true)
        #expect(StubProtocol.requests.isEmpty)   // 超限的都没发出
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
    var posts: [(String, String, String)] = []
    func newDiscussion(title: String, category: String, content: String) async throws -> Int? {
        if let gate { try await gate.wait() }
        posts.append((title, category, content))
        return 99
    }
}

@MainActor
@Suite struct ComposeModelTests {
    @Test func postsAndClears() async {
        let src = FakeNewPostSource()
        let model = ComposeModel(source: src)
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
        let model = ComposeModel(source: src)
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

    @Test func editsDuringSendAreKept() async {
        let src = FakeNewPostSource()
        src.gate = Gate()
        let model = ComposeModel(source: src)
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
        p.start()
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

    @Test func backgroundWithNotificationsOffStops() {
        let h = Harness()
        let p = make(h)
        p.notificationsEnabled = false
        p.start()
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
