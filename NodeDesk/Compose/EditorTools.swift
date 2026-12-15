import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StickerGroup: Decodable, Identifiable {
    let group: String
    let name: String
    let files: [String]
    var id: String { group }

    /// 站点短代码：分组 + 去扩展名的文件名，如 :ac01:
    func code(_ file: String) -> String { ":\(group)\((file as NSString).deletingPathExtension):" }
    func url(_ file: String) -> URL? { URL(string: "https://www.nodeseek.com/static/image/sticker/\(group)/\(file)") }

    /// 打包的快照（shortcut: 站点新增表情需要更新 stickers.json）
    static let all: [StickerGroup] = Bundle.main.url(forResource: "stickers", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode([StickerGroup].self, from: $0) } ?? []
}

/// 编辑器工具栏（样式同站点编辑器）：粗体、斜体、标题、链接、图片、代码、引用、列表、表情、（可选）投票，图标在上文字在下；
/// 可选的预览开关；右边是上传进度和错误
struct EditorTools: View {
    @ObservedObject var uploads: ImageUploadModel
    let editor: String
    let isStillValid: @MainActor () -> Bool
    let insert: @MainActor (String) -> Void
    /// 由编辑器持有：表情面板开着时编辑器不能收起（否则弹出框的锚点没了）
    @Binding var showStickers: Bool
    /// 编辑框有焦点时格式片段插在光标处
    var isFocused = false
    /// 给了就显示「预览」开关（回复框用；发帖窗口有自己的编辑 / 对照 / 预览切换）
    var preview: Binding<Bool>?
    /// 给了就显示「投票」（发帖、回复用；私信不用）。由编辑器持有，弹窗开着时编辑器不收起
    var poll: (open: Binding<Bool>, model: PollModel)?
    /// 按钮所在的窗口：只往这个窗口的正文编辑框插（不用 keyWindow，App 在后台或开着多个窗口时会插错地方）
    @State private var window = EditorInsert.WindowRef()

    /// 片段同站点编辑器
    static let snippets: [(icon: String, title: String, snippet: String)] = [
        ("bold", "粗体", "**加粗文字**"),
        ("italic", "斜体", "*斜体文字*"),
        ("H", "标题", "\n## 标题\n"),
        ("link", "链接", "[链接文字](https://)"),
    ]
    static let blockSnippets: [(icon: String, title: String, snippet: String)] = [
        ("chevron.left.forwardslash.chevron.right", "代码", "\n```\n代码内容\n```\n"),
        ("quote.opening", "引用", "\n> 引用内容\n"),
        ("list.bullet", "列表", "\n- 列表项\n- 列表项\n"),
    ]

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(Self.snippets, id: \.title) { item in
                    ToolButton(icon: item.icon, title: item.title) { put(item.snippet) }
                }
                ToolButton(icon: "photo", title: uploads.isUploading(editor) ? "上传中" : "图片", action: pickImages)
                    .help("上传图片到 NodeImage（也可以直接 ⌘V 粘贴或拖进来）")
                    .disabled(uploads.isUploading(editor))
                ForEach(Self.blockSnippets, id: \.title) { item in
                    ToolButton(icon: item.icon, title: item.title) { put(item.snippet) }
                }
                ToolButton(icon: "face.smiling", title: "表情") { showStickers.toggle() }
                    .popover(isPresented: $showStickers, arrowEdge: .bottom) {
                        StickerPicker { insert($0); showStickers = false }
                    }
                if let poll {
                    ToolButton(icon: "chart.bar", title: "投票") { poll.open.wrappedValue = true }
                        .help("发起投票")
                        .popover(isPresented: poll.open, arrowEdge: .bottom) {
                            PollEditor(model: poll.model, editor: editor, isStillValid: isStillValid, insert: put,
                                       onDone: { poll.open.wrappedValue = false })
                        }
                }
                if let preview {
                    ToolButton(icon: preview.wrappedValue ? "eye.fill" : "eye", title: "预览", isOn: preview.wrappedValue) {
                        preview.wrappedValue.toggle()
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(.background))
            .overlay(Capsule().stroke(.separator))
            .background(WindowReader { [window] in window.window = $0 })
            if let p = uploads.progress[editor] {
                ProgressView().controlSize(.small)
                Text("上传中 \(p.done)/\(p.total)").font(.caption).foregroundStyle(.secondary)
            }
            if let error = uploads.error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(1)
                Button { uploads.error = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
        }
    }

