import Foundation
import os
import XCTest
import NXLibraryCore

final class CoalescedSnapshotRefreshTests: XCTestCase {
    private actor ScanGate {
        private var startCount = 0
        private var startWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseCredits = 0

        func enterScan() async {
            startCount += 1
            let current = startCount
            let pending = startWaiters
            startWaiters.removeAll(keepingCapacity: true)
            for waiter in pending {
                if current >= waiter.target {
                    waiter.continuation.resume()
                } else {
                    startWaiters.append(waiter)
                }
            }
            if releaseCredits > 0 {
                releaseCredits -= 1
                return
            }
            await withCheckedContinuation { continuation in
                releaseWaiters.append(continuation)
            }
        }

        func waitForStarts(_ count: Int) async {
            if startCount >= count { return }
            await withCheckedContinuation { continuation in
                if startCount >= count {
                    continuation.resume()
                } else {
                    startWaiters.append((target: count, continuation: continuation))
                }
            }
        }

        func releaseNext() {
            if !releaseWaiters.isEmpty {
                releaseWaiters.removeFirst().resume()
            } else {
                releaseCredits += 1
            }
        }
    }

    /// Deterministic gate keyed by scan label so tests can release concurrent scans in any order
    /// (including out-of-order stale completions finishing after a newer scan has already applied).
    private actor KeyedScanGate {
        private var entered: Set<String> = []
        private var enterWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
        private var releaseWaiters: [String: CheckedContinuation<Void, Never>] = [:]
        private var preReleased: Set<String> = []

        func enter(_ key: String) async {
            entered.insert(key)
            if let waiters = enterWaiters.removeValue(forKey: key) {
                for waiter in waiters { waiter.resume() }
            }
            if preReleased.remove(key) != nil {
                return
            }
            await withCheckedContinuation { continuation in
                releaseWaiters[key] = continuation
            }
        }

        func waitForEnter(_ key: String) async {
            if entered.contains(key) { return }
            await withCheckedContinuation { continuation in
                if entered.contains(key) {
                    continuation.resume()
                } else {
                    enterWaiters[key, default: []].append(continuation)
                }
            }
        }

        func release(_ key: String) {
            if let waiter = releaseWaiters.removeValue(forKey: key) {
                waiter.resume()
            } else {
                preReleased.insert(key)
            }
        }
    }

    private nonisolated static func currentThreadIsMain() -> Bool {
        Thread.isMainThread
    }

    @MainActor
    func testRequestReturnsImmediatelyWithoutBlockingMainActor() async {
        // Warm up cooperative thread pool so cold VM startup does not skew main-thread dispatch timing.
        await Task.detached(priority: .userInitiated) {}.value

        let gate = ScanGate()
        var appliedValues: [String] = []
        var ranOffMainThread = false

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: "/root/default",
            makeInput: { ("/root/default", "payload") },
            work: { pass in
                await gate.enterScan()
                let onMain = Self.currentThreadIsMain()
                return onMain ? "main" : "bg:\(pass.input)"
            },
            apply: { snapshot in
                appliedValues.append(snapshot.output)
                ranOffMainThread = snapshot.output == "bg:payload"
            }
        )

        let dispatchStart = CFAbsoluteTimeGetCurrent()
        coordinator.request()
        let dispatchMs = (CFAbsoluteTimeGetCurrent() - dispatchStart) * 1000.0

        XCTAssertLessThan(dispatchMs, 2.0, "refresh() dispatch must return without blocking MainActor")
        XCTAssertTrue(coordinator.isInFlight)
        XCTAssertTrue(appliedValues.isEmpty)

