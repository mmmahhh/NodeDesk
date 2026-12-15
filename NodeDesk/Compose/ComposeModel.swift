import Foundation

@MainActor
protocol NewPostSource: AnyObject {
    func newDiscussion(title: String, category: String, content: String) async throws -> Int?
}

extension SiteClient: NewPostSource {}

/// 发新帖的草稿和发送状态（单实例窗口共用一份）
@MainActor
final class ComposeModel: ObservableObject {
    static let maxTitle = 80
    /// 发到内板站点会扣 5 鸡腿
    static let paidCategory = "inside"

    @Published var category = "daily"
    @Published var title = ""
    @Published var content = ""
    @Published private(set) var isSending = false
    @Published var error: String?
    /// 等用户确认扣鸡腿的快照
    @Published var paidConfirm: Snapshot?
    /// 草稿清空时变化；图片上传写回前核对
    private(set) var draftSerial = 0
    private var sendTask: Task<Void, Never>?

    struct Snapshot: Equatable, Identifiable {
        let session: Int
        let category: String
        let title: String
        let content: String
        var id: Int { session }
    }

    private let source: NewPostSource
    /// 当前会话号，由 AppModel 提供
    var sessionProvider: @MainActor () -> Int = { 0 }

    init(source: NewPostSource) {
        self.source = source
    }

    private func session() -> Int { sessionProvider() }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var validationMessage: String? {
        if trimmedTitle.isEmpty { return "请填写标题" }
        if trimmedTitle.count > Self.maxTitle { return "标题最多 \(Self.maxTitle) 个字" }
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写正文" }
        return nil
    }

    /// 点「发布」：内板先确认，其他直接发。返回成功后的新帖 id 由 onPosted 处理。
    func submit(onPosted: @escaping @MainActor (Int?) -> Void) {
        guard !isSending, validationMessage == nil else { return }
        let snap = Snapshot(session: session(), category: category, title: trimmedTitle, content: content)
        if snap.category == Self.paidCategory {
            paidConfirm = snap
        } else {
            send(snap, onPosted: onPosted)
        }
    }

    func confirmPaid(onPosted: @escaping @MainActor (Int?) -> Void) {
        guard let snap = paidConfirm else { return }
        paidConfirm = nil
        send(snap, onPosted: onPosted)
    }

    func clear() {
        title = ""
        content = ""
        error = nil
        paidConfirm = nil
        draftSerial += 1
    }

    /// 退出登录 / 换账号：取消还没发出的发帖，再清草稿
    func reset() {
        sendTask?.cancel()
        sendTask = nil
        isSending = false
        clear()
    }

    private func send(_ snap: Snapshot, onPosted: @escaping @MainActor (Int?) -> Void) {
        // 确认之后会话变了（退出 / 换账号）：不发
        guard snap.session == session(), !isSending else { return }
        isSending = true
        error = nil
        sendTask = Task {
            defer { if !Task.isCancelled { isSending = false } }
            // 任务真正开始时再核对一次（之后 SiteBridge 发出前还会检查任务是否已取消）
            guard !Task.isCancelled, snap.session == session() else { return }
            do {
                let id = try await source.newDiscussion(title: snap.title, category: snap.category, content: snap.content)
                guard snap.session == session() else { return }
                // 发送期间改过的内容不清
                if title.trimmingCharacters(in: .whitespacesAndNewlines) == snap.title, content == snap.content { clear() }
                onPosted(id)
            } catch {
                guard snap.session == session() else { return }
                let e = SiteError.from(error)
                if !e.isSilent { self.error = e == .challenge ? "验证已完成，请重新发布" : e.localizedDescription }
            }
        }
    }
}
