import AppKit
import SwiftUI

@main
struct NodeDeskApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        mainWindow
        extraScenes
    }

    @SceneBuilder private var mainWindow: some Scene {
        WindowGroup {
            ContentView(app: app)
                .frame(minWidth: 960, minHeight: 600)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 NodeDesk") { Self.showAbout() }
            }
            CommandGroup(replacing: .newItem) {}
            CommandMenu("站点") {
                NewPostCommand()
                Button("刷新") { app.refresh() }
                    .keyboardShortcut("r")
                Button("搜索帖子") { app.focusSearch() }
                    .keyboardShortcut("k")
                Button("打开链接…") { app.openClipboardLink() }
                    .keyboardShortcut("l")
                Button("导出为 Markdown…") { app.exportMarkdown() }
                    .keyboardShortcut("s")
                    .disabled(app.detail != .post || app.reader.info == nil || app.exporter.isExporting)
                Divider()
                if app.user == nil {
                    Button("登录…") { app.showLogin = true }
                } else {
                    Button("我的主页") { if let uid = app.user?.member_id { app.openUser(uid) } }
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                    Button("我的账户") { app.openAccount(.progress) }
                        .keyboardShortcut("a", modifiers: [.command, .shift])
                    Divider()
                    Button("退出登录") { Task { await app.signOut() } }
                        .disabled(app.isSigningOut)
                }
            }
        }
    }

    @SceneBuilder private var extraScenes: some Scene {
        // 单实例：重复 ⌘N 只会激活已有窗口
        Window("发新帖", id: "compose") {
            NewPostView(app: app, model: app.compose)
        }
        .defaultSize(width: 920, height: 660)
        Settings {
            SettingsView(app: app)
        }
    }

    static func showAbout() {
        let credits = NSAttributedString(
            string: "非官方第三方客户端，与 NodeSeek 官方无关。\n帖子内容版权归原作者和站点所有。\n界面参考 youbilin/nodeseek-theme（MIT）。",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}

/// 菜单里的「发新帖」：需要 openWindow 环境值，所以包成 View
private struct NewPostCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("发新帖…") { openWindow(id: "compose") }
            .keyboardShortcut("n")
    }
}