    private func put(_ snippet: String) {
        EditorInsert.insert(snippet, into: window.window, isFocused: isFocused, fallback: insert)
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .gif, .webP]
        panel.message = "选择要上传到 NodeImage 的图片（单张 ≤ 10 MB，一次最多 9 张）"
        guard panel.runModal() == .OK else { return }
        upload(panel.urls)
    }

    func upload(_ urls: [URL]) {
        uploads.upload(urls, editor: editor, isStillValid: isStillValid, insert: insert)
    }
}

/// 工具栏里的一个按钮：图标在上、文字在下
private struct ToolButton: View {
    let icon: String
    let title: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                // 「标题」用字母 H（SF Symbols 没有合适的）
                Group {
                    if icon == "H" { Text("H").font(.system(size: 16, weight: .medium)) } else { Image(systemName: icon) }
                }
                .font(.system(size: 15, weight: .medium))
                .frame(height: 18)
                Text(title).font(.system(size: 11))
            }
            .frame(minWidth: 38)
            .padding(.vertical, 2)
            .foregroundStyle(isOn ? Color.accentColor : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 在编辑框的光标处插入文字（走 NSTextView，能撤销）；编辑框没焦点时交给 fallback 追加到末尾
enum EditorInsert {
    final class WindowRef {
        weak var window: NSWindow?
    }

    @MainActor
    static func insert(_ text: String, into window: NSWindow?, isFocused: Bool, fallback: @MainActor (String) -> Void) {
        // 只认这个编辑器自己有焦点、且它所在窗口的第一响应者是正文编辑框（标题框的字段编辑器也是 NSTextView，要排除）
        guard isFocused, let view = window?.firstResponder as? NSTextView, view.isEditable, !view.isFieldEditor else {
            fallback(text)
            return
        }
        // 程序改字的标准做法：先问 shouldChangeText（登记撤销），改完 didChangeText（通知 SwiftUI 绑定）
        let range = view.selectedRange()
        guard view.shouldChangeText(in: range, replacementString: text) else { return fallback(text) }
        view.replaceCharacters(in: range, with: text)
        view.didChangeText()
        view.setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
    }
}

/// 拖图片文件进编辑器
struct ImageDropModifier: ViewModifier {
    @ObservedObject var uploads: ImageUploadModel
    let editor: String
    let isStillValid: @MainActor () -> Bool
    let insert: @MainActor (String) -> Void

    func body(content: Content) -> some View {
        content.dropDestination(for: URL.self) { urls, _ in
            let images = urls.filter { $0.isFileURL && UploadFile.types[$0.pathExtension.lowercased()] != nil }
            guard !images.isEmpty else { return false }
            uploads.upload(images, editor: editor, isStillValid: isStillValid, insert: insert)
            return true
        }
    }
}

struct StickerPicker: View {
    let pick: (String) -> Void
    @State private var group = StickerGroup.all.first?.group ?? ""

    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $group) {
                ForEach(StickerGroup.all) { Text($0.name).tag($0.group) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let g = StickerGroup.all.first(where: { $0.group == group }) {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: 6), count: 7), spacing: 6) {
                        ForEach(g.files, id: \.self) { file in
                            Button { pick(g.code(file)) } label: { StickerImage(url: g.url(file)) }
                                .buttonStyle(.borderless)
                                .help(g.code(file))
                        }
                    }
                    .padding(4)
                }
            }
        }
        .padding(10)
        .frame(width: 420, height: 320)
    }
}

private struct StickerImage: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() } else { RoundedRectangle(cornerRadius: 6).fill(.quaternary) }
        }
        .frame(width: 48, height: 48)
        .task(id: url) { if let url { image = await ImageCache.shared.image(url: url) } }
    }
}
