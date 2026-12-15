import Foundation
import Testing
@testable import NodeDesk

struct ReaderHTMLTests {
    private func floor(_ n: Int, uid: Int, name: String = "u", isOp: Bool = false, html: String = "<p>hi</p>") -> ReaderFloor {
        ReaderFloor(floor: n, page: 1, uid: uid, name: name, avatarPath: "/avatar/\(uid).png",
                    isOp: isOp, timeText: "1h ago", html: html)
    }

    private func doc(_ floors: [ReaderFloor], title: String = "标题") -> ReaderDocument {
        ReaderDocument(postId: 42, title: title, categoryName: "日常", opUid: 1, floors: floors)
    }

    @Test func stylesheetIsBundledAndInlined() throws {
        let css = try #require(ReaderHTML.stylesheet, "reader.css 未打进 app bundle")
        #expect(css.contains("#16181e"))
        let html = ReaderHTML.document(doc([floor(0, uid: 1, isOp: true)]), dark: false, opOnly: false)
        #expect(html.contains("<style>\n\(css)"))
    }

    @Test func cspMetaPresentInHead() throws {
        let html = ReaderHTML.document(doc([]), dark: false, opOnly: false)
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src https: data:; media-src https:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'\">"
        let metaRange = try #require(html.range(of: meta))
        let headEnd = try #require(html.range(of: "</head>"))
        #expect(metaRange.upperBound <= headEnd.lowerBound)
    }

    @Test func textFieldsAreEscaped() {
        let d = ReaderDocument(postId: 1, title: "a&b<script>", categoryName: "c\"d",
                               opUid: 1, floors: [floor(0, uid: 1, name: "<b>x</b>'", isOp: true)])
        let html = ReaderHTML.document(d, dark: false, opOnly: false)
        #expect(!html.contains("<b>x</b>"))
        #expect(html.contains("&lt;b&gt;x&lt;/b&gt;&#39;"))
        #expect(html.contains("a&amp;b&lt;script&gt;"))
        #expect(html.contains("c&quot;d"))
    }

    @Test func opOnlyKeepsOnlyOpFloors() {
        let d = doc([floor(0, uid: 1, isOp: true), floor(1, uid: 2), floor(2, uid: 1, isOp: true)])
        let all = ReaderHTML.document(d, dark: false, opOnly: false)
        let op = ReaderHTML.document(d, dark: false, opOnly: true)
        #expect(all.contains("id=\"f1\""))
        #expect(op.contains("id=\"f0\""))
        #expect(op.contains("id=\"f2\""))
        #expect(!op.contains("id=\"f1\""))
    }

    @Test func floorHasSanitizedBodyAndActions() {
        let html = ReaderHTML.document(doc([floor(3, uid: 2, html: "<p>正文<img class=\"sticker\" src=\"https://x/y.png\"></p>")]),
                                       dark: true, opOnly: false)
        #expect(html.contains("<html lang=\"zh-CN\" class=\"dark size-standard\">"))
        #expect(html.contains("<section id=\"f3\""))
        #expect(html.contains("<p>正文<img class=\"sticker\" src=\"https://x/y.png\"></p>"))
        #expect(html.contains("href=\"nodedesk://quote?floor=3\""))
        #expect(html.contains("href=\"nodedesk://reply?floor=3\""))
        #expect(html.contains("#3"))
        #expect(html.contains("href=\"nodedesk://upvote?floor=3\">赞 0</a>"))
        #expect(html.contains("href=\"nodedesk://like?floor=3\">鸡腿 0</a>"))
        #expect(html.contains("href=\"nodedesk://user?floor=3\""))
    }

    @Test func votedAndPendingAreNotLinks() {
        var a = floor(1, uid: 2)
        a.upvoted = true; a.upvotes = 5; a.likePending = true
        var b = floor(2, uid: 3)
        b.canVote = false
        let html = ReaderHTML.document(doc([a, b]), dark: false, opOnly: false)
        #expect(html.contains("<span class=\"vote up on\">赞 5</span>"))
        #expect(html.contains("<span class=\"vote like\">鸡腿 …</span>"))
        #expect(!html.contains("nodedesk://upvote?floor=1") && !html.contains("nodedesk://like?floor=1"))
        #expect(!html.contains("nodedesk://upvote?floor=2"))
    }
}
