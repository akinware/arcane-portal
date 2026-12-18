import XCTest
import NXLibraryCore

final class SingleFlightGroupTests: XCTestCase {
    private actor ValueHost {
        private var group = SingleFlightGroup<String, String, Never>()
        var starts = 0
        var emptyReleases = 0

        func run(
            key: String,
            maxConcurrent: Int? = nil,
            work: @escaping @Sendable () async -> String
        ) async -> String {
            guard let handle = group.joinOrStart(for: key, maxConcurrent: maxConcurrent, makeTask: {
                starts += 1
                return Task { await work() }
            }) else { return "rejected" }
            return await handle.awaitValue(on: self, cancelledValue: "cancelled") { host, handle in
                if host.group.release(handle) {
                    host.emptyReleases += 1
                }
            }
        }

        func cancelAll() {
            group.cancelAll()
        }

        var activeCount: Int { group.count }

        func contains(_ key: String) -> Bool { group.contains(key) }
    }

    private actor ThrowingHost {
        private var group = SingleFlightGroup<String, String, Error>()
        var starts = 0
        var emptyReleases = 0

        func run(
            key: String,
            work: @escaping @Sendable () async throws -> String
        ) async throws -> String {
            guard let handle = group.joinOrStart(for: key, makeTask: {
                starts += 1
                return Task { try await work() }
            }) else { throw URLError(.resourceUnavailable) }
            return try await handle.awaitValue(on: self) { host, handle in
                if host.group.release(handle) {
                    host.emptyReleases += 1
                }
            }
        }

        var activeCount: Int { group.count }
    }

    private actor Gate {
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if released { return }
            await withCheckedContinuation { continuation in
                if released { continuation.resume() }
                else { waiters.append(continuation) }
            }
        }

