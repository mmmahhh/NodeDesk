import AppKit
import SwiftUI

/// ⌘L：粘贴或输入帖子链接；剪贴板里有帖子链接时预先填好
struct OpenLinkSheet: View {
    @ObservedObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isInvalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("打开帖子链接").font(.headline)
            TextField("https://www.nodeseek.com/post-123-1", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 360)
                .onSubmit(open)
            if isInvalid {
                Text("不是 NodeSeek 帖子链接").font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("打开", action: open)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .onAppear { text = app.openLinkPrefill }
    }

    private func open() {
        if app.openLink(in: text) { dismiss() } else { isInvalid = true }
    }
}

/// 系统「服务」菜单：在任何 App 里选中链接 → 右键 → 服务 → 在 NodeDesk 中打开（Info.plist 的 NSServices）
@MainActor
final class LinkService: NSObject {
    private static let shared = LinkService()
    private weak var app: AppModel?

    static func register(_ app: AppModel) {
        shared.app = app
        NSApp.servicesProvider = shared
        NSUpdateDynamicServices()
    }

    @objc func openLink(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let text = pboard.string(forType: .URL) ?? pboard.string(forType: .string) ?? ""
        NSApp.activate()
        if app?.openLink(in: text) != true {
            error.pointee = "不是 NodeSeek 帖子链接" as NSString
            app?.showOpenLink = true
        }
    }
}