        await gate.waitForStarts(1)
        await gate.releaseNext()
        while coordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(appliedValues, ["bg:payload"])
        XCTAssertTrue(ranOffMainThread)
        XCTAssertEqual(coordinator.startedScans, 1)
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 0)
    }

    @MainActor
    func testOverlappingRequestsCoalesceIntoOneActiveScanAndOneQueuedRerun() async {
        let gate = ScanGate()
        var stateVersion = 1
        var appliedValues: [Int] = []

        let coordinator = CoalescedSnapshotRefresh<Int, Int>(
            initialRootKey: "/root/default",
            makeInput: { ("/root/default", stateVersion) },
            work: { pass in
                await gate.enterScan()
                return pass.input
            },
            apply: { snapshot in
                appliedValues.append(snapshot.output)
            }
        )

        // Start initial scan (version 1).
        coordinator.request()
        await gate.waitForStarts(1)

        // Burst 5 overlapping refresh requests while scan 1 is in flight.
        for version in 2...6 {
            stateVersion = version
            coordinator.request()
        }

        XCTAssertTrue(coordinator.isInFlight)
        XCTAssertTrue(coordinator.isRerunPending)
        XCTAssertEqual(coordinator.startedScans, 1)

        // Finish scan 1 -> must be discarded as stale, triggering exactly one rerun capturing version 6.
        await gate.releaseNext()
        await gate.waitForStarts(2)
        await gate.releaseNext()

        while coordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(coordinator.startedScans, 2)
        XCTAssertEqual(coordinator.completedScans, 2)
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 1)
        XCTAssertEqual(appliedValues, [6], "stale snapshot 1 must be dropped and only final coalesced snapshot 6 applied")
    }

    @MainActor
    func testInvalidateRootKeyDropsInFlightSnapshotFromOldRoot() async {
        let gate = KeyedScanGate()
        var currentRoot = "/Volumes/OldDrive/GamePort"
        var appliedRoots: [String] = []

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: currentRoot,
            makeInput: { (currentRoot, currentRoot) },
            work: { pass in
                await gate.enter(pass.input)
                return pass.input
            },
            apply: { snapshot in
                appliedRoots.append(snapshot.output)
            }
        )

        coordinator.request()
        await gate.waitForEnter("/Volumes/OldDrive/GamePort")

        // Storage changes while the old scan is in flight.
        currentRoot = "/Volumes/NewDrive/GamePort"
        coordinator.invalidate(rootKey: currentRoot)
        let reloadWaiter = Task { @MainActor in
            await coordinator.requestAsync()
        }

        // Release old scan -> discarded; then release new scan -> applied.
        await gate.waitForEnter("/Volumes/NewDrive/GamePort")
        await gate.release("/Volumes/OldDrive/GamePort")
        await gate.release("/Volumes/NewDrive/GamePort")
        await reloadWaiter.value

        XCTAssertEqual(appliedRoots, ["/Volumes/NewDrive/GamePort"])
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 1)
        XCTAssertEqual(coordinator.activeRootKey, "/Volumes/NewDrive/GamePort")
    }

    @MainActor
    func testSwitchingProfilesDuringScanDiscardsOutOfOrderStaleCompletion() async {
        let gate = KeyedScanGate()
        var activeProfile = "profile-A"
        var appliedProfiles: [String] = []
        var staleSawCancellation = false

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: activeProfile,
            makeInput: { (activeProfile, activeProfile) },
            work: { pass in
                await gate.enter(pass.input)
                return "\(pass.input):cancelled=\(Task.isCancelled)"
            },
            apply: { snapshot in
                appliedProfiles.append(snapshot.output)
            }
        )

        // Start scan for profile-A.
        coordinator.request()
        await gate.waitForEnter("profile-A")

        // Switch to profile-B while profile-A's scan is still running.
        activeProfile = "profile-B"
        coordinator.invalidate(rootKey: activeProfile)
        let switchWaiter = Task { @MainActor in
            await coordinator.requestAsync()
        }

        // Profile-B scan starts immediately without waiting for stale profile-A.
        await gate.waitForEnter("profile-B")
        XCTAssertEqual(coordinator.startedScans, 2)

        // Complete profile-B FIRST (out-of-order relative to profile-A).
        await gate.release("profile-B")
        await switchWaiter.value

        XCTAssertEqual(appliedProfiles, ["profile-B:cancelled=false"])
        XCTAssertFalse(coordinator.isInFlight)
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 0)

        // Now let the stale profile-A scan finish AFTER profile-B has already applied.
        await gate.release("profile-A")
        while coordinator.completedScans < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        staleSawCancellation = coordinator.discardedStaleSnapshots == 1

        XCTAssertTrue(staleSawCancellation)
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 1)
        XCTAssertEqual(appliedProfiles, ["profile-B:cancelled=false"],
                       "late stale completion from profile-A must never overwrite applied profile-B state")
        XCTAssertEqual(coordinator.activeRootKey, "profile-B")
        XCTAssertFalse(coordinator.isInFlight)
    }

    @MainActor
    func testCancelOnDismissalCancelsActiveScanResumesWaitersAndDropsLateCompletion() async {
        let gate = KeyedScanGate()
        var applied: [String] = []
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: "/root/default",
            makeInput: { ("/root/default", "scan-1") },
            work: { pass in
                await gate.enter(pass.input)
                if Task.isCancelled {
                    cancelledFlag.withLock { $0 = true }
                }
                return pass.input
            },
            apply: { snapshot in
                applied.append(snapshot.output)
            }
        )

        let waiter = Task { @MainActor in
            await coordinator.requestAsync()
        }
        await gate.waitForEnter("scan-1")

        // Queue an overlapping rerun as well, then dismiss/cancel.
        coordinator.request()
        XCTAssertTrue(coordinator.isInFlight)
        XCTAssertTrue(coordinator.isRerunPending)

        coordinator.cancel()

        XCTAssertFalse(coordinator.isInFlight)
        XCTAssertFalse(coordinator.isRerunPending)

        // Waiter must resume promptly on dismissal without waiting for scan-1 to finish.
        let cancelOutcome = await waiter.value
        XCTAssertEqual(cancelOutcome, .cancelled)

        // Release the cancelled scan late: it must observe Task.isCancelled and be discarded without applying.
        await gate.release("scan-1")
        while coordinator.completedScans < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertTrue(cancelledFlag.withLock { $0 }, "in-flight detached scan must receive cancellation on dismissal")
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 1)
        XCTAssertTrue(applied.isEmpty, "late completion after dismissal cancel() must never be applied")
        XCTAssertEqual(coordinator.startedScans, 1, "queued rerun must not start after cancel()")
    }

    @MainActor
    func testRequestAsyncCallerTaskCancellationResumesCleanly() async {
        let gate = KeyedScanGate()
        var scanIndex = 1
        var applied: [String] = []

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: "/root/default",
            makeInput: { ("/root/default", "scan-\(scanIndex)") },
            work: { pass in
                await gate.enter(pass.input)
                return pass.input
            },
            apply: { snapshot in
                applied.append(snapshot.output)
            }
        )

        let dismissedViewTask = Task { @MainActor in
            await coordinator.requestAsync()
        }
        await gate.waitForEnter("scan-1")

        // Simulate SwiftUI .task cancellation on view dismissal.
        dismissedViewTask.cancel()
        let dismissedOutcome = await dismissedViewTask.value
        XCTAssertEqual(dismissedOutcome, .cancelled)

        // Complete scan-1 and verify coordinator remains healthy for future requests.
        await gate.release("scan-1")
        while coordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(applied, ["scan-1"])

        scanIndex = 2
        let followUp = Task { @MainActor in
            await coordinator.requestAsync()
        }
        await gate.waitForEnter("scan-2")
        await gate.release("scan-2")
        let followUpOutcome = await followUp.value
        XCTAssertEqual(followUpOutcome, .published)
        XCTAssertEqual(applied, ["scan-1", "scan-2"])
    }

    @MainActor
    func testRequestAsyncSuspendsUntilLatestGenerationIsApplied() async {
        let gate = ScanGate()
        var valueOnDisk = "before"
        var published = "initial"

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: "/root/default",
            makeInput: { ("/root/default", valueOnDisk) },
            work: { pass in
                await gate.enterScan()
                return pass.input
            },
            apply: { snapshot in
                published = snapshot.output
            }
        )

        // Kick off an earlier refresh with stale data.
        coordinator.request()
        await gate.waitForStarts(1)

        // Simulate a job writing new data and awaiting refreshAsync() before running `then`.
        valueOnDisk = "after-job"
        var observedInThen: String?
        let jobFinish = Task { @MainActor () -> SnapshotRefreshOutcome in
            let outcome = await coordinator.requestAsync()
            if outcome == .published {
                observedInThen = published
            }
            return outcome
        }

        // Release the earlier scan (discarded), then the job's refresh scan (applied).
        await gate.releaseNext()
        await gate.waitForStarts(2)
        await gate.releaseNext()
        let outcome = await jobFinish.value

        XCTAssertEqual(outcome, .published)
        XCTAssertEqual(observedInThen, "after-job")
        XCTAssertEqual(published, "after-job")
    }

    // MARK: - Job + Refresh + Storage Ordering Integration Tests

    /// Lightweight @MainActor harness mirroring GamePortConsoleModel's job(_:then:onError:_:),
    /// reloadStorage, storageMayHaveChanged, and cancelPendingRefreshes coordination contracts.
    @MainActor
    private final class GatedModelHarness {
        var currentRootPath: String
        var busy: String?
        var isLaunching = false {
            didSet { revalidateStorageIfNeeded() }
        }
        var isRunning = false {
            didSet { revalidateStorageIfNeeded() }
        }
        var isDownloadActive = false {
            didSet { revalidateStorageIfNeeded() }
        }
        var pendingStorageRevalidation = false
        var resolveStorageWork: (@Sendable () async -> String)?
        var publishedCatalog: [String: String] = [:]
        var diskCatalogByRoot: [String: [String: String]] = [:]
        var reloadCount = 0
        var refreshCount = 0

        private var jobContextGeneration: UInt64 = 0
        private var activeJobID: UUID?
        let refreshCoordinator: CoalescedSnapshotRefresh<[String: String], [String: String]>
        let storageResolver = OrderedEventResolver<String>(priority: .userInitiated)
        let scanGate: KeyedScanGate

        private var isStorageChangeBlocked: Bool {
            busy != nil || isLaunching || isRunning || isDownloadActive
        }

        init(initialRoot: String, scanGate: KeyedScanGate) {
            self.currentRootPath = initialRoot
            self.scanGate = scanGate
            weak var holder: GatedModelHarness?
            self.refreshCoordinator = CoalescedSnapshotRefresh<[String: String], [String: String]>(
                initialRootKey: initialRoot,
                priority: .userInitiated,
                makeInput: {
                    guard let model = holder else { return (initialRoot, [:]) }
                    return (model.currentRootPath, model.diskCatalogByRoot[model.currentRootPath] ?? [:])
                },
                work: { pass in
                    await scanGate.enter("\(pass.rootKey)#\(pass.generation)")
                    return pass.input
                },
                apply: { snapshot in
                    holder?.publishedCatalog = snapshot.output
                }
            )
            holder = self
        }

        func refresh() {
            refreshCount += 1
            refreshCoordinator.request()
        }

        @discardableResult
        func refreshAsync() async -> SnapshotRefreshOutcome {
            refreshCount += 1
            return await refreshCoordinator.requestAsync()
        }

        func reloadStorage(root: String) {
            reloadCount += 1
            jobContextGeneration &+= 1
            pendingStorageRevalidation = false
            storageResolver.invalidate()
            currentRootPath = root
            refreshCoordinator.invalidate(rootKey: root)
            refresh()
        }

        func cancelPendingRefreshes() {
            jobContextGeneration &+= 1
            pendingStorageRevalidation = false
            storageResolver.cancel()
            refreshCoordinator.cancel()
        }

        @discardableResult
        func runJob(
            title: String,
            then: (@MainActor () -> Void)? = nil,
            work: @escaping @Sendable () async throws -> Void
        ) -> Task<SnapshotRefreshOutcome?, Never>? {
            guard busy == nil else { return nil }
            let jobID = UUID()
            let jobRoot = currentRootPath
            let expectedContextGeneration = jobContextGeneration
            activeJobID = jobID
            busy = title
            return Task.detached { [weak self] () -> SnapshotRefreshOutcome? in
                let succeeded: Bool
                do {
                    try await work()
                    succeeded = true
                } catch {
                    succeeded = false
                }
                guard let self else { return nil }
                return await self.completeJob(
                    id: jobID,
                    jobRoot: jobRoot,
                    expectedContextGeneration: expectedContextGeneration,
                    succeeded: succeeded,
                    then: then
                )
            }
        }

        private func completeJob(
            id jobID: UUID,
            jobRoot: String,
            expectedContextGeneration: UInt64,
            succeeded: Bool,
            then: (@MainActor () -> Void)?
        ) async -> SnapshotRefreshOutcome? {
            if activeJobID == jobID {
                busy = nil
                activeJobID = nil
            }
            defer { revalidateStorageIfNeeded() }
            guard !Task.isCancelled,
                  currentRootPath == jobRoot,
                  jobContextGeneration == expectedContextGeneration else {
                return nil
            }
            let refreshOutcome = await refreshAsync()
            guard !Task.isCancelled,
                  refreshOutcome == .published,
                  currentRootPath == jobRoot,
                  jobContextGeneration == expectedContextGeneration else {
                return refreshOutcome
            }
            if succeeded {
                then?()
            }
            return refreshOutcome
        }

        private func revalidateStorageIfNeeded() {
            guard pendingStorageRevalidation, !isStorageChangeBlocked else { return }
            storageMayHaveChanged()
        }

        func storageMayHaveChanged(work: (@Sendable () async -> String)? = nil) {
            storageResolver.invalidate()
            guard !isStorageChangeBlocked else {
                pendingStorageRevalidation = true
                return
            }
            pendingStorageRevalidation = false
            let previousRoot = currentRootPath
            let workClosure = work ?? resolveStorageWork ?? { previousRoot }
            storageResolver.resolve(
                work: workClosure,
                deliver: { [weak self] wanted in
                    guard let self else { return }
                    guard !self.isStorageChangeBlocked else {
                        self.pendingStorageRevalidation = true
                        return
                    }
                    guard wanted != self.currentRootPath, self.currentRootPath == previousRoot else {
                        self.refresh()
                        return
                    }
                    self.reloadStorage(root: wanted)
                }
            )
        }
    }

    @MainActor
    func testJobRefreshNormalSuccessPublishesBeforeThenCallback() async {
        let gate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: gate)
        model.diskCatalogByRoot["/Volumes/A"] = ["existing": "Game 1"]

        var observedInThen: String?
        let jobTask = model.runJob(title: "Adding New Game", then: {
            observedInThen = model.publishedCatalog["new-profile"]
        }) {
            await MainActor.run {
                model.diskCatalogByRoot["/Volumes/A", default: [:]]["new-profile"] = "New Game"
            }
        }

        // Wait for job's refresh scan on A (generation 1) and verify then() has NOT fired before publication.
        await gate.waitForEnter("/Volumes/A#1")
        XCTAssertNil(model.busy)
        XCTAssertNil(observedInThen, "then() must not fire before refresh snapshot is published")

        await gate.release("/Volumes/A#1")
        let outcome = await jobTask?.value

        XCTAssertEqual(outcome, .published)
        XCTAssertEqual(observedInThen, "New Game", "then() must observe newly published profile in catalog")
    }

    @MainActor
    func testJobRefreshRootSwitchSupersedesWaiterAndSkipsStaleThen() async {
        let gate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: gate)
        model.diskCatalogByRoot["/Volumes/A"] = ["profile-a": "Game A"]
        model.diskCatalogByRoot["/Volumes/B"] = ["profile-b": "Game B"]

        var thenFiredCount = 0
        let jobTask = model.runJob(title: "Adding Game A", then: {
            thenFiredCount += 1
        }) {
            // Job succeeds on A.
        }

        // Block A's post-job refresh scan (gen 1); busy is cleared.
        await gate.waitForEnter("/Volumes/A#1")
        XCTAssertNil(model.busy)

        // Switch to B with reloadStorage while B's scan (gen 3) is also blocked.
        model.reloadStorage(root: "/Volumes/B")
        await gate.waitForEnter("/Volumes/B#3")

        // The job's waiter resumed with .superseded and must NOT run then() on B.
        let outcome = await jobTask?.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(thenFiredCount, 0, "superseded job must not run stale then() on root B")
        XCTAssertTrue(model.publishedCatalog.isEmpty, "B has not published yet")

        // Release B then late A: B publishes, stale A is discarded, then() still never runs.
        await gate.release("/Volumes/B#3")
        while model.refreshCoordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await gate.release("/Volumes/A#1")
        while model.refreshCoordinator.completedScans < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(thenFiredCount, 0)
        XCTAssertEqual(model.currentRootPath, "/Volumes/B")
        XCTAssertEqual(model.publishedCatalog, ["profile-b": "Game B"])
        XCTAssertEqual(model.refreshCoordinator.discardedStaleSnapshots, 1)
    }

    @MainActor
    func testJobRefreshCancellationSkipsThenWithoutPublication() async {
        let gate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: gate)
        model.diskCatalogByRoot["/Volumes/A"] = ["profile-a": "Game A"]

        var thenFiredCount = 0
        let jobTask = model.runJob(title: "Adding Game A", then: {
            thenFiredCount += 1
        }) {
            // Job succeeds on A.
        }

        // Block A's post-job refresh scan, then cancel via cancelPendingRefreshes().
        await gate.waitForEnter("/Volumes/A#1")
        model.cancelPendingRefreshes()

        let outcome = await jobTask?.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(thenFiredCount, 0, "cancelled job refresh must not invoke then() without publication")
        XCTAssertTrue(model.publishedCatalog.isEmpty)

        // Release late scan on A: discarded, then() still never runs.
        await gate.release("/Volumes/A#1")
        while model.refreshCoordinator.completedScans < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(thenFiredCount, 0)
        XCTAssertTrue(model.publishedCatalog.isEmpty)
        XCTAssertEqual(model.refreshCoordinator.discardedStaleSnapshots, 1)
    }

    @MainActor
    func testJobLateCompletionAfterSwitchOrCancellationSkipsRefreshAndThen() async {
        let scanGate = KeyedScanGate()
        let workGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)
        model.diskCatalogByRoot["/Volumes/B"] = ["profile-b": "Game B"]

        var thenFiredCount = 0
        let jobTask = model.runJob(title: "Slow Job A", then: {
            thenFiredCount += 1
        }) {
            await workGate.enter("job-a")
        }

        await workGate.waitForEnter("job-a")
        XCTAssertEqual(model.busy, "Slow Job A")

        // Switch storage while job work is still running.
        model.reloadStorage(root: "/Volumes/B")
        await scanGate.waitForEnter("/Volumes/B#2")
        await scanGate.release("/Volumes/B#2")
        while model.refreshCoordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        let refreshesBeforeLateJob = model.refreshCount

        // Now let job A finish late.
        await workGate.release("job-a")
        let outcome = await jobTask?.value

        XCTAssertNil(outcome, "late job completion after root switch must bail before refreshing")
        XCTAssertNil(model.busy)
        XCTAssertEqual(thenFiredCount, 0)
        XCTAssertEqual(model.refreshCount, refreshesBeforeLateJob, "late job must not trigger a stale refresh")
        XCTAssertEqual(model.publishedCatalog, ["profile-b": "Game B"])

        // Also verify late job completion after cancelPendingRefreshes() bails without refreshing or calling then().
        let cancelledJobTask = model.runJob(title: "Slow Job B", then: {
            thenFiredCount += 1
        }) {
            await workGate.enter("job-b")
        }
        await workGate.waitForEnter("job-b")
        model.cancelPendingRefreshes()
        await workGate.release("job-b")
        let cancelledOutcome = await cancelledJobTask?.value

        XCTAssertNil(cancelledOutcome, "late job completion after cancelPendingRefreshes() must bail before refreshing")
        XCTAssertNil(model.busy)
        XCTAssertEqual(thenFiredCount, 0)
        XCTAssertEqual(model.refreshCount, refreshesBeforeLateJob)
    }

    @MainActor
    func testOrderedEventResolverOlderMountReturningBAfterNewerUnmountReturningAStaysOnA() async {
        let scanGate = KeyedScanGate()
        let resolveGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)

        // Start on A; hold older mount resolution returning B.
        model.storageMayHaveChanged {
            await resolveGate.enter("mount-B")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("mount-B")

        // Newer unmount resolution returns A (keeps the same root) and finishes FIRST.
        model.storageMayHaveChanged {
            await resolveGate.enter("unmount-A")
            return "/Volumes/A"
        }
        await resolveGate.waitForEnter("unmount-A")
        await resolveGate.release("unmount-A")

        while model.storageResolver.deliveredResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertEqual(model.refreshCount, 1)

        // Now release older mount resolution returning B: MUST be discarded and NOT switch to B.
        await resolveGate.release("mount-B")
        while model.storageResolver.completedResolutions < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(model.currentRootPath, "/Volumes/A", "late mount resolution B must not override newer unmount resolution A")
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertEqual(model.storageResolver.discardedResolutions, 1)
        XCTAssertEqual(model.storageResolver.deliveredResolutions, 1)

        // Clean up background refresh started by unmount-A.
        model.cancelPendingRefreshes()
        await scanGate.release("/Volumes/A#1")
    }

    @MainActor
    func testOrderedEventResolverOlderReturningBFirstBeforeNewerKeepingSameRootA() async {
        let scanGate = KeyedScanGate()
        let resolveGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)

        // Start on A; hold older mount resolution returning B and newer unmount returning A.
        model.storageMayHaveChanged {
            await resolveGate.enter("mount-B")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("mount-B")

        model.storageMayHaveChanged {
            await resolveGate.enter("unmount-A")
            return "/Volumes/A"
        }
        await resolveGate.waitForEnter("unmount-A")

        // Opposite completion order: release older B FIRST while newer A is still blocked.
        await resolveGate.release("mount-B")
        while model.storageResolver.completedResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/A", "superseded older resolution B finishing first must be discarded")
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertEqual(model.refreshCount, 0)
        XCTAssertEqual(model.storageResolver.discardedResolutions, 1)

        // Now release newer A: delivers and refreshes A.
        await resolveGate.release("unmount-A")
        while model.storageResolver.completedResolutions < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertEqual(model.refreshCount, 1)
        XCTAssertEqual(model.storageResolver.deliveredResolutions, 1)

        model.cancelPendingRefreshes()
        await scanGate.release("/Volumes/A#1")
    }

    @MainActor
    func testOrderedEventResolverInvalidatedByExplicitFolderChangeAndCancellation() async {
        let scanGate = KeyedScanGate()
        let resolveGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)

        // 1. Explicit folder change (reloadStorage) invalidates pending resolution.
        model.storageMayHaveChanged {
            await resolveGate.enter("pending-B")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("pending-B")

        model.reloadStorage(root: "/Volumes/C")
        let reloadsAfterExplicit = model.reloadCount
        let refreshesAfterExplicit = model.refreshCount

        await resolveGate.release("pending-B")
        while model.storageResolver.completedResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/C")
        XCTAssertEqual(model.reloadCount, reloadsAfterExplicit)
        XCTAssertEqual(model.refreshCount, refreshesAfterExplicit)
        XCTAssertEqual(model.storageResolver.discardedResolutions, 1)

        // 2. Cancellation (cancelPendingRefreshes) invalidates pending resolution.
        model.storageMayHaveChanged {
            await resolveGate.enter("pending-D")
            return "/Volumes/D"
        }
        await resolveGate.waitForEnter("pending-D")

        model.cancelPendingRefreshes()
        await resolveGate.release("pending-D")
        while model.storageResolver.completedResolutions < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/C")
        XCTAssertEqual(model.reloadCount, reloadsAfterExplicit)
        XCTAssertEqual(model.refreshCount, refreshesAfterExplicit)
        XCTAssertEqual(model.storageResolver.discardedResolutions, 2)
        XCTAssertEqual(model.storageResolver.deliveredResolutions, 0)

        await scanGate.release("/Volumes/C#2")
    }

    @MainActor
    func testGuardedStorageNotificationDuringBusyInvalidatesPendingMountAndReResolvesOnceSafe() async {
        let scanGate = KeyedScanGate()
        let resolveGate = KeyedScanGate()
        let workGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)
        model.diskCatalogByRoot["/Volumes/A"] = ["a": "Game A"]
        model.diskCatalogByRoot["/Volumes/B"] = ["b": "Game B"]
        model.resolveStorageWork = {
            await resolveGate.enter("recheck-A")
            return "/Volumes/A"
        }

        // 1. Start on A. Hold an older mount resolution that captured B.
        model.storageMayHaveChanged {
            await resolveGate.enter("mount-B")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("mount-B")
        let mountGeneration = model.storageResolver.generation

        // 2. Start a job on A. Send an unmount event for B through the guarded entry point while busy is set.
        var observedRootInThen: String?
        var observedCatalogInThen: [String: String]?
        let jobTask = model.runJob(title: "Job on A", then: {
            observedRootInThen = model.currentRootPath
            observedCatalogInThen = model.publishedCatalog
        }) {
            await workGate.enter("job-A")
        }
        await workGate.waitForEnter("job-A")
        XCTAssertEqual(model.busy, "Job on A")

        model.storageMayHaveChanged()
        XCTAssertGreaterThan(
            model.storageResolver.generation,
            mountGeneration,
            "guarded storageMayHaveChanged() must invalidate pending resolution before returning on busy"
        )
        XCTAssertTrue(model.pendingStorageRevalidation)
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")
        XCTAssertEqual(model.reloadCount, 0)

        // 3. Finish the job and publish A. The normal success callback must observe A.
        await workGate.release("job-A")
        await scanGate.waitForEnter("/Volumes/A#1")
        await scanGate.release("/Volumes/A#1")
        let outcome = await jobTask?.value

        XCTAssertEqual(outcome, .published)
        XCTAssertNil(model.busy)
        XCTAssertEqual(observedRootInThen, "/Volumes/A")
        XCTAssertEqual(observedCatalogInThen, ["a": "Game A"])

        // Deferred re-resolution started once the job safely finished.
        await resolveGate.waitForEnter("recheck-A")
        XCTAssertFalse(model.pendingStorageRevalidation)

        // 4. Release the old mount result (capturing B): MUST be discarded and never switch to B.
        await resolveGate.release("mount-B")
        while model.storageResolver.completedResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/A", "late mount B must not switch root after busy clears")
        XCTAssertEqual(model.publishedCatalog, ["a": "Game A"])
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertEqual(model.storageResolver.discardedResolutions, 1)
        XCTAssertEqual(model.storageResolver.deliveredResolutions, 0)

        // Release deferred re-resolution (returns A): delivers and keeps A.
        await resolveGate.release("recheck-A")
        while model.storageResolver.completedResolutions < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertEqual(model.storageResolver.deliveredResolutions, 1)
        XCTAssertEqual(model.storageResolver.discardedResolutions, 1)

        model.cancelPendingRefreshes()
        await scanGate.release("/Volumes/A#2")
    }

    @MainActor
    func testGuardedStorageNotificationBlockedDuringLaunchOrDownloadInvalidatesPendingAndSwitchesWhenSafe() async {
        let scanGate = KeyedScanGate()
        let resolveGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)
        model.diskCatalogByRoot["/Volumes/A"] = ["a": "Game A"]
        model.diskCatalogByRoot["/Volumes/C"] = ["c": "Game C"]
        model.diskCatalogByRoot["/Volumes/D"] = ["d": "Game D"]

        // Hold an older mount resolution returning B.
        model.storageMayHaveChanged {
            await resolveGate.enter("mount-B")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("mount-B")

        // Block with launching, then send a storage notification whose latest disk state is C.
        model.isLaunching = true
        model.resolveStorageWork = {
            await resolveGate.enter("recheck-C")
            return "/Volumes/C"
        }
        model.storageMayHaveChanged()
        XCTAssertTrue(model.pendingStorageRevalidation)
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")

        // Late mount-B completes while launching: must be discarded and not switch to B.
        await resolveGate.release("mount-B")
        while model.storageResolver.completedResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.storageResolver.discardedResolutions, 1)
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")

        // Transition launching -> running: still blocked, no folder switch yet.
        model.isRunning = true
        model.isLaunching = false
        XCTAssertTrue(model.pendingStorageRevalidation)
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")
        XCTAssertEqual(model.reloadCount, 0)

        // Game exits (isRunning = false): deferred re-resolution runs and switches to C.
        model.isRunning = false
        await resolveGate.waitForEnter("recheck-C")
        await resolveGate.release("recheck-C")
        await scanGate.waitForEnter("/Volumes/C#2")
        await scanGate.release("/Volumes/C#2")
        while model.refreshCoordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/C")
        XCTAssertEqual(model.publishedCatalog, ["c": "Game C"])
        XCTAssertEqual(model.reloadCount, 1)

        // Active download also blocks folder changes, invalidates pending resolution, and switches once done.
        model.storageMayHaveChanged {
            await resolveGate.enter("stale-B-2")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("stale-B-2")
        model.isDownloadActive = true
        model.resolveStorageWork = {
            await resolveGate.enter("recheck-D")
            return "/Volumes/D"
        }
        model.storageMayHaveChanged()
        await resolveGate.release("stale-B-2")
        while model.storageResolver.completedResolutions < 3 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/C")
        XCTAssertEqual(model.storageResolver.discardedResolutions, 2)

        model.isDownloadActive = false
        await resolveGate.waitForEnter("recheck-D")
        await resolveGate.release("recheck-D")
        await scanGate.waitForEnter("/Volumes/D#4")
        await scanGate.release("/Volumes/D#4")
        while model.refreshCoordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/D")
        XCTAssertEqual(model.publishedCatalog, ["d": "Game D"])
        XCTAssertEqual(model.reloadCount, 2)
    }

    @MainActor
    func testGuardedStorageDeliveryDuringBusyDefersAndReResolvesOnceSafe() async {
        let scanGate = KeyedScanGate()
        let resolveGate = KeyedScanGate()
        let workGate = KeyedScanGate()
        let model = GatedModelHarness(initialRoot: "/Volumes/A", scanGate: scanGate)
        model.diskCatalogByRoot["/Volumes/A"] = ["a": "Game A"]
        model.diskCatalogByRoot["/Volumes/B"] = ["b": "Game B"]
        model.resolveStorageWork = {
            await resolveGate.enter("recheck-B")
            return "/Volumes/B"
        }

        // Hold mount resolution returning B, then start a job on A before it finishes.
        model.storageMayHaveChanged {
            await resolveGate.enter("mount-B")
            return "/Volumes/B"
        }
        await resolveGate.waitForEnter("mount-B")

        var observedRootInThen: String?
        let jobTask = model.runJob(title: "Job on A", then: {
            observedRootInThen = model.currentRootPath
        }) {
            await workGate.enter("job-A")
        }
        await workGate.waitForEnter("job-A")

        // Mount-B finishes WHILE busy is set: delivery guard keeps A active and defers revalidation.
        await resolveGate.release("mount-B")
        while model.storageResolver.completedResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/A")
        XCTAssertEqual(model.reloadCount, 0)
        XCTAssertTrue(model.pendingStorageRevalidation)

        // Finish job on A: callback sees A, then deferred revalidation safely switches to B.
        await workGate.release("job-A")
        await scanGate.waitForEnter("/Volumes/A#1")
        await scanGate.release("/Volumes/A#1")
        let outcome = await jobTask?.value
        XCTAssertEqual(outcome, .published)
        XCTAssertEqual(observedRootInThen, "/Volumes/A")

        await resolveGate.waitForEnter("recheck-B")
        await resolveGate.release("recheck-B")
        await scanGate.waitForEnter("/Volumes/B#3")
        await scanGate.release("/Volumes/B#3")
        while model.refreshCoordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(model.currentRootPath, "/Volumes/B")
        XCTAssertEqual(model.publishedCatalog, ["b": "Game B"])
        XCTAssertEqual(model.reloadCount, 1)
    }
}
