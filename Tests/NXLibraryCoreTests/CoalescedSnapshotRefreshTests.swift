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
        await waiter.value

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
        await dismissedViewTask.value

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
        await followUp.value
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
        let jobFinish = Task { @MainActor in
            await coordinator.requestAsync()
            observedInThen = published
        }

        // Release the earlier scan (discarded), then the job's refresh scan (applied).
        await gate.releaseNext()
        await gate.waitForStarts(2)
        await gate.releaseNext()
        await jobFinish.value

        XCTAssertEqual(observedInThen, "after-job")
        XCTAssertEqual(published, "after-job")
    }
}
