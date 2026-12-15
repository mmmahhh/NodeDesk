import Foundation
import Testing
import WebKit
@testable import NodeDesk

struct ReaderNavigationPolicyTests {
    private let floors: Set<Int> = [1, 2, 3]

    private func decide(_ s: String, type: WKNavigationType = .linkActivated, mainFrame: Bool = true,
                        initial: Bool = false) -> ReaderNavigationPolicy.Decision {
        ReaderNavigationPolicy.decide(type: type, isMainFrame: mainFrame, url: URL(string: s)!,
                                      isInitialLoad: initial, floors: floors)
    }

    private func external(_ s: String) -> ReaderNavigationPolicy.Decision {
        .action(.external(URL(string: s)!))
    }

    @Test func initialLoadAllowed() {
        #expect(decide("https://www.nodeseek.com/", type: .other, initial: true) == .allow)
    }

    @Test func nonUserNavigationCancelled() {
        #expect(decide("https://example.com/", type: .other) == .cancel)
        #expect(decide("https://example.com/", type: .formSubmitted) == .cancel)
        #expect(decide("nodedesk://quote?floor=1", type: .reload) == .cancel)
    }

    @Test func subframeCancelled() {
        #expect(decide("https://example.com/", mainFrame: false) == .cancel)
        #expect(decide("nodedesk://quote?floor=1", mainFrame: false) == .cancel)
    }

    @Test func validQuoteAndReply() {
        #expect(decide("nodedesk://quote?floor=2") == .action(.quote(2)))
        #expect(decide("nodedesk://reply?floor=3") == .action(.reply(3)))
    }

    @Test func voteAndUserLinks() {
        #expect(decide("nodedesk://upvote?floor=2") == .action(.upvote(2)))
        #expect(decide("nodedesk://like?floor=3") == .action(.like(3)))
        #expect(decide("nodedesk://user?floor=2") == .action(.user(floor: 2)))
        #expect(decide("nodedesk://like?floor=9") == .cancel)
        #expect(decide("nodedesk://upvote?floor=-1") == .cancel)
    }

    @Test func invalidQuoteCancelled() {
        #expect(decide("nodedesk://quote?floor=9") == .cancel)      // 楼层不存在
        #expect(decide("nodedesk://quote?floor=abc") == .cancel)    // 不是整数
        #expect(decide("nodedesk://quote?floor=+1") == .cancel)
        #expect(decide("nodedesk://quote?floor=") == .cancel)
        #expect(decide("nodedesk://quote") == .cancel)
        #expect(decide("nodedesk://delete?floor=1") == .cancel)     // host 未知
    }

    @Test func sitePostLinks() {
        #expect(decide("https://www.nodeseek.com/post-123-2") == .action(.openPost(id: 123, page: 2, floor: nil)))
        #expect(decide("https://nodeseek.com/post-123-1#15") == .action(.openPost(id: 123, page: 1, floor: 15)))
        #expect(decide("https://WWW.NodeSeek.com/post-5-1#") == .action(.openPost(id: 5, page: 1, floor: nil)))
    }

    @Test func nonMatchingSiteLinksAreExternal() {
        for s in ["https://www.nodeseek.com:8443/post-1-1",   // 含端口
                  "https://evil-nodeseek.com/post-1-1",       // 错误 host
                  "https://www.nodeseek.com.evil.com/post-1-1",
                  "http://www.nodeseek.com/post-1-1",          // http
                  "https://www.nodeseek.com/post-1-1/x",       // 路径多一段
                  "https://www.nodeseek.com/post-1-1-1",
                  "https://www.nodeseek.com/post-1",
                  "https://www.nodeseek.com/post-1-1#abc",     // 片段不是数字
                  "https://www.nodeseek.com/space/1"] {
            #expect(decide(s) == external(s), "\(s)")
        }
    }

    @Test func externalLinks() {
        #expect(decide("https://github.com/x") == external("https://github.com/x"))
        #expect(decide("http://example.com/a?b=1") == external("http://example.com/a?b=1"))
    }

    @Test func otherSchemesCancelled() {
        #expect(decide("javascript:alert(1)") == .cancel)
        #expect(decide("file:///etc/passwd") == .cancel)
        #expect(decide("mailto:a@b.c") == .cancel)
        #expect(decide("https:no-host") == .cancel)
    }

    @Test func routeForDirectMessages() {
        #expect(ReaderNavigationPolicy.route(URL(string: "https://www.nodeseek.com/post-7-3#2")!)
                == .openPost(id: 7, page: 3, floor: 2))
        #expect(ReaderNavigationPolicy.route(URL(string: "https://example.com")!)
                == .external(URL(string: "https://example.com")!))
        #expect(ReaderNavigationPolicy.route(URL(string: "nodedesk://quote?floor=1")!) == nil)
        #expect(ReaderNavigationPolicy.route(URL(string: "javascript:alert(1)")!) == nil)
        #expect(ReaderNavigationPolicy.route(URL(string: "file:///etc/passwd")!) == nil)
    }

    @Test func postLinkFoundInCopiedText() {
        #expect(ReaderNavigationPolicy.postLink(in: "https://www.nodeseek.com/post-123-2") == .openPost(id: 123, page: 2, floor: nil))
        #expect(ReaderNavigationPolicy.postLink(in: "http://nodeseek.com/post-5-1#7") == .openPost(id: 5, page: 1, floor: 7))
        #expect(ReaderNavigationPolicy.postLink(in: "www.nodeseek.com/post-9-1") == .openPost(id: 9, page: 1, floor: nil))
        #expect(ReaderNavigationPolicy.postLink(in: "看这个（https://www.nodeseek.com/post-42-1）不错") == .openPost(id: 42, page: 1, floor: nil))
        #expect(ReaderNavigationPolicy.postLink(in: "https://example.com/post-1-1") == nil)
        #expect(ReaderNavigationPolicy.postLink(in: "https://www.nodeseek.com/categories/tech") == nil)
        #expect(ReaderNavigationPolicy.postLink(in: "") == nil)
    }
}
