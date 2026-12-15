import SwiftUI
import WebKit

/// 把 bridge 的网页视图挂到某个容器里。隐藏宿主和验证窗口共用同一个实例（cookie 不变），谁 update 谁拿走。
struct BridgeHost: NSViewRepresentable {
    let webView: WKWebView
    /// 隐藏宿主在验证窗口打开时让出网页视图
    var yields = false

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        attach(to: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        attach(to: view)
    }

    private func attach(to view: NSView) {
        guard !yields, webView.superview !== view else { return }
        webView.removeFromSuperview()
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
    }
}

/// 窗口背景里 1×1、透明的宿主：网页视图必须在视图树里，后台才稳定
struct HiddenBridgeHost: View {
    @ObservedObject var bridge: SiteBridge

    var body: some View {
        BridgeHost(webView: bridge.webView, yields: bridge.isChallengeVisible)
            .frame(width: 1, height: 1)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Cloudflare 验证窗口：直接显示 bridge 的网页视图
struct ChallengeSheet: View {
    @ObservedObject var bridge: SiteBridge

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("请完成站点验证，通过后会自动关闭").font(.headline)
                Spacer()
                Button("取消") { bridge.cancelChallenge() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            BridgeHost(webView: bridge.webView)
        }
        .frame(width: 520, height: 640)
    }
}

/// 登录窗口：可见网页视图，和 bridge 共用默认存储。登录可能经过第三方验证码，导航不限 origin。
struct LoginSheet: View {
    static let signInURL = URL(string: "https://www.nodeseek.com/signIn.html")!
    let onPageFinished: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("登录 NodeSeek 账号").font(.headline)
                Spacer()
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            LoginWebView(url: Self.signInURL, onPageFinished: onPageFinished)
        }
        .frame(width: 520, height: 680)
    }
}

private struct LoginWebView: NSViewRepresentable {
    let url: URL
    let onPageFinished: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPageFinished: onPageFinished) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onPageFinished: () -> Void

        init(onPageFinished: @escaping () -> Void) {
            self.onPageFinished = onPageFinished
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onPageFinished()
        }

        /// target=_blank（如第三方登录）在当前窗口打开
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil { webView.load(action.request) }
            return nil
        }
    }
}
