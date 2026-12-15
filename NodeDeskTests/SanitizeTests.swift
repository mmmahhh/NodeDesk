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
@Suite struct MagicTabsTests {
    private let esc = "<span data-ansicode=\"27\"></span>"

    private func sanitize(_ html: String) async throws -> String {
        let r = JSRunner()
        try await r.start()
        return try await r.call("return JSON.stringify(NodeDesk.sanitizeHTML(html));", args: ["html": html])
    }

    @Test func ansiBecomesClassedSpans() async throws {
        let html = "<pre><code class=\"language-ansi\">\(esc)[36m容器：\(esc)[32mKVM\(esc)[0m [US] \(esc)[1;4;41;37m 否 \(esc)[0m&lt;b&gt;</code></pre>"
        let out = try await sanitize(html)
        #expect(out == "<pre><code class=\"language-ansi\"><span class=\"a-fg36\">容器：</span><span class=\"a-fg32\">KVM</span> [US] "
                + "<span class=\"a-b a-u a-fg37 a-bg41\"> 否 </span>&lt;b&gt;</code></pre>")
        #expect(!out.contains("[0m") && !out.contains("data-ansicode"))
    }

    @Test func magicTabsBecomeRadioTabs() async throws {
        let html = "<div class=\"nsk-magic-tabs\"><div class=\"nsk-magic-tab-title\">💻基本信息</div>\n"
            + "<div class=\"nsk-magic-tab-body\"><pre><code class=\"language-ansi\">A</code></pre>\n</div>"
            + "<div class=\"nsk-magic-tab-title\">🎬IP<b>质量</b></div>\n"
            + "<div class=\"nsk-magic-tab-body\"><p>B</p></div></div>"
        let out = try await sanitize(html)
        #expect(out.hasPrefix("<div class=\"nd-tabs\"><input type=\"radio\" name=\"ndt"))
        #expect(out.contains("checked=\"\"><label for=\"ndt"))
        #expect(out.contains(">💻基本信息</label>") && out.contains(">🎬IP质量</label>"))
        #expect(out.components(separatedBy: "type=\"radio\"").count == 3)
        #expect(out.contains("<div class=\"nd-tab-panels\"><div class=\"nd-tab-body\"><pre>"))
        #expect(out.contains("<div class=\"nd-tab-body\"><p>B</p></div></div></div>"))
        #expect(!out.contains("nsk-magic"))
    }

    @Test func forgedTabsCannotInjectControls() async throws {
        // 帖子作者伪造标签页结构：标题里的标签和输入框都只剩文字 / 被删除
        let html = "<div class=\"nsk-magic-tabs\"><div class=\"nsk-magic-tab-title\"><img src=x onerror=alert(1)>t<input name=a></div>"
            + "<div class=\"nsk-magic-tab-body\"><input type=\"radio\" onclick=\"x\"><form action=\"https://e.com\"><p>ok</p></form></div></div>"
        let out = try await sanitize(html).lowercased()
        #expect(!out.contains("onerror") && !out.contains("onclick") && !out.contains("<form") && !out.contains("<img"))
        #expect(out.components(separatedBy: "<input").count == 2)   // 只有我们生成的一个
        #expect(out.contains(">t</label>"))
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
