import Testing
import Foundation
@testable import NodeDesk

/// 可控完成顺序的加载器
@MainActor
final class Gate {
    private var continuations: [CheckedContinuation<Void, Error>] = []
    private(set) var started = 0

    func wait() async throws {
        started += 1
        try await withCheckedThrowingContinuation { continuations.append($0) }
    }

    var waiting: Int { continuations.count }

    func openNext(_ error: Error? = nil) {
        let c = continuations.removeFirst()
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}

@MainActor
final class Clock {
    var date = Date(timeIntervalSince1970: 0)
    func advance(_ s: TimeInterval) { date += s }
}

struct Boom: Error {}

@MainActor
@Suite struct ResponseCacheTests {
    @Test func ttlHitsThenExpires() async throws {
        let clock = Clock()
        let cache = ResponseCache(ttl: 45, now: { clock.date })
        var loads = 0
        let load: @MainActor () async throws -> Int = { loads += 1; return loads }
        #expect(try await cache.value("k", load: load) == 1)
        clock.advance(44)
        #expect(try await cache.value("k", load: load) == 1)
        clock.advance(2)
        #expect(try await cache.value("k", load: load) == 2)
    }

    @Test func concurrentCallersShareOneLoad() async throws {
        let cache = ResponseCache()
        let gate = Gate()
        var loads = 0
        let load: @MainActor () async throws -> String = { loads += 1; try await gate.wait(); return "v" }
        let a = Task { try await cache.value("k", load: load) }
        let b = Task { try await cache.value("k", load: load) }
        await yieldUntil { gate.waiting == 1 }
        await Task.yield()
        gate.openNext()
        #expect(try await a.value == "v")
        #expect(try await b.value == "v")
        #expect(loads == 1)
    }

    @Test func forceBypassesCacheAndInflight() async throws {
        let cache = ResponseCache()
        var loads = 0
        let load: @MainActor () async throws -> Int = { loads += 1; return loads }
        _ = try await cache.value("k", load: load)
        #expect(try await cache.value("k", force: true, load: load) == 2)
        #expect(try await cache.value("k", load: load) == 2) // 新结果写回
    }

    @Test func lruEvictsLeastRecentlyUsed() async throws {
        let cache = ResponseCache(capacity: 2)
        _ = try await cache.value("a") { 1 }
        _ = try await cache.value("b") { 2 }
        _ = try await cache.value("a") { 99 } // 命中，a 变成最近使用
        _ = try await cache.value("c") { 3 }  // 淘汰 b
        #expect(try await cache.value("a") { 100 } == 1)
        #expect(try await cache.value("b") { 200 } == 200)
    }

    @Test func failureIsNotCached() async throws {
        let cache = ResponseCache()
        await #expect(throws: Boom.self) { _ = try await cache.value("k") { () throws -> Int in throw Boom() } }
        #expect(try await cache.value("k") { 5 } == 5)
    }

    @Test func staleLoadDoesNotWriteBackAfterInvalidate() async throws {
        let cache = ResponseCache()
        let gate = Gate()
        let old = Task { try await cache.value("post:1:1") { try await gate.wait(); return "old" } }
        await yieldUntil { gate.waiting == 1 }
        cache.invalidate { $0.hasPrefix("post:1:") }   // 例如回复成功
        gate.openNext()
        #expect(try await old.value == "old")           // 调用方仍拿到自己的结果
        #expect(try await cache.value("post:1:1") { "new" } == "new") // 但没有写回缓存
    }

    @Test func staleFlightDoesNotRemoveNewInflight() async throws {
        let cache = ResponseCache()
        let gate = Gate()
        var newLoads = 0
        let old = Task { try await cache.value("k") { try await gate.wait(); return "old" } }
        await yieldUntil { gate.waiting == 1 }
        let fresh = Task { try await cache.value("k", force: true) { newLoads += 1; try await gate.wait(); return "new" } }
        await yieldUntil { gate.waiting == 2 }
        gate.openNext()                                  // 旧的先完成
        #expect(try await old.value == "old")
        // 新请求仍在途：再来一个调用方应合并进去，而不是重新加载
        let joiner = Task { try await cache.value("k") { newLoads += 100; return "dup" } }
        await Task.yield()
        gate.openNext()
        #expect(try await fresh.value == "new")
        #expect(try await joiner.value == "new")
        #expect(newLoads == 1)
    }

    @Test func cancellingOneWaiterKeepsTheOther() async throws {
        let cache = ResponseCache()
        let gate = Gate()
        let load: @MainActor () async throws -> String = { try await gate.wait(); return "v" }
        let a = Task { try await cache.value("k", load: load) }
        let b = Task { try await cache.value("k", load: load) }
        await yieldUntil { gate.waiting == 1 }
        a.cancel()
        await #expect(throws: CancellationError.self) { _ = try await a.value }
        gate.openNext()
        #expect(try await b.value == "v")
    }

    @Test func lastWaiterLeavingCancelsLoad() async throws {
        let cache = ResponseCache()
        let gate = Gate()
        var sawCancel = false
        let a = Task {
            try await cache.value("k") { () async throws -> String in
                try await gate.wait()
                sawCancel = Task.isCancelled
                return "v"
            }
        }
        await yieldUntil { gate.waiting == 1 }
        a.cancel()
        await #expect(throws: CancellationError.self) { _ = try await a.value }
        gate.openNext()
        await yieldUntil { sawCancel }
        #expect(sawCancel)
        // 底层任务被取消后不会写入缓存
        #expect(try await cache.value("k") { "fresh" } == "fresh")
    }

    @Test func alreadyCancelledCallerDoesNotStartLoad() async {
        let cache = ResponseCache()
        var loads = 0
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await cache.value("k") { () async throws -> Int in loads += 1; return 1 }
        }
        await #expect(throws: CancellationError.self) { _ = try await t.value }
        for _ in 0..<10 { await Task.yield() }
        #expect(loads == 0)
    }
}
