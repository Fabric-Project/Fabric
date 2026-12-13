//
//  BackgroundLoader.swift
//  Fabric
//

import Foundation

/// Runs one file load at a time and hands its result to whoever polls: off the render thread
/// (`start`, a loader's Asynchronous policy) or before returning (`run`, its Synchronous one).
///
/// `start` stays outside Fabric's frame contract on purpose. Fabric's own asynchronous path,
/// `MTLCommandBuffer.addCompletion(operation:receive:)`, keeps its frame's slot until the operation
/// ends, so a load of a few seconds would use up the frames in flight and stop rendering. The cost:
/// an offscreen render doesn't wait for a load in flight, and the node polls each time it executes.
/// Replace this once Fabric can deliver a long operation's result without holding a frame.
///
/// Every `start` and `cancel` moves the generation on, so a result from an earlier request is never
/// handed out, even if its work finishes after a newer one. Thread-safe: the work runs detached, and
/// the state is lock-protected.
final class BackgroundLoader<Value>: @unchecked Sendable
{
    private let lock = NSLock()
    private var generation = 0
    private var task: Task<Void, Never>?
    private var loading = false
    private var finished: Result<Value, Error>?

    /// The current request is still running.
    var isLoading: Bool { lock.withLock { loading } }

    /// A request is running or its result is waiting to be taken.
    var hasWork: Bool { lock.withLock { loading || finished != nil } }

    /// Withdraws any current request, then runs `work` detached at user-initiated priority. A
    /// `CancellationError` from `work` is dropped, not reported.
    func start(_ work: @escaping @Sendable () throws -> Value)
    {
        let generation = withdraw()
        lock.withLock { loading = true }

        task = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: Result<Value, Error>
            do { outcome = .success(try work()) }
            catch is CancellationError { return }
            catch { outcome = .failure(error) }

            guard let self else { return }
            self.lock.withLock {
                guard generation == self.generation else { return }
                self.finished = outcome
                self.loading = false
            }
        }
    }

    /// Withdraws any current request, then runs `work` on the calling thread: its result, or its
    /// error, is waiting to be taken when this returns.
    func run(_ work: () throws -> Value)
    {
        withdraw()
        let outcome = Result { try work() }
        lock.withLock { finished = outcome }
    }

    /// `start` or `run`, as `policy` says.
    func load(_ policy: Node.ExecutionPolicy, _ work: @escaping @Sendable () throws -> Value)
    {
        switch policy
        {
        case .synchronous: run(work)
        case .asynchronous: start(work)
        }
    }

    /// Withdraws the current request: cancels its task and drops any result it left.
    func cancel()
    {
        withdraw()
    }

    /// The current request's result, once; nil while it runs, after it was taken, or after a cancel.
    func takeFinished() -> Result<Value, Error>?
    {
        lock.withLock {
            defer { finished = nil }
            return finished
        }
    }

    @discardableResult
    private func withdraw() -> Int
    {
        task?.cancel()
        task = nil
        return lock.withLock {
            generation &+= 1
            finished = nil
            loading = false
            return generation
        }
    }
}
