import SwiftUI
import WebKit

/// 帖子正文。页面 JS 禁用、非持久化存储、导航全交给 ReaderNavigationPolicy（R5）。
struct ReaderWebView: NSViewRepresentable {
    static let baseURL = URL(string: "https://www.nodeseek.com/")!

    let postId: Int
    let html: String
    let floors: Set<Int>
    let scrollTarget: ScrollRequest?
    let onAction: (ReaderAction) -> Void

    static func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = Self.makeWebView()
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.floors = floors
        c.onAction = onAction
        if html != c.html {
            c.render(html, postId: postId, in: view)
        }
        if let scrollTarget, scrollTarget != c.lastScroll {
            c.lastScroll = scrollTarget
            c.scroll(to: scrollTarget.floor, in: view)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var html = ""
        var floors: Set<Int> = []
        var onAction: (ReaderAction) -> Void = { _ in }
        var lastScroll: ScrollRequest?
        private var postId: Int?
        private var pendingInitialLoad = false
        /// 重新渲染后要恢复的位置：指定楼层优先，否则回到渲染前视口顶部那一楼
        private var restoreFloor: Int?
        private var restoreAnchor: (id: String, offset: Double)?

        /// 视口顶部所在楼层的 id 和它相对视口顶部的偏移
        nonisolated static let anchorScript = """
            for (const el of document.querySelectorAll('section.floor')) {
              const r = el.getBoundingClientRect();
              if (r.bottom > 0) return [el.id, r.top];
            }
            return null;
            """
        nonisolated static let restoreScript = """
            const el = document.getElementById(id);
            if (el) { el.scrollIntoView({block: 'start'}); window.scrollBy(0, -offset); }
            """

        func render(_ html: String, postId: Int, in view: WKWebView) {
            self.html = html
            // 读滚动位置是异步的：这期间到的滚动请求要等新文档加载完
            pendingInitialLoad = true
            let samePost = postId == self.postId
            self.postId = postId
            guard samePost else {
                restoreAnchor = nil
                restoreFloor = nil
                load(in: view)
                return
            }
            // 同一帖子加载更多页：记下正在看的楼层，重新渲染后回到那里（上方插入新页也不跳）
            view.callAsyncJavaScript(Self.anchorScript, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak view] result in
                MainActor.assumeIsolated {
                    guard let self, let view else { return }
                    if let pair = (try? result.get()) as? [Any], pair.count == 2,
                       let id = pair[0] as? String, let offset = (pair[1] as? NSNumber)?.doubleValue {
                        self.restoreAnchor = (id, offset)
                    }
                    self.load(in: view)
                }
            }
        }

        private func load(in view: WKWebView) {
            pendingInitialLoad = true
            view.loadHTMLString(html, baseURL: ReaderWebView.baseURL)
        }

        func scroll(to floor: Int, in view: WKWebView) {
            if view.isLoading || pendingInitialLoad {
                restoreFloor = floor
                return
            }
            view.callAsyncJavaScript("document.getElementById(id)?.scrollIntoView({block: 'start'})",
                                     arguments: ["id": "f\(floor)"], in: nil, in: .defaultClient, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pendingInitialLoad = false
            if let floor = restoreFloor {
                restoreFloor = nil
                restoreAnchor = nil
                scroll(to: floor, in: webView)
            } else if let anchor = restoreAnchor {
                restoreAnchor = nil
                webView.callAsyncJavaScript(Self.restoreScript, arguments: ["id": anchor.id, "offset": anchor.offset],
                                            in: nil, in: .defaultClient, completionHandler: nil)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            let isMainFrame = action.targetFrame?.isMainFrame ?? false
            let initial = pendingInitialLoad && isMainFrame && action.navigationType == .other
            return handle(ReaderNavigationPolicy.decide(type: action.navigationType, isMainFrame: isMainFrame, url: url,
                                                        isInitialLoad: initial, floors: floors))
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                _ = handle(ReaderNavigationPolicy.decide(type: action.navigationType, isMainFrame: action.sourceFrame.isMainFrame,
                                                         url: url, isInitialLoad: false, floors: floors))
            }
            return nil
        }

        private func handle(_ decision: ReaderNavigationPolicy.Decision) -> WKNavigationActionPolicy {
            switch decision {
            case .allow: return .allow
            case .cancel: return .cancel
            case .action(let action):
                onAction(action)
                return .cancel
            }
        }
    }
}
