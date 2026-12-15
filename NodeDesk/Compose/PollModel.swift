import Foundation

/// 发起投票的过程状态。投票创建后不可修改、也删不掉，所以：
/// - 同一时间只创建一个（弹窗关了再开也看到同一个状态）；
/// - 发出前核对会话和编辑目标，换号时取消还没发出的请求；
/// - 结果不明（超时、桥中断、返回格式不对）时提示「可能已经创建」，再生成前要多确认一次；
/// - 每个编辑框的未处理结果分开存，别的编辑框创建投票不会冲掉。
@MainActor
final class PollModel: ObservableObject {
    enum Outcome: Equatable {
        /// 已创建但编辑框已经换了内容，没插入：把写法给用户手动贴
        case orphaned(id: Int)
        /// 确定没建成（站点明确拒绝或请求没到站点）
        case failed(String)
        /// 不知道建没建成
        case unknown
    }

    /// 正在创建的编辑框（全 App 同时只有一个）
    @Published private(set) var creating: String?
    /// 各编辑框上一次没处理完的结果
    @Published private(set) var outcomes: [String: Outcome] = [:]
    var sessionProvider: @MainActor () -> Int = { 0 }
    private let create: @MainActor (PollDraft) async throws -> Int
    private var task: Task<Void, Never>?
    /// 每次提交 / 取消都加一：被取消的旧任务回来时不能改掉新任务的状态
    private var generation = 0

    init(create: @escaping @MainActor (PollDraft) async throws -> Int) {
        self.create = create
    }

    var isCreating: Bool { creating != nil }

    /// 这个编辑框上次的结果是「不明」：再生成前提示可能重复
    func isUnknown(for editor: String) -> Bool { outcomes[editor] == .unknown }

    func message(for editor: String) -> (text: String, isWarning: Bool)? {
        switch outcomes[editor] {
        case .orphaned(let id):
            ("投票已创建，但编辑框已经换了内容，没有插入。需要的话手动粘贴：\(PollDraft.embed(id: id).trimmingCharacters(in: .whitespaces))", true)
        case .failed(let text): (text, false)
        case .unknown: ("不确定投票有没有创建成功（可能已经建好了）。先到网页上看看，确实没有再重新生成。", true)
        case nil: nil
        }
    }

    /// 已经确认过的创建。isStillValid 在任务开始时和返回后各核对一次；返回 false 不会插入。
    /// shortcut: 任务开始后到 SiteBridge 真正发出之间（等并发许可 / 页面就绪）切帖或清稿不会拦下请求，
    /// 结果会进「已创建未插入」并给出 id；要彻底拦住得让桥在派发前回调核对，桥支持前置检查时再改
    func submit(_ draft: PollDraft, editor: String, isStillValid: @escaping @MainActor () -> Bool,
                insert: @escaping @MainActor (String) -> Void, onInserted: @escaping @MainActor () -> Void) {
        guard !isCreating, draft.validationMessage == nil, isStillValid() else { return }
        let session = sessionProvider()
        let previous = outcomes[editor]
        generation += 1
        let gen = generation
        creating = editor
        task = Task {
            // 取消（换号 / 退出）之后：不发；已经发了的结果也不插到任何地方
            @MainActor func isCurrent() -> Bool { !Task.isCancelled && gen == generation && session == sessionProvider() }
            guard isCurrent(), isStillValid() else { return finish(gen, editor, previous) }
            do {
                let id = try await create(draft)
                guard isCurrent() else { return finish(gen, editor, nil) }
                guard isStillValid() else { return finish(gen, editor, .orphaned(id: id)) }
                insert(PollDraft.embed(id: id))
                finish(gen, editor, nil)
                onInserted()
            } catch {
                guard isCurrent() else { return finish(gen, editor, nil) }
                finish(gen, editor, Self.outcome(for: error))
            }
        }
    }

    /// 换号 / 退出：取消还没发出的请求，清掉旧账号的结果
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        creating = nil
        outcomes = [:]
    }

    private func finish(_ gen: Int, _ editor: String, _ outcome: Outcome?) {
        guard gen == generation else { return }
        task = nil
        creating = nil
        outcomes[editor] = outcome
    }

    /// 站点明确拒绝，或请求确定没到站点（本地校验、未登录、需要验证、限流）才算「没建成」；
    /// 桥中断（bridgeUnavailable）、超时、非 2xx 等可能发生在请求生效之后，都当结果不明
    nonisolated static func outcome(for error: Error) -> Outcome {
        if let rejected = error as? PollRejected { return .failed(rejected.message) }
        let e = SiteError.from(error)
        switch e {
        case .badPath: return .failed("标题或选项不对")
        case .challenge: return .failed("验证已完成，请重新生成")
        case .notLoggedIn, .rateLimited: return .failed(e.localizedDescription)
        default: return .unknown
        }
    }
}
