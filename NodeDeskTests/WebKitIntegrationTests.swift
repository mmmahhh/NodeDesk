import Testing
import Foundation
import WebKit
@testable import NodeDesk

/// 用生产配置（ReaderWebView.makeWebView）加载模板，等 didFinish
@MainActor
final class ReaderPage: NSObject, WKNavigationDelegate {
    let webView = ReaderWebView.makeWebView()
    private var loader: LoadWaiter?

    override init() {
        super.init()
        webView.navigationDelegate = self
    }

    func load(_ html: String) async throws {
        let waiter = LoadWaiter()
        loader = waiter
        try await waiter.wait(start: { webView.loadHTMLString(html, baseURL: ReaderWebView.baseURL) },
                              onTimeout: { [webView] in webView.stopLoading() })
    }

    func eval(_ body: String, args: [String: Any] = [:]) async throws -> Any? {
        let box = UncheckedBox(value: args)
        return try await withDeadline { [webView] in
            UncheckedBox(value: try await webView.callAsyncJavaScript(body, arguments: box.value, in: nil, contentWorld: .defaultClient))
        }.value
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loader?.finish() }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loader?.finish(error) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loader?.finish(error) }
    }
}

@MainActor
@Suite struct WebKitIntegrationTests {
    private func doc(_ html: String, floors: [Int] = [12]) -> String {
        let list = floors.map {
            ReaderFloor(floor: $0, page: 2, uid: 2, name: "u", avatarPath: "data:image/png;base64,AA==", isOp: false,
                        timeText: "", html: $0 == floors.first ? html : "<p>\($0)</p>")
        }
        return ReaderHTML.document(ReaderDocument(postId: 1, title: "t", categoryName: "c", opUid: 1, floors: list),
                                   dark: false, opOnly: false)
    }

    @Test func pageScriptsDoNotRun() async throws {
        let page = ReaderPage()
        // 故意不清洗：即使漏过清洗，页面 JS 也被禁用
        try await page.load(doc("<script>document.title='pwn'</script><img src=\"data:image/png;base64,AA\" onerror=\"document.title='pwn'\">"))
        try await Task.sleep(for: .milliseconds(200))
        let title = try await page.eval("return document.title") as? String
        #expect(title != "pwn")
    }

    @Test func appScriptCanFindAndScrollToFloor() async throws {
        let page = ReaderPage()
        let tall = "<div style=\"height:3000px\"></div>"
        try await page.load(doc(tall, floors: [11, 12]))
        let found = try await page.eval("""
            const el = document.getElementById(id);
            if (!el) return false;
            el.scrollIntoView({block: 'start'});
            return true;
            """, args: ["id": "f12"]) as? Bool
        #expect(found == true)
    }

    @Test func anchorFloorSurvivesRerender() async throws {
        let page = ReaderPage()
        let tall = "<div style=\"height:3000px\"></div>"
        try await page.load(doc(tall, floors: [11, 12]))
        _ = try await page.eval("document.getElementById('f12').scrollIntoView({block: 'start'})")
        let anchor = try await page.eval(ReaderWebView.Coordinator.anchorScript) as? [Any]
        #expect(anchor?.first as? String == "f12")
        // 上方多出一楼后重新渲染，恢复后 f12 仍在视口顶部
        try await page.load(doc(tall, floors: [5, 11, 12]))
        _ = try await page.eval(ReaderWebView.Coordinator.restoreScript, args: ["id": "f12", "offset": 0])
        let top = try await page.eval("return document.getElementById('f12').getBoundingClientRect().top") as? Double
        #expect(abs(top ?? 999) < 2)
    }

    @Test func cspBlocksInsecureImage() async throws {
        let page = ReaderPage()
        let listener = """
            window.__violations = [];
            document.addEventListener('securitypolicyviolation', e => window.__violations.push(e.blockedURI));
            """
        page.webView.configuration.userContentController.addUserScript(
            WKUserScript(source: listener, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        try await page.load(doc("<img src=\"http://127.0.0.1:1/x\">"))
        var blocked: [String] = []
        for _ in 0..<20 {
            blocked = try await page.eval("return window.__violations") as? [String] ?? []
            if !blocked.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(blocked.contains { $0.hasPrefix("http://127.0.0.1:1") })
    }
}

@MainActor
@Suite struct DeadlineTests {
    @Test func timeoutReturnsEvenIfOperationNeverFinishes() async {
        let start = ContinuousClock.now
        await #expect(throws: JSTimeout.self) {
            try await withDeadline(.milliseconds(100)) {
                // 不响应取消、也永远不会完成的操作
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            }
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

@Suite struct ComposerInsertTests {
    @Test func quoteAndReplyText() {
        let quote = ComposerInsert.quote(name: "aweigh", floor: 12, postId: 1130443, page: 2, snippet: "你好")
        #expect(quote.text == "> @aweigh [#12](https://www.nodeseek.com/post-1130443-2#12)\n> 你好\n\n")
        #expect(ComposerInsert.reply(name: "aweigh", floor: 12).text == "@aweigh #12 ")
    }

    @Test func snippetSkipsQuotesAndTruncates() {
        #expect(ComposerInsert.snippet("> 引用\n\n  正文  \n第二行") == "正文")
        let long = String(repeating: "字", count: 80)
        #expect(ComposerInsert.snippet(long) == String(repeating: "字", count: 60) + "…")
        #expect(ComposerInsert.snippet("") == "")
    }
}
