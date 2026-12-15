import Foundation

/// 一条要发的系统通知
struct UnreadNotice: Equatable, Sendable {
    let title: String
    let body: String
    /// 点开后切到收件箱的哪个分栏
    let tab: InboxModel.Tab
}

enum UnreadDiff {
    /// 只在某项比基线增加时生成通知；首次取到（无基线）不通知
    static func notice(old: UnreadCounts?, new: UnreadCounts) -> UnreadNotice? {
        guard let old else { return nil }
        let reply = max(new.reply - old.reply, 0), atMe = max(new.atMe - old.atMe, 0), message = max(new.message - old.message, 0)
        var parts: [String] = []
        if reply > 0 { parts.append("\(reply) 条新回复") }
        if atMe > 0 { parts.append("\(atMe) 条新的 @我") }
        if message > 0 { parts.append("\(message) 条新私信") }
        guard !parts.isEmpty else { return nil }
        let tab: InboxModel.Tab = reply > 0 ? .reply : atMe > 0 ? .atMe : .messages
        return UnreadNotice(title: "NodeDesk", body: parts.joined(separator: "、"), tab: tab)
    }
}

/// 未读数轮询：前台 90 秒、后台 5 分钟（通知关闭时后台不轮询）。始终只有一个轮询任务。
@MainActor
final class UnreadPoller {
    static let foregroundInterval: Duration = .seconds(90)
    static let backgroundInterval: Duration = .seconds(300)

    private(set) var baseline: UnreadCounts?
    private(set) var isRunning = false
    /// 登录后才为 true；未登录时前后台切换不会启动轮询
    private(set) var isEnabled = false
    var isForeground = true
    var notificationsEnabled = true

    private let fetch: @MainActor () async throws -> UnreadCounts
    private let onCounts: @MainActor (UnreadCounts) -> Void
    private let deliver: @MainActor (UnreadNotice) -> Void
    private let sleep: @MainActor (Duration) async throws -> Void
    private var task: Task<Void, Never>?
    private var serial = 0
    /// 采样序号：只接受比已采用的更新的结果（即时刷新和轮询可能交错返回）
    private var issued = 0
    private var applied = 0

    init(fetch: @escaping @MainActor () async throws -> UnreadCounts,
         onCounts: @escaping @MainActor (UnreadCounts) -> Void,
         deliver: @escaping @MainActor (UnreadNotice) -> Void,
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.fetch = fetch
        self.onCounts = onCounts
        self.deliver = deliver
        self.sleep = sleep
    }

    /// 登录后启用并开始轮询
    func enable() {
        isEnabled = true
        start()
    }

    /// 按当前前后台状态（重新）开始轮询；先取消旧任务
    func start() {
        stopTask()
        guard isEnabled, isForeground || notificationsEnabled else { isRunning = false; return }
        isRunning = true
        let serial = serial
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, serial == self.serial else { return }
                await self.sample(serial: serial)
                guard serial == self.serial else { return }
                let interval = self.isForeground ? Self.foregroundInterval : Self.backgroundInterval
                do { try await self.sleep(interval) } catch { return }
            }
        }
    }

    /// 立即取一次（如标记已读后），和轮询走同一套序号核对
    func refreshNow() {
        guard isEnabled else { return }
        let serial = serial
        Task { await sample(serial: serial) }
    }

    private func sample(serial: Int) async {
        issued += 1
        let seq = issued
        guard let counts = try? await fetch(), serial == self.serial, seq > applied else { return }
        applied = seq
        record(counts)
    }

    /// 停止轮询；旧任务晚到的结果作废
    func stop() {
        stopTask()
        isRunning = false
    }

    /// 退出登录 / 换账号：停用、停止并清空基线，下次首个结果只设基线
    func reset() {
        isEnabled = false
        stop()
        baseline = nil
    }

    /// 前后台切换只调整已启用的轮询
    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        if isEnabled { start() }
    }

    /// 一次有效采样：基线总是推进到最新；只有「在后台 + 开着通知 + 有增加」才发通知
    func record(_ counts: UnreadCounts) {
        onCounts(counts)
        if !isForeground, notificationsEnabled, let notice = UnreadDiff.notice(old: baseline, new: counts) {
            deliver(notice)
        }
        baseline = counts
    }

    private func stopTask() {
        serial += 1
        task?.cancel()
        task = nil
    }
}
