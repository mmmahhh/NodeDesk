import Foundation

/// 编辑器里的图片上传。每批绑定「编辑目标 + 写回前核对」：发送成功清稿、切换目标、退出登录后晚到的结果都丢弃。
@MainActor
final class ImageUploadModel: ObservableObject {
    @Published private(set) var progress: [String: (done: Int, total: Int)] = [:]
    @Published var error: String?

    private let client: NodeImageClient
    private let key: () -> String?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var batches: [String: Int] = [:]
    private var batchSerial = 0

    init(client: NodeImageClient = NodeImageClient(), key: @escaping () -> String? = { KeychainItem.nodeImageKey.read() }) {
        self.client = client
        self.key = key
    }

    func isUploading(_ editor: String) -> Bool { progress[editor] != nil }

    /// 插入格式（设置里选），AppModel 同步
    var insertFormat: ImageInsertFormat = .markdown

    /// - editor：编辑器标识（如 "reply:123"、"compose"），同一编辑器同时只跑一批
    /// - isStillValid：写回前调用，核对会话和草稿代次
    func upload(_ urls: [URL], editor: String, isStillValid: @escaping @MainActor () -> Bool,
                insert: @escaping @MainActor (String) -> Void) {
        guard !urls.isEmpty else { return }
        start(count: urls.count, editor: editor, isStillValid: isStillValid, insert: insert) {
            try await UploadFile.read(urls)
        }
    }

    /// 粘贴的图片数据：在后台转换、校验大小后上传
    func upload(pastedImage data: Data, editor: String, now: Date = Date(), isStillValid: @escaping @MainActor () -> Bool,
                insert: @escaping @MainActor (String) -> Void) {
        let name = "paste-\(Int(now.timeIntervalSince1970))"
        start(count: 1, editor: editor, isStillValid: isStillValid, insert: insert) {
            [await Task.detached(priority: .userInitiated) { PastedImages.encode(data, name: name) }.value]
        }
    }

    private func start(count: Int, editor: String, isStillValid: @escaping @MainActor () -> Bool,
                       insert: @escaping @MainActor (String) -> Void,
                       read: @escaping @Sendable () async throws -> [Result<UploadFile, UploadError>]) {
        guard !isUploading(editor) else { error = "上一批图片还在上传，传完再试"; return }
        guard let key = key(), !key.isEmpty else { error = UploadError.noKey.localizedDescription; return }
        error = nil
        batchSerial += 1
        let batch = batchSerial
        let format = insertFormat
        batches[editor] = batch
        progress[editor] = (0, count)
        tasks[editor] = Task { [client] in
            // 只清理自己这一批：取消后新批次可能已经占了同一个编辑器
            defer {
                if self.batches[editor] == batch {
                    self.progress[editor] = nil
                    self.tasks[editor] = nil
                    self.batches[editor] = nil
                }
            }
            let results: [Result<UploadFile, UploadError>]
            do {
                results = try await read()
            } catch {
                if self.isCurrent(batch, editor), isStillValid() { self.error = error.localizedDescription }
                return
            }
            var failures: [String] = []
            for (i, result) in results.enumerated() {
                guard self.isCurrent(batch, editor) else { return }
                switch result {
                case .failure(let e):
                    failures.append(e.localizedDescription)
                case .success(let file):
                    do {
                        let url = try await client.upload(file, key: key)
                        guard self.isCurrent(batch, editor), isStillValid() else { return }
                        insert(format.text(for: url))
                    } catch {
                        guard self.isCurrent(batch, editor), isStillValid() else { return }
                        failures.append("\(file.name)：\(error.localizedDescription)")
                    }
                }
                self.progress[editor] = (i + 1, results.count)
            }
            if !failures.isEmpty, isStillValid() { self.error = failures.joined(separator: "；") }
        }
    }

    private func isCurrent(_ batch: Int, _ editor: String) -> Bool {
        !Task.isCancelled && batches[editor] == batch
    }

    /// 退出登录：取消所有上传
    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        batches = [:]
        progress = [:]
        error = nil
    }
}
