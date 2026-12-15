import Foundation

/// 内存 LRU + TTL + 在途合并 + 代次失效（Task 6、R8）。
@MainActor
final class ResponseCache {
    private struct Entry {
        let value: any Sendable
        let storedAt: Date
        let ttl: TimeInterval
        var lastUsed: UInt64
    }

    @MainActor
    private final class Flight {
        let generation: Int
        let ttl: TimeInterval
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<any Sendable, Error>] = [:]
        var finished = false

        init(generation: Int, ttl: TimeInterval) {
            self.generation = generation
            self.ttl = ttl
        }
    }

    private let capacity: Int
    private let ttl: TimeInterval
    private let now: () -> Date
    private var entries: [String: Entry] = [:]
    private var flights: [String: Flight] = [:]
    private var clock: UInt64 = 0
    private(set) var generation = 0

    init(capacity: Int = 60, ttl: TimeInterval = 45, now: @escaping () -> Date = Date.init) {
        self.capacity = capacity
        self.ttl = ttl
        self.now = now
    }

    var count: Int { entries.count }

    /// ttl：这一项的有效期，默认用缓存的统一值
    func value<T: Sendable>(_ key: String, ttl: TimeInterval? = nil, force: Bool = false,
                            load: @escaping @MainActor () async throws -> T) async throws -> T {
        // 已取消的调用不启动底层请求（否则没有等待者去取消它）
        try Task.checkCancellation()
        if !force, var entry = entries[key], now().timeIntervalSince(entry.storedAt) < entry.ttl, let v = entry.value as? T {
            clock += 1
            entry.lastUsed = clock
            entries[key] = entry
            return v
        }
        let flight: Flight
        if !force, let existing = flights[key], existing.generation == generation, !existing.finished {
            flight = existing
        } else {
            flight = Flight(generation: generation, ttl: ttl ?? self.ttl)
            flights[key] = flight
            flight.task = Task { @MainActor [weak self] in
                let result: Result<any Sendable, Error>
                do { result = .success(try await load()) } catch { result = .failure(error) }
                self?.finish(flight, key: key, result: result)
            }
        }
        let any = try await join(flight)
        guard let typed = any as? T else { throw SiteError.structureChanged }
        return typed
    }

    func invalidate(where predicate: (String) -> Bool) {
        entries = entries.filter { !predicate($0.key) }
        flights = flights.filter { !predicate($0.key) }
        generation += 1
    }

    func invalidateAll() {
        invalidate { _ in true }
    }

    // MARK: -

    private func join(_ flight: Flight) async throws -> any Sendable {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<any Sendable, Error>) in
                if Task.isCancelled {
                    c.resume(throwing: CancellationError())
                } else {
                    flight.waiters[id] = c
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.leave(flight, waiter: id) }
        }
    }

    /// 调用方取消：只结束自己的等待；最后一个离开时取消底层任务
    private func leave(_ flight: Flight, waiter id: UUID) {
        guard let c = flight.waiters.removeValue(forKey: id) else { return }
        c.resume(throwing: CancellationError())
        if flight.waiters.isEmpty, !flight.finished {
            flight.task?.cancel()
            flights = flights.filter { $0.value !== flight }
        }
    }

    private func finish(_ flight: Flight, key: String, result: Result<any Sendable, Error>) {
        flight.finished = true
        let isCurrent = flights[key] === flight
        if isCurrent { flights.removeValue(forKey: key) }
        // 只有未被失效、未被 force 顶替的请求才能写回
        if isCurrent, flight.generation == generation, case .success(let value) = result {
            store(key, value, ttl: flight.ttl)
        }
        let waiters = flight.waiters
        flight.waiters = [:]
        waiters.values.forEach { $0.resume(with: result) }
    }

    private func store(_ key: String, _ value: any Sendable, ttl: TimeInterval) {
        clock += 1
        entries[key] = Entry(value: value, storedAt: now(), ttl: ttl, lastUsed: clock)
        if entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            entries.removeValue(forKey: oldest)
        }
    }
}
