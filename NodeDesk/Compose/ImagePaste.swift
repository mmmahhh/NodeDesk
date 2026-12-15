import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 剪贴板里能上传的图片
enum PastedImages: Equatable {
    /// 在访达里复制的图片文件
    case files([URL])
    /// 截图等直接在剪贴板里的图片数据（PNG 或 TIFF，原样，转换在后台做）
    case image(Data)

    /// 解码像素上限（约 8K × 5K），防止超大图片在内存里解开
    nonisolated static let maxPixels = 40_000_000
    /// 只有 ⌘ 一个快捷修饰键（忽略 Caps Lock、Fn 等）
    nonisolated static func isPasteShortcut(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .control, .option, .shift]) == .command
    }

    /// PNG 的 IEND 块（长度 0 + "IEND" + CRC）
    nonisolated static let pngTrailer: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]

    /// 剪贴板里有可上传的图片就返回；纯文字（或文字和图片都有，比如从网页复制的一段）返回 nil，照常粘贴文字
    @MainActor
    static func read(_ pb: NSPasteboard) -> PastedImages? {
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            let images = urls.filter { UploadFile.types[$0.pathExtension.lowercased()] != nil }
            return images.count == urls.count ? .files(images) : nil
        }
        guard pb.string(forType: .string) == nil else { return nil }
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) { return .image(data) }
        return nil
    }

    /// 转成可上传的文件：先只读头部拿尺寸，超过像素上限直接拒绝（不解码）；
    /// 能完整解码的 PNG 且不超限直接用；否则转 PNG，超限再转 JPEG 0.85，还超就拒绝
    nonisolated static func encode(_ data: Data, name base: String, maxPixels: Int = maxPixels) -> Result<UploadFile, UploadError> {
        let png = base + ".png"
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return .failure(.unreadable(png)) }
        guard width * height <= maxPixels else { return .failure(.tooLarge(png)) }
        let decode = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, decode) else { return .failure(.unreadable(png)) }
        // ImageIO 对截断的 PNG 也报完整（缺的像素补空），所以原样上传只限以 IEND 块收尾的 PNG；其余一律重新编码
        if CGImageSourceGetType(source) as String? == UTType.png.identifier, data.count <= NodeImageClient.maxBytes,
           data.suffix(pngTrailer.count).elementsEqual(pngTrailer) {
            return .success(UploadFile(name: png, mime: "image/png", data: data))
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if let out = rep.representation(using: .png, properties: [:]), out.count <= NodeImageClient.maxBytes {
            return .success(UploadFile(name: png, mime: "image/png", data: out))
        }
        let jpg = base + ".jpg"
        if let out = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]), out.count <= NodeImageClient.maxBytes {
            return .success(UploadFile(name: jpg, mime: "image/jpeg", data: out))
        }
        return .failure(.tooLarge(png))
    }
}

/// 编辑器里 ⌘V 粘贴图片：自动上传到 NodeImage 并插入链接；剪贴板是文字时照常粘贴。
/// TextEditor 只认文字，图片粘贴进去什么也不会发生，所以在按键层面拦下 ⌘V。
/// shortcut: 只拦 ⌘V 按键，菜单栏「编辑 → 粘贴」点出来的不走这里；需要时改成替换 NSTextView 的 paste:
struct ImagePasteModifier: ViewModifier {
    @ObservedObject var uploads: ImageUploadModel
    let editor: String
    let isFocused: Bool
    let isStillValid: @MainActor () -> Bool
    let insert: @MainActor (String) -> Void
    @State private var box = Box()

    @MainActor
    final class Box {
        var monitor: Any?
        weak var window: NSWindow?
        var handle: (@MainActor (PastedImages) -> Void)?
        var isFocused = false
    }

    func body(content: Content) -> some View {
        // 每次刷新换上最新的回调（isStillValid 要在粘贴时才取会话和草稿代次）
        box.isFocused = isFocused
        box.handle = { [uploads, editor, isStillValid, insert] pasted in
            switch pasted {
            case .files(let urls): uploads.upload(urls, editor: editor, isStillValid: isStillValid, insert: insert)
            case .image(let data): uploads.upload(pastedImage: data, editor: editor, isStillValid: isStillValid, insert: insert)
            }
        }
        return content
            .background(WindowReader { box.window = $0 })
            .onAppear(perform: install)
            .onDisappear(perform: remove)
    }

    private func install() {
        guard box.monitor == nil else { return }
        let box = box
        box.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard PastedImages.isPasteShortcut(event.modifierFlags),
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
            // 本地事件监视器在主线程回调
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard box.isFocused, let window = box.window, event.window === window,
                      window.firstResponder is NSTextView,
                      let pasted = PastedImages.read(.general) else { return false }
                box.handle?(pasted)
                return true
            }
            return handled ? nil : event
        }
    }

    private func remove() {
        if let monitor = box.monitor { NSEvent.removeMonitor(monitor) }
        box.monitor = nil
    }
}

/// 拿到视图所在的窗口
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Probe(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) { onWindow(view.window) }

    private final class Probe: NSView {
        let onWindow: (NSWindow?) -> Void
        init(onWindow: @escaping (NSWindow?) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { onWindow(window) }
    }
}
