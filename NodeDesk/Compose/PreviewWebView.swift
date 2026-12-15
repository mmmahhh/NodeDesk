import AppKit
import SwiftUI
import WebKit

/// 发帖 / 回复的 Markdown 预览。配置和阅读页一样（JS 关、非持久化、CSP）；点链接交给系统浏览器，预览里不跳转
struct PreviewWebView: NSViewRepresentable {
    let markdown: String
    let dark: Bool
    let options: ReaderHTML.Options

    static let emptyHint = "<p class=\"preview-empty\">实时预览区域（支持 Markdown 和表情短代码）</p>"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = ReaderWebView.makeWebView()
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.emptyHint : MarkdownPreview.html(markdown)
        let html = ReaderHTML.page(body: body, dark: dark, options: options)
        guard html != context.coordinator.html else { return }
        context.coordinator.html = html
        context.coordinator.pendingLoad = true
        view.loadHTMLString(html, baseURL: ReaderWebView.baseURL)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var html = ""
        /// 刚调了 loadHTMLString：只放行这一次主框架加载，页面里的 meta 刷新之类一律拦下
        var pendingLoad = false

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // 只放行自己加载的预览页；点到的 http(s) 链接用系统浏览器打开
            guard action.navigationType == .linkActivated else {
                guard pendingLoad, action.navigationType == .other, action.targetFrame?.isMainFrame == true else { return .cancel }
                pendingLoad = false
                return .allow
            }
            if let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }
    }
}
