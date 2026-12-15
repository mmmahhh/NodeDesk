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
    var isForeground = true
    var notificationsEnabled = true

    private let fetch: @MainActor () async throws -> UnreadCounts
    private let onCounts: @MainActor (UnreadCounts) -> Void
    private let deliver: @MainActor (UnreadNotice) -> Void
    private let sleep: @MainActor (Duration) async throws -> Void
    private var task: Task<Void, Never>?
    private var serial = 0

    init(fetch: @escaping @MainActor () async throws -> UnreadCounts,
         onCounts: @escaping @MainActor (UnreadCounts) -> Void,
         deliver: @escaping @MainActor (UnreadNotice) -> Void,
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.fetch = fetch
        self.onCounts = onCounts
        self.deliver = deliver
        self.sleep = sleep
    }

    /// 开始（或按当前前后台状态重新开始）轮询；先取消旧任务
    func start() {
        stopTask()
        guard isForeground || notificationsEnabled else { isRunning = false; return }
        isRunning = true
        let serial = serial
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, serial == self.serial else { return }
                if let counts = try? await self.fetch(), serial == self.serial, !Task.isCancelled {
                    self.record(counts)
                }
                guard let self = Optional(self), serial == self.serial else { return }
                let interval = self.isForeground ? Self.foregroundInterval : Self.backgroundInterval
                do { try await self.sleep(interval) } catch { return }
            }
        }
    }

    /// 停止轮询；旧任务晚到的结果作废
    func stop() {
        stopTask()
        isRunning = false
    }

    /// 退出登录 / 换账号：停止并清空基线，下次首个结果只设基线
    func reset() {
        stop()
        baseline = nil
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        if isRunning || foreground { start() }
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
