import Foundation

/// Coordinates coalesced background snapshot refreshes on `@MainActor` with monotonic generation tracking
/// and root-path staleness checks.
///
/// Overlapping `request()` calls coalesce into at most one active detached scan and one queued rerun.
/// Snapshots whose generation or root key is older than the latest request or `invalidate(rootKey:)` call
/// are discarded so stale background results never overwrite newer state.
@MainActor
public final class CoalescedSnapshotRefresh<Input: Sendable, Output: Sendable> {
    public struct Pass: Sendable {
        public let generation: UInt64
        public let rootKey: String
        public let input: Input

        public init(generation: UInt64, rootKey: String, input: Input) {
            self.generation = generation
            self.rootKey = rootKey
            self.input = input
        }
    }

    public struct Snapshot: Sendable {
        public let generation: UInt64
        public let rootKey: String
        public let output: Output

        public init(generation: UInt64, rootKey: String, output: Output) {
            self.generation = generation
            self.rootKey = rootKey
            self.output = output
        }
    }

    public private(set) var generation: UInt64 = 0
    public private(set) var appliedGeneration: UInt64 = 0
    public private(set) var activeRootKey: String
    public private(set) var isInFlight = false
    public private(set) var isRerunPending = false
    public private(set) var startedScans = 0
    public private(set) var completedScans = 0
    public private(set) var discardedStaleSnapshots = 0
    public private(set) var lastDispatchDurationNanoseconds: UInt64 = 0

    private struct Waiter {
        let id: UUID
        let targetGeneration: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private let priority: TaskPriority
    private let makeInput: @MainActor () -> (rootKey: String, input: Input)
    private let work: @Sendable (Pass) async -> Output
    private let apply: @MainActor (Snapshot) -> Void
    private var activeTask: Task<Void, Never>?
    private var activePassGeneration: UInt64?
    private var waiters: [Waiter] = []

    public init(
        initialRootKey: String,
        priority: TaskPriority = .userInitiated,
        makeInput: @escaping @MainActor () -> (rootKey: String, input: Input),
        work: @escaping @Sendable (Pass) async -> Output,
        apply: @escaping @MainActor (Snapshot) -> Void
    ) {
        self.activeRootKey = initialRootKey
        self.priority = priority
        self.makeInput = makeInput
        self.work = work
        self.apply = apply
    }

    /// Updates the tracked root key without bumping generation (used when adopting a newly resolved initial root).
    public func setActiveRootKey(_ rootKey: String) {
        activeRootKey = rootKey
    }

    /// Invalidates any in-flight snapshot for a previous root key or generation without scheduling a new scan.
    /// Cancels the superseded detached task so a subsequent `request()` for the new root/profile starts immediately
    /// without waiting for the stale scan, while late completions from the superseded pass are discarded.
    @discardableResult
    public func invalidate(rootKey: String? = nil) -> UInt64 {
        if let rootKey { activeRootKey = rootKey }
        let previousGeneration = generation
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activePassGeneration = nil
        isInFlight = false
        isRerunPending = false
        resumeWaiters(upTo: previousGeneration)
        return generation
    }

    /// Cancels any active or queued refresh (for example on view dismissal or app termination),
    /// invalidates in-flight results so late completions are discarded, and resumes all awaiting callers.
    @discardableResult
    public func cancel() -> UInt64 {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activePassGeneration = nil
        isInFlight = false
        isRerunPending = false
        resumeWaiters(upTo: generation)
        return generation
    }

    /// Schedules a background refresh without blocking `@MainActor`. Overlapping calls coalesce into
    /// at most one active scan and one queued rerun.
    @discardableResult
    public func request() -> UInt64 {
        let started = DispatchTime.now().uptimeNanoseconds
        generation &+= 1
        let requestedGeneration = generation
        if isInFlight {
            isRerunPending = true
        } else {
            startPass()
        }
        lastDispatchDurationNanoseconds = DispatchTime.now().uptimeNanoseconds &- started
        return requestedGeneration
    }

    /// Schedules a background refresh and suspends until a snapshot covering this request (or a newer one)
    /// has been applied on `@MainActor`, or until cancelled via `cancel()` or caller task cancellation.
    public func requestAsync() async {
        let targetGeneration = request()
        if !isInFlight && appliedGeneration >= targetGeneration {
            return
        }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || (!isInFlight && appliedGeneration >= targetGeneration) {
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: waiterID, targetGeneration: targetGeneration, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id: waiterID)
            }
        }
    }

    private func startPass() {
        let captured = makeInput()
        activeRootKey = captured.rootKey
        let pass = Pass(generation: generation, rootKey: captured.rootKey, input: captured.input)
        isInFlight = true
        isRerunPending = false
        activePassGeneration = pass.generation
        startedScans += 1
        let workClosure = work
        activeTask = Task.detached(priority: priority) { [weak self] in
            let output = await workClosure(pass)
            let snapshot = Snapshot(generation: pass.generation, rootKey: pass.rootKey, output: output)
            await self?.completePass(snapshot)
        }
    }

    private func completePass(_ snapshot: Snapshot) {
        completedScans += 1
        let isActivePass = activePassGeneration == snapshot.generation
        let isFresh = isActivePass && snapshot.generation == generation && snapshot.rootKey == activeRootKey
        if isFresh {
            appliedGeneration = snapshot.generation
            apply(snapshot)
        } else {
            discardedStaleSnapshots += 1
        }

        guard isActivePass else {
            // A superseded or cancelled pass finished out of order; leave current active/idle state intact.
            return
        }

        activeTask = nil
        activePassGeneration = nil

        if isRerunPending {
            startPass()
        } else {
            isInFlight = false
            resumeWaiters(upTo: generation)
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume()
    }

    private func resumeWaiters(upTo settledGeneration: UInt64) {
        guard !waiters.isEmpty else { return }
        var remaining: [Waiter] = []
        remaining.reserveCapacity(waiters.count)
        let pending = waiters
        waiters.removeAll(keepingCapacity: true)
        for waiter in pending {
            if waiter.targetGeneration <= settledGeneration {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }
}
