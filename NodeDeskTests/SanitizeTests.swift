import Testing
import Foundation
@testable import NodeDesk

@MainActor
@Suite struct SanitizeTests {
    @Test func dangerousMarkupIsRemoved() async throws {
        let r = JSRunner()
        try await r.start()
        let post: PostPage = try await r.call("return JSON.stringify(NodeDesk.parsePost(html, 1130443));",
                                              args: ["html": try Fixture.text("post-xss.html")])
        let html = post.comments[0].html.lowercased()

        for tag in ["<script", "<iframe", "<form", "<input", "<style", "<base", "<meta", "<object", "<embed", "<svg", "<custom-tag"] {
            #expect(!html.contains(tag), "still contains \(tag)")
        }
        for bad in ["onerror", "onclick", "style=", "javascript:", "data:text/html"] {
            #expect(!html.contains(bad), "still contains \(bad)")
        }
        // 保留的内容
        #expect(html.contains("正常开头"))
        #expect(html.contains("内容保留"))               // 未知标签只去壳，保留文字
        #expect(html.contains("href=\"https://example.com/ok\""))
        #expect(html.contains("data:image/png;base64"))  // 表情等内嵌图片保留
        #expect(html.contains("class=\"sticker\""))
        #expect(html.contains("<pre class=\"language-js\"><code class=\"language-js\">"))
        #expect(html.contains("<p>fixed</p>"))
    }

    @Test func allowedStructureSurvives() async throws {
        let r = JSRunner()
        try await r.start()
        let input = "<h2>t</h2><ul><li><strong>a</strong></li></ul><table><tbody><tr><td colspan=\"2\" onclick=\"x\">c</td></tr></tbody></table><a href=\"/post-1-1#2\">#2</a>"
        let out: String = try await r.call("return JSON.stringify(NodeDesk.sanitizeHTML(html));", args: ["html": input])
        #expect(out == "<h2>t</h2><ul><li><strong>a</strong></li></ul><table><tbody><tr><td colspan=\"2\">c</td></tr></tbody></table><a href=\"/post-1-1#2\">#2</a>")
    }
}

@MainActor
@Suite struct SafeURLTests {
    @Test func acceptsSiteRelativePaths() async throws {
        let r = JSRunner()
        try await r.start()
        for path in ["/", "/post-1-2", "/api/notification/unread-count", "/categories/tech?sortBy=postTime"] {
            let href: String = try await r.call("return JSON.stringify(NodeDesk.safeURL(p));", args: ["p": path])
            #expect(href.hasPrefix("https://www.nodeseek.com/"), "\(path) -> \(href)")
        }
    }

    @Test func rejectsEscapes() async throws {
        let r = JSRunner()
        try await r.start()
        for path in ["//evil.com", "/\\evil.com", "\\\\evil.com", "https://evil.com", "/a\u{0}b", "/a\nb", "", "post-1"] {
            let msg = await r.error("return NodeDesk.safeURL(p);", args: ["p": path])
            #expect(msg?.contains("BAD_PATH") == true, "accepted \(path.debugDescription)")
        }
    }
}
