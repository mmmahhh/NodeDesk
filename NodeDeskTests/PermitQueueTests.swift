import Testing
import Foundation
@testable import NodeDesk

@MainActor
func yieldUntil(_ condition: () -> Bool, max: Int = 200) async {
    for _ in 0..<max where !condition() { await Task.yield() }
}

@MainActor
@Suite struct PermitQueueTests {
    @Test func limitsConcurrencyToTwo() async throws {
        let q = PermitQueue(limit: 2)
        let p1 = try await q.acquire()
        _ = try await q.acquire()
        #expect(q.inUse == 2)

        var thirdGot = false
        let third = Task { _ = try await q.acquire(); thirdGot = true }
        await yieldUntil { q.waitingCount == 1 }
        #expect(q.waitingCount == 1)
        #expect(!thirdGot)

        p1.release()
        try await third.value
        #expect(thirdGot)
        #expect(q.inUse == 2) // 名额直接交接
    }

    @Test func cancelledWaiterGivesPlaceToNext() async throws {
        let q = PermitQueue(limit: 1)
        let p1 = try await q.acquire()
        let t3 = Task { try await q.acquire() }
        await yieldUntil { q.waitingCount == 1 }
        let t4 = Task { try await q.acquire() }
        await yieldUntil { q.waitingCount == 2 }

        t3.cancel()
        await yieldUntil { q.waitingCount == 1 }
        await #expect(throws: CancellationError.self) { _ = try await t3.value }

        p1.release()
        let p4 = try await t4.value
        #expect(q.inUse == 1)
        p4.release()
        #expect(q.inUse == 0)
    }

    @Test func doubleReleaseIsIgnored() async throws {
        let q = PermitQueue(limit: 2)
        let p = try await q.acquire()
        p.release()
        p.release()
        #expect(q.inUse == 0)
        _ = try await q.acquire()
        _ = try await q.acquire()
        #expect(q.inUse == 2)
    }

    @Test func cancelAndReleaseRaceResumesOnce() async throws {
        let q = PermitQueue(limit: 1)
        let p1 = try await q.acquire()
        let waiter = Task { try await q.acquire() }
        await yieldUntil { q.waitingCount == 1 }
        // 同一轮里先交接再取消：等待者拿到许可，取消处理找不到它，不会二次 resume
        p1.release()
        waiter.cancel()
        let p2 = try await waiter.value
        #expect(q.inUse == 1)
        p2.release()
        #expect(q.inUse == 0)
    }

    @Test func failAllRejectsWaiters() async throws {
        let q = PermitQueue(limit: 1)
        _ = try await q.acquire()
        let waiter = Task { try await q.acquire() }
        await yieldUntil { q.waitingCount == 1 }
        q.failAll(SiteError.cancelled)
        await #expect(throws: SiteError.cancelled) { _ = try await waiter.value }
    }

    @Test func acquireWhenAlreadyCancelledThrows() async throws {
        let q = PermitQueue(limit: 1)
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await q.acquire()
        }
        await #expect(throws: CancellationError.self) { _ = try await t.value }
        #expect(q.inUse == 0)
    }
}
