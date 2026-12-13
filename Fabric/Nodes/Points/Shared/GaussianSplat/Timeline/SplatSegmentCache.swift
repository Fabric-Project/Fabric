//
//  SplatSegmentCache.swift
//  Fabric
//

import Foundation

/// A loaded piece of a splat timeline, such as one clip of a .trigsbin: what it costs to keep.
protocol SplatSegment: AnyObject, Sendable
{
    var byteSize: Int { get }
}

/// The segments of a timeline that are in memory: loaded in the background on request, kept while
/// they fit `budget` bytes, and evicted least recently used first. The segment last asked for and
/// the one loading are never evicted, so playback holds whatever it is showing.
final class SplatSegmentCache<Segment: SplatSegment>: @unchecked Sendable
{
    typealias Loader = @Sendable (Int) throws -> Segment

    private let load: Loader
    /// Guards the state below; signalled whenever a background load ends.
    private let lock = NSCondition()
    private var budget: Int
    private var resident: [Int: Segment] = [:]
    private var lastUsed: [Int: UInt64] = [:]
    private var tick: UInt64 = 0
    private var loading: [Int: Task<Void, Never>] = [:]
    private var failures: [Int: Error] = [:]
    /// The segment most recently asked for: kept whatever the budget.
    private var current: Int?

    init(budget: Int, load: @escaping Loader)
    {
        self.budget = budget
        self.load = load
    }

    deinit
    {
        for task in loading.values { task.cancel() }
    }

    func setBudget(_ bytes: Int)
    {
        lock.withLock {
            budget = bytes
            evictLocked()
        }
    }

    /// Segment `index` when it's in memory, marked as the one in use; else starts loading it.
    func segment(_ index: Int) -> Segment?
    {
        segment(index, startsLoading: true)
    }

    /// Segment `index`, marked as the one in use; throws why, if it failed to load. When it isn't
    /// in memory, `.asynchronous` starts loading it and returns nil; `.synchronous` waits for a load
    /// already running, or else loads it on the calling thread.
    func segment(_ index: Int, policy: Node.ExecutionPolicy) throws -> Segment?
    {
        if let segment = segment(index, startsLoading: policy == .asynchronous) { return segment }
        if let error = failure(index) { throw error }
        guard policy == .synchronous else { return nil }

        let segment: Segment
        do { segment = try load(index) }
        catch
        {
            lock.withLock { failures[index] = error }
            throw error
        }
        lock.withLock {
            resident[index] = segment
            evictLocked()
        }
        return segment
    }

    /// Marks `index` as in use and returns it if it's in memory. Otherwise starts a background load,
    /// or, when `startsLoading` is false, waits out one already running.
    private func segment(_ index: Int, startsLoading: Bool) -> Segment?
    {
        lock.withLock {
            current = index
            tick &+= 1
            lastUsed[index] = tick
            if startsLoading { startLocked(index) }
            else { while loading[index] != nil { lock.wait() } }
            return resident[index]
        }
    }

    /// Starts loading `index` in the background unless it's in memory or loading already.
    func prefetch(_ index: Int)
    {
        lock.withLock { startLocked(index) }
    }

    /// Why `index` last failed to load, if it did.
    func failure(_ index: Int) -> Error?
    {
        lock.withLock { failures[index] }
    }

    var residentBytes: Int
    {
        lock.withLock { resident.values.reduce(0) { $0 + $1.byteSize } }
    }

    func isResident(_ index: Int) -> Bool
    {
        lock.withLock { resident[index] != nil }
    }

    private func startLocked(_ index: Int)
    {
        guard resident[index] == nil, loading[index] == nil, failures[index] == nil else { return }
        let load = self.load
        loading[index] = Task.detached(priority: index == current ? .userInitiated : .utility) { [weak self] in
            let outcome: Result<Segment, Error>
            do { outcome = .success(try load(index)) }
            catch { outcome = .failure(error) }
            guard let self else { return }
            self.lock.withLock {
                self.loading[index] = nil
                self.lock.broadcast()
                guard !Task.isCancelled else { return }
                switch outcome
                {
                case .success(let segment):
                    self.resident[index] = segment
                    self.tick &+= 1
                    self.lastUsed[index] = self.lastUsed[index] ?? self.tick
                    self.evictLocked()
                case .failure(let error) where !(error is CancellationError):
                    self.failures[index] = error
                case .failure:
                    break
                }
            }
        }
    }

    /// Drops least recently used segments until the rest fit the budget, never the current one.
    private func evictLocked()
    {
        var total = resident.values.reduce(0) { $0 + $1.byteSize }
        let candidates = resident.keys.filter { $0 != current }.sorted { (lastUsed[$0] ?? 0) < (lastUsed[$1] ?? 0) }
        for index in candidates where total > budget
        {
            total -= resident[index]?.byteSize ?? 0
            resident[index] = nil
        }
    }
}