        func open() {
            released = true
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    func testSharedWaitersCoalesceIntoOneTask() async {
        let host = ValueHost()
        let gate = Gate()
        let started = expectation(description: "work started")

        let first = Task {
            await host.run(key: "alpha") {
                started.fulfill()
                await gate.wait()
                return "payload"
            }
        }
        await fulfillment(of: [started], timeout: 2)

        let second = Task {
            await host.run(key: "alpha") {
                XCTFail("second waiter must join existing flight")
                return "unexpected"
            }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await gate.open()

        let (a, b) = await (first.value, second.value)
        XCTAssertEqual(a, "payload")
        XCTAssertEqual(b, "payload")
        let starts = await host.starts
        let activeCount = await host.activeCount
        let emptyReleases = await host.emptyReleases
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(activeCount, 0)
        XCTAssertEqual(emptyReleases, 1)
    }

    func testCancellingOneSharedWaiterKeepsFlightAliveForRemainingWaiter() async {
        let host = ValueHost()
        let gate = Gate()
        let started = expectation(description: "work started")

        let first = Task {
            await host.run(key: "shared") {
                started.fulfill()
                await gate.wait()
                return Task.isCancelled ? "task-cancelled" : "ok"
            }
        }
        await fulfillment(of: [started], timeout: 2)

        let second = Task {
            await host.run(key: "shared") {
                XCTFail("second waiter must join existing flight")
                return "unexpected"
            }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)

        first.cancel()
        try? await Task.sleep(nanoseconds: 20_000_000)
        let stillActive = await host.contains("shared")
        XCTAssertTrue(stillActive)

        await gate.open()
        let (cancelledResult, survivingResult) = await (first.value, second.value)
        XCTAssertEqual(cancelledResult, "cancelled")
        XCTAssertEqual(survivingResult, "ok")
        let activeCount = await host.activeCount
        let emptyReleases = await host.emptyReleases
        XCTAssertEqual(activeCount, 0)
        XCTAssertEqual(emptyReleases, 1)
    }

    func testSoleWaiterCancellationCancelsTaskAndSignalsEmpty() async {
        let host = ValueHost()
        let started = expectation(description: "work started")
        let stopped = expectation(description: "work cancelled")

        let waiter = Task {
            await host.run(key: "solo") {
                started.fulfill()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return "finished"
                } catch {
                    stopped.fulfill()
                    return "stopped"
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)

        waiter.cancel()
        await fulfillment(of: [stopped], timeout: 2)

        let result = await waiter.value
        XCTAssertEqual(result, "cancelled")
        let activeCount = await host.activeCount
        let emptyReleases = await host.emptyReleases
        XCTAssertEqual(activeCount, 0)
        XCTAssertEqual(emptyReleases, 1)
    }

    func testMaxConcurrentRejectsNewKeysWhileAllowingJoinsOnActiveKeys() async {
        let host = ValueHost()
        let gateA = Gate()
        let gateB = Gate()
        let startedA = expectation(description: "a started")
        let startedB = expectation(description: "b started")

        let taskA = Task {
            await host.run(key: "a", maxConcurrent: 2) {
                startedA.fulfill()
                await gateA.wait()
                return "value-a"
            }
        }
        let taskB = Task {
            await host.run(key: "b", maxConcurrent: 2) {
                startedB.fulfill()
                await gateB.wait()
                return "value-b"
            }
        }
        await fulfillment(of: [startedA, startedB], timeout: 2)

        // Third distinct key is rejected while 2 flights are active.
        let rejected = await host.run(key: "c", maxConcurrent: 2) {
            XCTFail("rejected flight must not run makeTask")
            return "unexpected"
        }
        XCTAssertEqual(rejected, "rejected")

        // Joining an already-active key is still permitted at the cap.
        let joinedA = Task {
            await host.run(key: "a", maxConcurrent: 2) {
                XCTFail("join must not start a new task")
                return "unexpected"
            }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)

        await gateA.open()
        let (a1, a2) = await (taskA.value, joinedA.value)
        XCTAssertEqual(a1, "value-a")
        XCTAssertEqual(a2, "value-a")

        // After "a" finishes, a slot is free and "c" succeeds.
        let valueC = await host.run(key: "c", maxConcurrent: 2) { "value-c" }
        XCTAssertEqual(valueC, "value-c")

        await gateB.open()
        let bValue = await taskB.value
        XCTAssertEqual(bValue, "value-b")
        let starts = await host.starts
        XCTAssertEqual(starts, 3)
    }

    func testCancelAllCancelsEveryActiveFlightAndClearsGroup() async {
        let host = ValueHost()
        let started1 = expectation(description: "flight 1 started")
        let started2 = expectation(description: "flight 2 started")
        let cancelled1 = expectation(description: "flight 1 cancelled")
        let cancelled2 = expectation(description: "flight 2 cancelled")

        let first = Task {
            await host.run(key: "k1") {
                started1.fulfill()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return "done"
                } catch {
                    cancelled1.fulfill()
                    return "cancelled"
                }
            }
        }
        let second = Task {
            await host.run(key: "k2") {
                started2.fulfill()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return "done"
                } catch {
                    cancelled2.fulfill()
                    return "cancelled"
                }
            }
        }
        await fulfillment(of: [started1, started2], timeout: 2)

        await host.cancelAll()
        let activeCount = await host.activeCount
        XCTAssertEqual(activeCount, 0)
        await fulfillment(of: [cancelled1, cancelled2], timeout: 2)
        _ = await (first.value, second.value)
    }

    func testReleaseIsIdempotentForStaleFlightOrDuplicateWaiter() {
        var group = SingleFlightGroup<String, Int, Never>()
        let h1 = group.joinOrStart(for: "k", makeTask: { Task { 1 } })!
        let h2 = group.joinOrStart(for: "k", makeTask: { Task { 2 } })!

        XCTAssertFalse(group.release(key: "k", flightID: UUID(), waiterID: h1.waiterID))
        XCTAssertFalse(group.release(key: "k", flightID: h1.flightID, waiterID: h1.waiterID))
        // Releasing h1 a second time is a no-op and does not clear h2's flight.
        XCTAssertFalse(group.release(key: "k", flightID: h1.flightID, waiterID: h1.waiterID))
        XCTAssertEqual(group.count, 1)

        // Releasing the last remaining waiter clears the flight and returns true.
        XCTAssertTrue(group.release(key: "k", flightID: h2.flightID, waiterID: h2.waiterID))
        XCTAssertEqual(group.count, 0)
        // Releasing again after clearing returns false.
        XCTAssertFalse(group.release(key: "k", flightID: h2.flightID, waiterID: h2.waiterID))
    }

    func testThrowingFlightSharesSuccessPropagatesErrorAndHandlesCancellation() async throws {
        let host = ThrowingHost()
        let gate = Gate()
        let started = expectation(description: "throwing work started")

        let a = Task {
            try await host.run(key: "ok") {
                started.fulfill()
                await gate.wait()
                return "data"
            }
        }
        await fulfillment(of: [started], timeout: 2)
        let b = Task {
            try await host.run(key: "ok") {
                XCTFail("second waiter must join existing throwing flight")
                return "unexpected"
            }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await gate.open()

        let valueA = try await a.value
        let valueB = try await b.value
        XCTAssertEqual(valueA, "data")
        XCTAssertEqual(valueB, "data")
        let starts = await host.starts
        XCTAssertEqual(starts, 1)

        do {
            _ = try await host.run(key: "fail") { throw URLError(.badServerResponse) }
            XCTFail("expected error")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }

        let cancelStarted = expectation(description: "cancel target started")
        let cancelStopped = expectation(description: "cancel target stopped")
        let cancelling = Task {
            try await host.run(key: "cancel") {
                cancelStarted.fulfill()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    return "late"
                } catch {
                    cancelStopped.fulfill()
                    throw error
                }
            }
        }
        await fulfillment(of: [cancelStarted], timeout: 2)
        cancelling.cancel()
        await fulfillment(of: [cancelStopped], timeout: 2)
        do {
            _ = try await cancelling.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        let activeCount = await host.activeCount
        XCTAssertEqual(activeCount, 0)
    }
}
