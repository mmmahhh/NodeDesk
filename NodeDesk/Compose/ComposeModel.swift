import Foundation

@MainActor
protocol NewPostSource: AnyObject {
    func newDiscussion(title: String, category: String, content: String, rank: Int) async throws -> Int?
}

/// 帖子阅读限制（站点的 rank）：0 公开、Lv1…Lv当前等级、255 私有
enum ReadLimit {
    static let publicRank = 0
    static let privateRank = 255
    static let maxLevel = LevelProgress.extendedMaxLevel

    static func isValid(_ rank: Int) -> Bool { rank == privateRank || (0...maxLevel).contains(rank) }

    /// 可选项：公开、Lv1…Lv(myLevel)、私有。current 是草稿里已选的等级，等级资料还没到或变低时也照样列出，不悄悄改成公开
    static func options(myLevel: Int?, current: Int? = nil) -> [(rank: Int, title: String)] {
        let top = min(max(myLevel ?? 0, 0), maxLevel)
        var levels = top > 0 ? Array(1...top) : []
        if let current, current != publicRank, current != privateRank, isValid(current), !levels.contains(current) {
            levels.append(current)
        }
        return [(publicRank, "公开")] + levels.sorted().map { ($0, "Lv\($0)") } + [(privateRank, "私有")]
    }
}

extension SiteClient: NewPostSource {}

/// 发新帖的草稿和发送状态（单实例窗口共用一份）
@MainActor
final class ComposeModel: ObservableObject {
    static let maxTitle = 80
    /// 发到内板站点会扣 5 鸡腿
    static let paidCategory = "inside"

    @Published var category = "daily" { didSet { saveDraft() } }
    @Published var title = "" { didSet { saveDraft() } }
    @Published var content = "" { didSet { saveDraft() } }
    /// 阅读限制，随草稿保存（读回时不会悄悄变成公开）
    @Published var rank = ReadLimit.publicRank { didSet { saveDraft() } }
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
        let rank: Int
        /// 身份代次（只增不减）：A→B→A 换回来也不会认旧快照
        let identity: Int
        var id: Int { session }
    }

    private let source: NewPostSource
    private let defaults: UserDefaults
    /// 草稿属于哪个账号；nil（访客 / 还没确认身份）时不保存也不读回
    private(set) var owner: Int?
    private var identity = 0
    private var isLoadingDraft = false
    /// 当前会话号，由 AppModel 提供
    var sessionProvider: @MainActor () -> Int = { 0 }

    enum DraftKey {
        static let owner = "newPostDraft.owner", title = "newPostDraft.title", content = "newPostDraft.content"
        static let category = "newPostDraft.category", rank = "newPostDraft.rank"
        static let all = [owner, title, content, category, rank]
    }

    init(source: NewPostSource, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
    }

    /// 登录身份确认后调用：同一账号读回草稿，别的账号的存档删掉；变成访客只清内存。
    /// 身份变了：旧账号还没发出 / 待确认的发帖和进行中的图片上传都作废
    func setOwner(_ uid: Int?) {
        guard uid != owner else { return }
        identity += 1
        if owner != nil {
            sendTask?.cancel()
            sendTask = nil
            isSending = false
            paidConfirm = nil
            error = nil
            draftSerial += 1
            withoutSaving { clearFields() }
        }
        owner = uid
        guard let uid else { return }
        guard defaults.object(forKey: DraftKey.owner) as? Int == uid else {
            DraftKey.all.forEach(defaults.removeObject)
            return
        }
        withoutSaving {
            title = defaults.string(forKey: DraftKey.title) ?? ""
            content = defaults.string(forKey: DraftKey.content) ?? ""
            if let c = defaults.string(forKey: DraftKey.category), c.wholeMatch(of: SiteClient.categoryPattern) != nil { category = c }
            let r = defaults.integer(forKey: DraftKey.rank)
            rank = ReadLimit.isValid(r) ? r : ReadLimit.publicRank
        }
    }

    private func withoutSaving(_ body: () -> Void) {
        isLoadingDraft = true
        body()
        isLoadingDraft = false
    }

    /// 草稿自动保存（UserDefaults 自己会合并写盘）；标题正文都空时删掉存档
    private func saveDraft() {
        guard !isLoadingDraft, let owner else { return }
        if title.isEmpty && content.isEmpty {
            DraftKey.all.forEach(defaults.removeObject)
            return
        }
        defaults.set(owner, forKey: DraftKey.owner)
        defaults.set(title, forKey: DraftKey.title)
        defaults.set(content, forKey: DraftKey.content)
        defaults.set(category, forKey: DraftKey.category)
        defaults.set(rank, forKey: DraftKey.rank)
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
        let snap = Snapshot(session: session(), category: category, title: trimmedTitle, content: content,
                            rank: ReadLimit.isValid(rank) ? rank : ReadLimit.publicRank, identity: identity)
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

    /// 清空草稿（存档也删掉：发布成功、退出 / 换号都走这里，下一个账号看不到）
    func clear() {
        clearFields()
        error = nil
        paidConfirm = nil
        draftSerial += 1
    }

    private func clearFields() {
        title = ""
        content = ""
        rank = ReadLimit.publicRank
    }

    /// 退出登录 / 换账号：取消还没发出的发帖，再清草稿
    func reset() {
        sendTask?.cancel()
        sendTask = nil
        isSending = false
        clear()
    }

    /// 快照还属于当前会话和当前身份；任务里还要求没被取消（取消是协作式的，返回值可能照样回来）
    private func isCurrent(_ snap: Snapshot) -> Bool {
        snap.session == session() && snap.identity == identity && !Task.isCancelled
    }

    private func send(_ snap: Snapshot, onPosted: @escaping @MainActor (Int?) -> Void) {
        // 确认之后会话或账号变了（退出 / 换账号）：不发
        guard isCurrent(snap), !isSending else { return }
        isSending = true
        error = nil
        sendTask = Task {
            defer { if !Task.isCancelled { isSending = false } }
            // 任务真正开始时再核对一次（之后 SiteBridge 发出前还会检查任务是否已取消）
            guard isCurrent(snap) else { return }
            do {
                let id = try await source.newDiscussion(title: snap.title, category: snap.category, content: snap.content, rank: snap.rank)
                guard isCurrent(snap) else { return }
                // 发送期间改过任何一项（标题、正文、版块、阅读限制）都不清
                if title.trimmingCharacters(in: .whitespacesAndNewlines) == snap.title, content == snap.content,
                   category == snap.category, rank == snap.rank { clear() }
                onPosted(id)
            } catch {
                guard isCurrent(snap) else { return }
                let e = SiteError.from(error)
                if !e.isSilent { self.error = e == .challenge ? "验证已完成，请重新发布" : e.localizedDescription }
            }
        }
    }
}
