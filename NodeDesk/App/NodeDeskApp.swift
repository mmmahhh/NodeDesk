import AppKit
import SwiftUI

@main
struct NodeDeskApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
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
                Button("刷新") { app.refresh() }
                    .keyboardShortcut("r")
                Button("打开链接…") { app.openClipboardLink() }
                    .keyboardShortcut("l")
                Divider()
                if app.user == nil {
                    Button("登录…") { app.showLogin = true }
                } else {
                    Button("退出登录") { Task { await app.signOut() } }
                        .disabled(app.isSigningOut)
                }
            }
        }
    }

    static func showAbout() {
        let credits = NSAttributedString(
            string: "非官方第三方客户端，与 NodeSeek 官方无关。\n帖子内容版权归原作者和站点所有。\n界面参考 youbilin/nodeseek-theme（MIT）。",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
