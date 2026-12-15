import Foundation
import WebKit
@testable import NodeDesk

private final class BundleToken {}

enum Fixture {
    static let bundle = Bundle(for: BundleToken.self)

    static func text(_ name: String) throws -> String {
        // 资源在 bundle 里是平铺的，忽略目录部分
        let parts = (name as NSString).lastPathComponent.split(separator: ".")
        guard let url = bundle.url(forResource: String(parts[0]), withExtension: String(parts[1])) else {
            throw FixtureError.missing(name)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func data(_ name: String) throws -> Data { Data(try text(name).utf8) }

    enum FixtureError: Error { case missing(String) }
}

struct JSTimeout: Error {}
struct JSFailure: Error, CustomStringConvertible { let description: String }

/// 离线、隔离存储的 WKWebView，用来跑 nodedesk.js 的纯函数。
@MainActor
final class JSRunner: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var loaded: CheckedContinuation<Void, Error>?

    static let timeout: Duration = .seconds(10)

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let source = (try? String(contentsOf: Bundle.main.url(forResource: "nodedesk", withExtension: "js")!, encoding: .utf8)) ?? ""
        config.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
    }

    func start(html: String = "<html><body></body></html>") async throws {
        try await withTimeout {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.loaded = c
                self.webView.loadHTMLString(html, baseURL: URL(string: "https://www.nodeseek.com/"))
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loaded?.resume(); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { loaded?.resume(throwing: error); loaded = nil }
    }

    /// body 必须 `return JSON.stringify(...)`
    func call<T: Decodable>(_ body: String, args: [String: Any] = [:], as: T.Type = T.self) async throws -> T {
        let text: String = try await withTimeout {
            let value = try await self.webView.callAsyncJavaScript(body, arguments: args, in: nil, contentWorld: .defaultClient)
            guard let s = value as? String else { throw JSFailure(description: "non-string result: \(String(describing: value))") }
            return s
        }
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    /// 期望 JS 抛错，返回错误消息
    func error(_ body: String, args: [String: Any] = [:]) async -> String? {
        do {
            _ = try await webView.callAsyncJavaScript(body, arguments: args, in: nil, contentWorld: .defaultClient)
            return nil
        } catch {
            let ns = error as NSError
            return (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ns.localizedDescription
        }
    }

    private func withTimeout<T: Sendable>(_ op: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask { try await Task.sleep(for: Self.timeout); throw JSTimeout() }
            let r = try await group.next()!
            group.cancelAll()
            return r
        }
    }
}
