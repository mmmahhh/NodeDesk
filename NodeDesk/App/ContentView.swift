import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var bridge: SiteBridge

    init(app: AppModel) {
        self.app = app
        bridge = app.bridge
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(app: app)
        } content: {
            if app.selection == .inbox {
                InboxListView(app: app, inbox: app.inbox)
            } else if app.selection == .community {
                CommunityView(app: app, model: app.community)
            } else {
                FeedListView(app: app, feed: app.feed, reader: app.reader)
            }
        } detail: {
            switch app.detail {
            case .post:
                ReaderView(app: app, reader: app.reader)
            case .conversation:
                ConversationView(app: app, inbox: app.inbox)
            case .user:
                UserView(app: app, model: app.users)
            case .account:
                AccountView(app: app, model: app.account)
            case .none:
                ContentUnavailableView("NodeDesk", systemImage: "text.bubble",
                                       description: Text("选择一个帖子开始阅读 · J / K 切换"))
            }
        }
        .background(HiddenBridgeHost(bridge: bridge))
        .overlay(alignment: .bottom) { statusBar }
        .onKeyPress(characters: ["j", "k"], phases: .down) { press in
            // 文本输入框会先吃掉按键，到这里说明焦点不在输入框
            // 只在帖子列表里切换（收件箱、社区广场里没有对应的列表）
            guard case .channel? = app.selection else { return .ignored }
            app.step(press.characters == "j" ? 1 : -1)
            return .handled
        }
        .sheet(isPresented: Binding(get: { bridge.isChallengeVisible }, set: { if !$0 { bridge.cancelChallenge() } })) {
            ChallengeSheet(bridge: bridge)
        }
        .sheet(isPresented: $app.showOpenLink) { OpenLinkSheet(app: app) }
        .sheet(isPresented: $app.showPalette, onDismiss: app.runPendingPaletteAction) { CommandPaletteView(app: app, feed: app.feed) }
        .onAppear { LinkService.register(app) }
        .dropDestination(for: URL.self) { urls, _ in urls.contains { app.openLink(in: $0.absoluteString) } }
        .sheet(isPresented: $app.showLogin) {
            LoginSheet(onPageFinished: { Task { await app.loginPageFinished() } },
                       onCancel: { app.showLogin = false })
        }
        // 单元测试以 App 为宿主：不联网、不读登录状态
        .task { if !AppModel.isRunningTests { app.start() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            app.appBecameActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            app.appResignedActive()
        }
    }

    @ViewBuilder private var statusBar: some View {
        if let p = app.exporter.progress {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在导出 Markdown \(p.done)/\(p.total) 页")
                Button("取消") { app.exporter.cancel() }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 12)
        } else if let message = app.exporter.message {
            HStack(spacing: 8) {
                Image(systemName: message.hasPrefix("导出失败") ? "exclamationmark.triangle" : "checkmark.circle")
                Text(message)
                Button { app.exporter.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 12)
        } else if let message = app.statusMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                Text(message)
                Button("重试") { Task { await app.refreshAccount() } }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 12)
        }
    }
}
