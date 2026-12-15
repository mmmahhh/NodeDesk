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

/// 和超时竞速，超时就直接返回，不等操作结束（WebKit 的回调可能永远不来，结构化任务组会一直挂着）
@MainActor
func withDeadline<T: Sendable>(_ timeout: Duration = .seconds(10), _ op: @escaping @MainActor () async throws -> T) async throws -> T {
    let once = Once<T>()
    return try await withCheckedThrowingContinuation { c in
        once.continuation = c
        let work = Task { @MainActor in
            do { once.finish(.success(try await op())) } catch { once.finish(.failure(error)) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            work.cancel()
            once.finish(.failure(JSTimeout()))
        }
    }
}

/// WebKit 返回的 Any 不是 Sendable；测试里全在 MainActor 上，装箱跨过 withDeadline
struct UncheckedBox<T>: @unchecked Sendable { let value: T }

/// continuation 只 resume 一次
@MainActor
final class Once<T: Sendable> {
    var continuation: CheckedContinuation<T, Error>?

    func finish(_ result: Result<T, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// 等一次页面加载：didFinish / 失败 / 超时，谁先到算谁
@MainActor
final class LoadWaiter {
    private let once = Once<Void>()

    func wait(timeout: Duration = .seconds(10), start: () -> Void, onTimeout: @escaping @MainActor () -> Void) async throws {
        let timer = Task { @MainActor [once] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, once.continuation != nil else { return }
            onTimeout()
            once.finish(.failure(JSTimeout()))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { c in
            once.continuation = c
            start()
        }
    }

    func finish(_ error: Error? = nil) {
        once.finish(error.map { .failure($0) } ?? .success(()))
    }
}
struct JSFailure: Error, CustomStringConvertible { let description: String }

/// 离线、隔离存储的 WKWebView，用来跑 nodedesk.js 的纯函数。
@MainActor
final class JSRunner: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var loader: LoadWaiter?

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
        let waiter = LoadWaiter()
        loader = waiter
        try await waiter.wait(start: { webView.loadHTMLString(html, baseURL: URL(string: "https://www.nodeseek.com/")) },
                              onTimeout: { [webView] in webView.stopLoading() })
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

    /// body 必须 `return JSON.stringify(...)`
    func call<T: Decodable>(_ body: String, args: [String: Any] = [:], as: T.Type = T.self) async throws -> T {
        let text: String = try await withDeadline(Self.timeout) {
            let value = try await self.webView.callAsyncJavaScript(body, arguments: args, in: nil, contentWorld: .defaultClient)
            guard let s = value as? String else { throw JSFailure(description: "non-string result: \(String(describing: value))") }
            return s
        }
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    /// 期望 JS 抛错，返回错误消息
    func error(_ body: String, args: [String: Any] = [:]) async -> String? {
        let box = UncheckedBox(value: args)
        let result = try? await withDeadline(Self.timeout) { [webView] () -> String? in
            do {
                _ = try await webView.callAsyncJavaScript(body, arguments: box.value, in: nil, contentWorld: .defaultClient)
                return nil
            } catch {
                let ns = error as NSError
                return (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ns.localizedDescription
            }
        }
        return result ?? "timeout"
    }
}
