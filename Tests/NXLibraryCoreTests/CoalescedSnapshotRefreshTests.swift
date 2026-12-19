import Foundation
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

    private nonisolated static func currentThreadIsMain() -> Bool {
        Thread.isMainThread
    }

    @MainActor
    func testRequestReturnsImmediatelyWithoutBlockingMainActor() async {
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
        let gate = ScanGate()
        var currentRoot = "/Volumes/OldDrive/GamePort"
        var appliedRoots: [String] = []

        let coordinator = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: currentRoot,
            makeInput: { (currentRoot, currentRoot) },
            work: { pass in
                await gate.enterScan()
                return pass.input
            },
            apply: { snapshot in
                appliedRoots.append(snapshot.output)
            }
        )

        coordinator.request()
        await gate.waitForStarts(1)

        // Storage changes while the old scan is in flight.
        currentRoot = "/Volumes/NewDrive/GamePort"
        coordinator.invalidate(rootKey: currentRoot)
        let reloadWaiter = Task { @MainActor in
            await coordinator.requestAsync()
        }

        // Release old scan -> discarded; then release new scan -> applied.
        await gate.releaseNext()
        await gate.waitForStarts(2)
        await gate.releaseNext()
        await reloadWaiter.value

        XCTAssertEqual(appliedRoots, ["/Volumes/NewDrive/GamePort"])
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 1)
        XCTAssertEqual(coordinator.activeRootKey, "/Volumes/NewDrive/GamePort")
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
