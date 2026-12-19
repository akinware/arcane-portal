import Foundation

/// Outcome of awaiting a coalesced background snapshot refresh via `CoalescedSnapshotRefresh.requestAsync()`.
public enum SnapshotRefreshOutcome: Sendable, Equatable {
    /// A fresh snapshot covering the requested generation and root was published on `@MainActor`.
    case published
    /// The refresh was invalidated or superseded (for example by a storage root switch) before publication.
    case superseded
    /// The refresh was cancelled (via `cancel()` or caller task cancellation) before publication.
    case cancelled
}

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
        let rootKey: String
        let continuation: CheckedContinuation<SnapshotRefreshOutcome, Never>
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
    /// Pending `requestAsync()` waiters resume with `.superseded`.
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
        resumeWaiters(upTo: previousGeneration, outcome: .superseded)
        return generation
    }

    /// Cancels any active or queued refresh (for example on view dismissal or app termination),
    /// invalidates in-flight results so late completions are discarded, and resumes all awaiting callers
    /// with `.cancelled`.
    @discardableResult
    public func cancel() -> UInt64 {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activePassGeneration = nil
        isInFlight = false
        isRerunPending = false
        resumeWaiters(upTo: generation, outcome: .cancelled)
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
    /// for the same root has been published on `@MainActor`, or until superseded via `invalidate(rootKey:)`
    /// or cancelled via `cancel()` / caller task cancellation.
    @discardableResult
    public func requestAsync() async -> SnapshotRefreshOutcome {
        if Task.isCancelled {
            return .cancelled
        }
        let targetGeneration = request()
        let requestedRootKey = activeRootKey
        if !isInFlight && appliedGeneration >= targetGeneration && activeRootKey == requestedRootKey {
            return .published
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<SnapshotRefreshOutcome, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                } else if !isInFlight && appliedGeneration >= targetGeneration && activeRootKey == requestedRootKey {
                    continuation.resume(returning: .published)
                } else {
                    waiters.append(
                        Waiter(
                            id: waiterID,
                            targetGeneration: targetGeneration,
                            rootKey: requestedRootKey,
                            continuation: continuation
                        )
                    )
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

        guard isActivePass, activePassGeneration == snapshot.generation else {
            // A superseded or cancelled pass finished out of order (or apply() invalidated/cancelled it);
            // leave current active/idle state intact.
            return
        }

        activeTask = nil
        activePassGeneration = nil

        if isRerunPending {
            startPass()
        } else {
            isInFlight = false
            if isFresh {
                resumeWaiters(upTo: appliedGeneration, outcome: .published)
            } else {
                resumeWaiters(upTo: generation, outcome: .superseded)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: .cancelled)
    }

    private func resumeWaiters(upTo settledGeneration: UInt64, outcome: SnapshotRefreshOutcome) {
        guard !waiters.isEmpty else { return }
        var remaining: [Waiter] = []
        remaining.reserveCapacity(waiters.count)
        let pending = waiters
        waiters.removeAll(keepingCapacity: true)
        for waiter in pending {
            if waiter.targetGeneration <= settledGeneration {
                waiter.continuation.resume(returning: outcome)
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }
}

/// Runs detached background resolutions on `@MainActor` with a monotonic event generation so only
/// the latest resolution can deliver its result. Older completions finishing out of order — as well
/// as any in-flight resolution invalidated by an explicit state change or cancellation — are discarded.
@MainActor
public final class OrderedEventResolver<Output: Sendable> {
    public private(set) var generation: UInt64 = 0
    public private(set) var startedResolutions = 0
    public private(set) var completedResolutions = 0
    public private(set) var deliveredResolutions = 0
    public private(set) var discardedResolutions = 0

    private let priority: TaskPriority
    private var activeTask: Task<Void, Never>?

    public init(priority: TaskPriority = .userInitiated) {
        self.priority = priority
    }

    /// Invalidates any in-flight resolution (for example on an explicit storage folder change)
    /// and cancels its detached task so late completions are discarded.
    @discardableResult
    public func invalidate() -> UInt64 {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        return generation
    }

    /// Cancels any in-flight resolution (for example on dismissal or termination) and invalidates
    /// its generation so late completions are discarded.
    @discardableResult
    public func cancel() -> UInt64 {
        invalidate()
    }

    /// Starts a new detached resolution with a fresh monotonic generation, superseding and cancelling
    /// any earlier in-flight resolution. `deliver` runs on `@MainActor` only if this resolution's
    /// generation is still current when it finishes.
    @discardableResult
    public func resolve(
        work: @escaping @Sendable () async -> Output,
        deliver: @escaping @MainActor (Output) -> Void
    ) -> UInt64 {
        generation &+= 1
        let eventGeneration = generation
        startedResolutions += 1
        activeTask?.cancel()
        activeTask = Task.detached(priority: priority) { [weak self] in
            let output = await work()
            await self?.complete(generation: eventGeneration, output: output, deliver: deliver)
        }
        return eventGeneration
    }

    private func complete(
        generation eventGeneration: UInt64,
        output: Output,
        deliver: @MainActor (Output) -> Void
    ) {
        completedResolutions += 1
        guard eventGeneration == generation else {
            discardedResolutions += 1
            return
        }
        activeTask = nil
        deliveredResolutions += 1
        deliver(output)
    }
}
