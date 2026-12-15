import Foundation

/// 编辑器里的图片上传。每批绑定「编辑目标 + 写回前核对」：发送成功清稿、切换目标、退出登录后晚到的结果都丢弃。
@MainActor
final class ImageUploadModel: ObservableObject {
    @Published private(set) var progress: [String: (done: Int, total: Int)] = [:]
    @Published var error: String?

    private let client: NodeImageClient
    private let key: () -> String?
    private var tasks: [String: Task<Void, Never>] = [:]

    init(client: NodeImageClient = NodeImageClient(), key: @escaping () -> String? = { KeychainItem.nodeImageKey.read() }) {
        self.client = client
        self.key = key
    }

    func isUploading(_ editor: String) -> Bool { progress[editor] != nil }

    /// - editor：编辑器标识（如 "reply:123"、"compose"），同一编辑器同时只跑一批
    /// - isStillValid：写回前调用，核对会话和草稿代次
    func upload(_ urls: [URL], editor: String, isStillValid: @escaping @MainActor () -> Bool,
                insert: @escaping @MainActor (String) -> Void) {
        guard !urls.isEmpty, !isUploading(editor) else { return }
        guard let key = key(), !key.isEmpty else { error = UploadError.noKey.localizedDescription; return }
        error = nil
        progress[editor] = (0, urls.count)
        tasks[editor] = Task { [client] in
            defer {
                self.progress[editor] = nil
                self.tasks[editor] = nil
            }
            let files: [UploadFile]
            do {
                files = try await UploadFile.read(urls)
            } catch {
                if isStillValid() { self.error = error.localizedDescription }
                return
            }
            self.progress[editor] = (0, files.count)
            for (i, file) in files.enumerated() {
                if Task.isCancelled { return }
                do {
                    let url = try await client.upload(file, key: key)
                    guard !Task.isCancelled, isStillValid() else { return }
                    insert("![](\(url.absoluteString))")
                } catch {
                    guard !Task.isCancelled, isStillValid() else { return }
                    self.error = error.localizedDescription
                }
                self.progress[editor] = (i + 1, files.count)
            }
        }
    }

    /// 退出登录：取消所有上传
    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        progress = [:]
        error = nil
    }
}
