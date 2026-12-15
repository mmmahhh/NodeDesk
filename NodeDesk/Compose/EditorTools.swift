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

/// 编辑器下方的工具：表情、图片，以及上传进度
struct EditorTools: View {
    @ObservedObject var uploads: ImageUploadModel
    let editor: String
    let isStillValid: @MainActor () -> Bool
    let insert: @MainActor (String) -> Void
    /// 由编辑器持有：表情面板开着时编辑器不能收起（否则弹出框的锚点没了）
    @Binding var showStickers: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button { showStickers.toggle() } label: { Image(systemName: "face.smiling") }
                .buttonStyle(.borderless)
                .help("表情")
                .popover(isPresented: $showStickers, arrowEdge: .bottom) {
                    StickerPicker { insert($0); showStickers = false }
                }
            Button(action: pickImages) { Image(systemName: "photo") }
                .buttonStyle(.borderless)
                .help("上传图片到 NodeImage")
                .disabled(uploads.isUploading(editor))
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
