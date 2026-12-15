import Foundation

/// 可取消的并发许可（站点请求上限 2）。全部在 MainActor 上，不需要锁。
@MainActor
final class PermitQueue {
    private let limit: Int
    private(set) var inUse = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    var waitingCount: Int { waiters.count }

    init(limit: Int = 2) {
        self.limit = limit
    }

    /// 拿到的许可必须 release；排队中被取消会抛 CancellationError。
    /// 取消和交接同时发生时，许可可能已交到手里：调用方拿到后应自行 checkCancellation 并 release。
    func acquire() async throws -> Permit {
        try Task.checkCancellation()
        if inUse < limit {
            inUse += 1
            return Permit(queue: self)
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    c.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, c))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(id) }
        }
        // release() 把名额直接交给了我们，inUse 不变
        return Permit(queue: self)
    }

    /// 让所有排队者失败（退出登录时用）
    func failAll(_ error: Error) {
        let pending = waiters
        waiters = []
        pending.forEach { $0.continuation.resume(throwing: error) }
    }

    fileprivate func release() {
        if waiters.isEmpty {
            inUse -= 1
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

@MainActor
final class Permit {
    private weak var queue: PermitQueue?
    private var released = false

    fileprivate init(queue: PermitQueue) {
        self.queue = queue
    }

    /// 幂等
    func release() {
        guard !released else { return }
        released = true
        queue?.release()
    }
}
