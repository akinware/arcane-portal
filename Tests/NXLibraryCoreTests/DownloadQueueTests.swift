#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import XCTest
@testable import NXLibraryCore

final class DownloadQueueTests: XCTestCase {
    func testFIFOQueueEnforcesSingleActiveAndDeduplicates() {
        var state = DownloadQueueState()
        let steam = DownloadQueueEntry(storefront: .steam, appID: "730", title: "Counter-Strike 2", origin: .spotlight)
        let epic = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .console)
        let gog = DownloadQueueEntry(storefront: .gog, appID: "1207658924", title: "The Witcher 3", origin: .console)

        guard case .enqueued(let steamID) = state.enqueue(steam),
              case .enqueued(let epicID) = state.enqueue(epic),
              case .enqueued(let gogID) = state.enqueue(gog) else {
            return XCTFail("Expected all three distinct games to enqueue")
        }

        // Duplicate enqueue returns existing ID instead of adding a duplicate.
        let duplicate = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .spotlight)
        XCTAssertEqual(state.enqueue(duplicate), .alreadyPresent(epicID))
        XCTAssertEqual(state.entries.count, 3)

        // First runnable is Steam (FIFO).
        XCTAssertEqual(state.nextRunnableID(), steamID)
        XCTAssertTrue(state.markPreparing(steamID))
        XCTAssertTrue(state.hasActiveDownload)

        // While Steam is active, no second download may start.
        XCTAssertNil(state.nextRunnableID())

        // While Steam is stopping, it still occupies the active slot.
        XCTAssertTrue(state.markStopping(steamID))
        XCTAssertTrue(state.hasActiveDownload)
        XCTAssertNil(state.nextRunnableID())

        // Completing Steam frees the slot for Epic next.
        XCTAssertTrue(state.markCompleted(steamID))
        XCTAssertFalse(state.hasActiveDownload)
        XCTAssertEqual(state.nextRunnableID(), epicID)

        XCTAssertTrue(state.markPreparing(epicID))
        XCTAssertTrue(state.markPaused(epicID))
        // Pausing Epic frees the slot for GOG next.
        XCTAssertEqual(state.nextRunnableID(), gogID)
    }

    func testPauseResumeRetryAndRemoveTransitions() {
        var state = DownloadQueueState()
        let entry = DownloadQueueEntry(storefront: .epic, appID: "Catnip", title: "Hades", origin: .spotlight)
        guard case .enqueued(let id) = state.enqueue(entry) else {
            return XCTFail("Expected enqueue")
        }

        XCTAssertTrue(state.markDownloading(id, telemetry: DownloadTelemetry(percent: 42.5, bytesPerSecond: 10_000_000, etaSeconds: 30)))
        XCTAssertTrue(state.markStopping(id, statusLine: "Pausing…"))
        XCTAssertEqual(state.entry(id: id)?.status, .stopping)
        XCTAssertTrue(state.hasActiveDownload)
        XCTAssertTrue(state.markPaused(id))
        let paused = state.entry(id: id)
        XCTAssertEqual(paused?.status, .paused)
        XCTAssertEqual(paused?.telemetry.percent, 42.5)
        XCTAssertNil(paused?.telemetry.bytesPerSecond)
        XCTAssertNil(paused?.telemetry.etaSeconds)

        XCTAssertTrue(state.resume(id))
        XCTAssertEqual(state.entry(id: id)?.status, .queued)
        XCTAssertEqual(state.nextRunnableID(), id)

        XCTAssertTrue(state.markFailed(id, message: "Network timeout"))
        XCTAssertEqual(state.entry(id: id)?.status, .failed)
        XCTAssertEqual(state.entry(id: id)?.errorMessage, "Network timeout")

        XCTAssertTrue(state.retry(id))
        XCTAssertEqual(state.entry(id: id)?.status, .queued)
        XCTAssertNil(state.entry(id: id)?.errorMessage)

        XCTAssertNotNil(state.remove(id))
        XCTAssertTrue(state.entries.isEmpty)
    }

    func testDiskSpaceCheckThresholds() {
        let gib: Int64 = 1_073_741_824

        let okKnown = DownloadDiskSpaceCheck.evaluate(
            freeBytes: 50 * gib,
            requiredBytes: 20 * gib,
            volumeName: "Macintosh HD"
        )
        XCTAssertEqual(okKnown.severity, .ok)

        let insufficientKnown = DownloadDiskSpaceCheck.evaluate(
            freeBytes: 15 * gib,
            requiredBytes: 20 * gib,
            volumeName: "External SSD"
        )
        XCTAssertTrue(insufficientKnown.severity.isInsufficient)
        XCTAssertTrue(insufficientKnown.severity.message?.contains("External SSD") == true)

        let warningUnknown = DownloadDiskSpaceCheck.evaluate(
            freeBytes: 3 * gib,
            requiredBytes: nil,
            volumeName: "Macintosh HD"
        )
        XCTAssertTrue(warningUnknown.severity.requiresConfirmation)
        XCTAssertFalse(warningUnknown.severity.isInsufficient)

        let insufficientUnknown = DownloadDiskSpaceCheck.evaluate(
            freeBytes: 1 * gib,
            requiredBytes: nil,
            volumeName: "Macintosh HD"
        )
        XCTAssertTrue(insufficientUnknown.severity.isInsufficient)
    }

    func testLegendaryAndGOGProgressParsing() {
        let legendaryLine = "[DLManager] INFO: = Progress: 45.2% (1234.5/2730.0 MiB), Running for 00:01:23, ETA: 00:01:40"
        let parsed = DownloadProgressParser.parseLegendaryLine(legendaryLine)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.percent ?? 0, 45.2, accuracy: 0.01)
        XCTAssertNotNil(parsed?.downloadedBytes)
        XCTAssertNotNil(parsed?.totalBytes)
        XCTAssertEqual(parsed?.etaSeconds ?? 0, 100, accuracy: 0.5)

        let speedLine = "[DLManager] INFO:  - Download - 15.50 MiB/s (raw) / 14.80 MiB/s (decompressed)"
        let speedParsed = DownloadProgressParser.parseLegendaryLine(speedLine)
        XCTAssertNotNil(speedParsed?.bytesPerSecond)
        XCTAssertGreaterThan(speedParsed?.bytesPerSecond ?? 0, 15_000_000)

        let gogLine = "Downloaded: 62.5% (1.25/2.00 GB) 20.0 MB/s ETA: 00:00:38"
        let gogParsed = DownloadProgressParser.parseGOGLine(gogLine)
        XCTAssertEqual(gogParsed?.percent ?? 0, 62.5, accuracy: 0.01)
        XCTAssertEqual(gogParsed?.etaSeconds ?? 0, 38, accuracy: 0.5)
        XCTAssertEqual(gogParsed?.bytesPerSecond ?? 0, 20_000_000, accuracy: 1000)
    }

    func testTelemetryEstimatorComputesSpeedAndETA() {
        var estimator = DownloadTelemetryEstimator()
        let start = Date(timeIntervalSince1970: 1_000)
        _ = estimator.sample(now: start, downloadedBytes: 0, totalBytes: 100_000_000, percent: 0)
        let result = estimator.sample(now: start.addingTimeInterval(2), downloadedBytes: 20_000_000, totalBytes: 100_000_000, percent: 20)
        XCTAssertEqual(result.bytesPerSecond ?? 0, 10_000_000, accuracy: 100)
        XCTAssertEqual(result.etaSeconds ?? 0, 8.0, accuracy: 0.1)
    }

    func testPersistenceRoundTripConvertsActiveToPausedAndDropsFinished() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("download-queue-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("download-queue.json")
        let store = DownloadQueuePersistence(fileURL: file)

        let active = DownloadQueueEntry(
            storefront: .steam,
            appID: "570",
            title: "Dota 2",
            origin: .spotlight,
            status: .downloading,
            telemetry: DownloadTelemetry(percent: 55, bytesPerSecond: 5_000_000, etaSeconds: 120)
        )
        let queued = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .console, status: .queued)
        let completed = DownloadQueueEntry(storefront: .gog, appID: "123", title: "Done Game", origin: .console, status: .completed)
        let failed = DownloadQueueEntry(storefront: .gog, appID: "456", title: "Failed Game", origin: .console, status: .failed, errorMessage: "Err")

        store.save([active, queued, completed, failed])
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].appID, "570")
        XCTAssertEqual(loaded[0].status, .paused)
        XCTAssertEqual(loaded[0].telemetry.percent, 55)
        XCTAssertNil(loaded[0].telemetry.bytesPerSecond)
        XCTAssertEqual(loaded[1].appID, "Sugar")
        XCTAssertEqual(loaded[1].status, .queued)
    }

    // MARK: - Deterministic Coordinator & Process Safety Tests

    @MainActor
    func testPauseAndCancelUseStoppingStateAndEnforceOneLiveWorker() async throws {
        let gate = DeterministicWorkerGate()
        let coordinator = DownloadQueueCoordinator { entry, handle, emit in
            try await gate.runWorker(entry: entry, handle: handle, emit: emit)
        }

        let first = DownloadQueueEntry(storefront: .steam, appID: "730", title: "Counter-Strike 2", origin: .spotlight)
        let second = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .console)
        let third = DownloadQueueEntry(storefront: .gog, appID: "1207658924", title: "The Witcher 3", origin: .console)

        guard case .enqueued(let firstID) = coordinator.enqueue(first),
              case .enqueued(let secondID) = coordinator.enqueue(second),
              case .enqueued(let thirdID) = coordinator.enqueue(third) else {
            return XCTFail("Expected all three entries to enqueue")
        }

        // Wait for first worker to start.
        await gate.waitUntilLaunchCount(1)
        let initialLiveWorkers = await gate.liveWorkers
        let initialStartedIDs = await gate.startedIDs
        XCTAssertEqual(initialLiveWorkers, 1)
        XCTAssertEqual(initialStartedIDs, [firstID])

        // Pause first: must enter `.stopping`, keep active slot, and NOT pump second yet.
        coordinator.pause(id: firstID)
        XCTAssertEqual(coordinator.state.entry(id: firstID)?.status, .stopping)
        XCTAssertTrue(coordinator.state.hasActiveDownload)
        XCTAssertTrue(coordinator.isStoppingActiveWorker)
        let firstStopCount = await gate.stopSignalCount(for: firstID)
        XCTAssertEqual(firstStopCount, 1)
        await Task.yield()
        await Task.yield()
        let startedWhilePausingFirst = await gate.startedIDs
        let maxLiveWhilePausingFirst = await gate.maxLiveWorkers
        XCTAssertEqual(startedWhilePausingFirst, [firstID], "Second worker must not start before first confirms exit")
        XCTAssertEqual(maxLiveWhilePausingFirst, 1)

        // Release first worker exit: only now does first become `.paused` and second start.
        await gate.releaseLaunch(1, result: .failure(CancellationError()))
        await gate.waitUntilLaunchCount(2)
        XCTAssertEqual(coordinator.state.entry(id: firstID)?.status, .paused)
        let startedAfterFirstPaused = await gate.startedIDs
        let maxLiveAfterFirstPaused = await gate.maxLiveWorkers
        XCTAssertEqual(startedAfterFirstPaused, [firstID, secondID])
        XCTAssertEqual(maxLiveAfterFirstPaused, 1)

        // Cancel second: must enter `.stopping`, stay in queue, and NOT pump third yet.
        coordinator.cancel(id: secondID)
        XCTAssertEqual(coordinator.state.entry(id: secondID)?.status, .stopping)
        XCTAssertTrue(coordinator.state.hasActiveDownload)
        let secondStopCount = await gate.stopSignalCount(for: secondID)
        XCTAssertEqual(secondStopCount, 1)
        await Task.yield()
        await Task.yield()
        let startedWhileCancellingSecond = await gate.startedIDs
        let maxLiveWhileCancellingSecond = await gate.maxLiveWorkers
        XCTAssertEqual(startedWhileCancellingSecond, [firstID, secondID], "Third worker must not start before cancelled worker confirms exit")
        XCTAssertEqual(maxLiveWhileCancellingSecond, 1)

        // Release second worker exit: second is removed and third starts.
        await gate.releaseLaunch(2, result: .failure(CancellationError()))
        await gate.waitUntilLaunchCount(3)
        XCTAssertNil(coordinator.state.entry(id: secondID))
        let startedAfterSecondCancelled = await gate.startedIDs
        let maxLiveAfterSecondCancelled = await gate.maxLiveWorkers
        XCTAssertEqual(startedAfterSecondCancelled, [firstID, secondID, thirdID])
        XCTAssertEqual(maxLiveAfterSecondCancelled, 1)

        // Complete third worker cleanly.
        await gate.releaseLaunch(3, result: .success(DownloadWorkerOutcome()))
        await coordinator.waitForActiveWorkerExit()
        XCTAssertEqual(coordinator.state.entry(id: thirdID)?.status, .completed)
        XCTAssertFalse(coordinator.state.hasActiveDownload)
        let finalMaxLiveWorkers = await gate.maxLiveWorkers
        XCTAssertEqual(finalMaxLiveWorkers, 1)
    }

    @MainActor
    func testSameEntryResumeWhileStoppingAndAfterPause() async throws {
        let gate = DeterministicWorkerGate()
        let coordinator = DownloadQueueCoordinator { entry, handle, emit in
            try await gate.runWorker(entry: entry, handle: handle, emit: emit)
        }

        let entry = DownloadQueueEntry(storefront: .epic, appID: "Catnip", title: "Hades", origin: .spotlight)
        guard case .enqueued(let entryID) = coordinator.enqueue(entry) else {
            return XCTFail("Expected enqueue")
        }

        await gate.waitUntilLaunchCount(1)
        await gate.emitOnLaunch(1, .progress(DownloadTelemetry(percent: 40)))
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.telemetry.percent, 40)

        // Pause then immediately request resume on the SAME entry while launch #1 is still stopping.
        coordinator.pause(id: entryID)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .stopping)

        coordinator.resume(id: entryID)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .stopping)
        await Task.yield()
        await Task.yield()
        let launchCountWhileStopping = await gate.launchCount
        let maxLiveWhileStopping = await gate.maxLiveWorkers
        XCTAssertEqual(launchCountWhileStopping, 1, "Same-entry resume must wait for stopping worker exit before relaunching")
        XCTAssertEqual(maxLiveWhileStopping, 1)

        // Once launch #1 confirms exit, launch #2 starts automatically for the same entry.
        await gate.releaseLaunch(1, result: .failure(CancellationError()))
        await gate.waitUntilLaunchCount(2)
        XCTAssertEqual(coordinator.activeEntryID, entryID)
        let maxLiveAfterResume = await gate.maxLiveWorkers
        XCTAssertEqual(maxLiveAfterResume, 1)

        // Now pause, wait for full exit to `.paused`, and resume normally.
        coordinator.pause(id: entryID)
        await gate.releaseLaunch(2, result: .failure(CancellationError()))
        await coordinator.waitForActiveWorkerExit()
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .paused)

        coordinator.resume(id: entryID)
        await gate.waitUntilLaunchCount(3)
        await gate.releaseLaunch(3, result: .success(DownloadWorkerOutcome(executablePath: "/tmp/hades.exe")))
        await coordinator.waitForActiveWorkerExit()

        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .completed)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.executablePath, "/tmp/hades.exe")
        let finalMaxLive = await gate.maxLiveWorkers
        XCTAssertEqual(finalMaxLive, 1)
    }

    @MainActor
    func testStaleCompletionAndStaleEventsAreIgnored() async throws {
        let gate = DeterministicWorkerGate()
        let coordinator = DownloadQueueCoordinator { entry, handle, emit in
            try await gate.runWorker(entry: entry, handle: handle, emit: emit)
        }

        let entry = DownloadQueueEntry(storefront: .steam, appID: "440", title: "TF2", origin: .spotlight)
        guard case .enqueued(let entryID) = coordinator.enqueue(entry) else {
            return XCTFail("Expected enqueue")
        }

        await gate.waitUntilLaunchCount(1)
        guard let token1 = coordinator.activeWorkerToken else {
            return XCTFail("Expected active worker token for launch 1")
        }
        await gate.emitOnLaunch(1, .progress(DownloadTelemetry(percent: 25)))
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.telemetry.percent, 25)

        // Pause and let launch #1 exit, then resume into launch #2.
        coordinator.pause(id: entryID)
        await gate.releaseLaunch(1, result: .failure(CancellationError()))
        await coordinator.waitForActiveWorkerExit()
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .paused)

        coordinator.resume(id: entryID)
        await gate.waitUntilLaunchCount(2)
        guard let token2 = coordinator.activeWorkerToken else {
            return XCTFail("Expected active worker token for launch 2")
        }
        XCTAssertNotEqual(token1, token2)
        await gate.emitOnLaunch(2, .progress(DownloadTelemetry(percent: 60)))
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.telemetry.percent, 60)

        // Fire stale event and stale completions from launch #1 while launch #2 is active.
        await gate.emitOnLaunch(1, .progress(DownloadTelemetry(percent: 5)))
        coordinator.completeWorker(token: token1, entryID: entryID, result: .failure(CancellationError()))
        coordinator.completeWorker(
            token: token1,
            entryID: entryID,
            result: .success(DownloadWorkerOutcome(executablePath: "/stale/path.exe"))
        )

        // Launch #2 must remain completely unaffected.
        XCTAssertEqual(coordinator.activeWorkerToken, token2)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .downloading)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.telemetry.percent, 60)
        XCTAssertNil(coordinator.state.entry(id: entryID)?.executablePath)

        // Now complete launch #2 cleanly.
        await gate.releaseLaunch(2, result: .success(DownloadWorkerOutcome(executablePath: "/fresh/path.exe")))
        await coordinator.waitForActiveWorkerExit()
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .completed)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.executablePath, "/fresh/path.exe")
    }

    @MainActor
    func testIndependentProcessSafetyDoesNotTerminateSiblingWithIdenticalBinaryAndArgs() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-proc-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("mock-downloader.sh")
        let script = """
        #!/bin/sh
        echo "READY"
        exec /bin/sleep 30
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let sharedArgs = ["install", "SameApp", "--base-path", dir.path]

        // 1. Spawn an independent sibling process with the exact same executable and arguments.
        let sibling = Process()
        sibling.executableURL = scriptURL
        sibling.arguments = sharedArgs
        let siblingPipe = Pipe()
        sibling.standardOutput = siblingPipe
        sibling.standardError = siblingPipe
        sibling.standardInput = FileHandle.nullDevice
        try sibling.run()
        defer {
            if sibling.isRunning {
                sibling.terminate()
                sibling.waitUntilExit()
            }
        }
        // Wait until sibling emits READY so we know it is running.
        _ = siblingPipe.fileHandleForReading.availableData
        XCTAssertTrue(sibling.isRunning)
        let siblingPID = sibling.processIdentifier
        XCTAssertEqual(kill(siblingPID, 0), 0)

        // 2. Start a queue worker owning a separate process with the exact same executable and arguments.
        let readySignal = ReadySignal()
        let ownedPIDBox = PIDBox()
        let coordinator = DownloadQueueCoordinator { _, handle, _ in
            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 1.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )
            let result = try await owned.run(executableURL: scriptURL, arguments: sharedArgs) { line in
                if line.contains("READY") {
                    if let pid = owned.processIdentifier {
                        ownedPIDBox.set(pid)
                    }
                    Task { await readySignal.signal() }
                }
            }
            if handle.isStopRequested || result.wasStopped {
                throw CancellationError()
            }
            return DownloadWorkerOutcome()
        }

        let entry = DownloadQueueEntry(storefront: .epic, appID: "SameApp", title: "SameApp", origin: .console)
        guard case .enqueued(let entryID) = coordinator.enqueue(entry) else {
            return XCTFail("Expected enqueue")
        }

        await readySignal.wait()
        let ownedPID = ownedPIDBox.get()
        XCTAssertNotNil(ownedPID)
        XCTAssertNotEqual(ownedPID, siblingPID)

        // 3. Pause the queue worker and await confirmed exit.
        coordinator.pause(id: entryID)
        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .stopping)
        await coordinator.waitForActiveWorkerExit()

        XCTAssertEqual(coordinator.state.entry(id: entryID)?.status, .paused)
        // Owned process must be terminated, while independent sibling MUST still be alive.
        if let ownedPID {
            XCTAssertNotEqual(kill(ownedPID, 0), 0, "Owned worker process should have exited")
        }
        XCTAssertTrue(sibling.isRunning, "Independent sibling process must not be terminated")
        XCTAssertEqual(kill(siblingPID, 0), 0, "Independent sibling PID must remain alive")
    }

    @MainActor
    func testStoreRoutesExecuteIntoDisposableDestinations() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-store-routes-\(UUID().uuidString)", isDirectory: true)
        let steamDest = root.appendingPathComponent("steam/730", isDirectory: true)
        let epicDest = root.appendingPathComponent("epic", isDirectory: true)
        let gogDest = root.appendingPathComponent("gog/1207658924", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let fm = FileManager.default
        for dir in [steamDest, epicDest, gogDest, binDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }

        func writeScript(_ name: String, body: String) throws -> URL {
            let url = binDir.appendingPathComponent(name)
            try body.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }

        let steamScript = try writeScript("mock-depotdownloader.sh", body: """
        #!/bin/sh
        echo "Logging 'tester' into Steam3..."
        echo " 50.00% game/cs2.exe"
        mkdir -p "\(steamDest.path)"
        touch "\(steamDest.path)/cs2.exe"
        echo "100.00% game/cs2.exe"
        """)
        let epicScript = try writeScript("mock-legendary.sh", body: """
        #!/bin/sh
        echo "[DLManager] INFO: = Progress: 50.0% (500.0/1000.0 MiB), Running for 00:00:10, ETA: 00:00:10"
        mkdir -p "\(epicDest.path)/Sugar"
        touch "\(epicDest.path)/Sugar/RocketLeague.exe"
        echo "[DLManager] INFO: = Progress: 100.0% (1000.0/1000.0 MiB), Running for 00:00:20, ETA: 00:00:00"
        """)
        let gogScript = try writeScript("mock-gogdl.sh", body: """
        #!/bin/sh
        echo "Downloaded: 75.0% (1.50/2.00 GB) 25.0 MB/s ETA: 00:00:20"
        mkdir -p "\(gogDest.path)"
        touch "\(gogDest.path)/witcher3.exe"
        echo "Downloaded: 100.0% (2.00/2.00 GB) 25.0 MB/s ETA: 00:00:00"
        """)

        let concurrency = ConcurrencyRecorder()
        let coordinator = DownloadQueueCoordinator { entry, handle, emit in
            await concurrency.enter(entry.storefront)

            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 1.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )

            let scriptURL: URL
            let args: [String]
            let expectedExe: URL
            switch entry.storefront {
            case .steam:
                scriptURL = steamScript
                args = ["-app", entry.appID, "-dir", steamDest.path]
                expectedExe = steamDest.appendingPathComponent("cs2.exe")
            case .epic:
                scriptURL = epicScript
                args = ["install", entry.appID, "--platform", "Windows", "--base-path", epicDest.path, "-y"]
                expectedExe = epicDest.appendingPathComponent("Sugar/RocketLeague.exe")
            case .gog:
                scriptURL = gogScript
                args = ["download", entry.appID, "--platform", "windows", "--path", gogDest.path]
                expectedExe = gogDest.appendingPathComponent("witcher3.exe")
            }

            do {
                let result = try await owned.run(executableURL: scriptURL, arguments: args) { line in
                    Task { @MainActor in
                        switch entry.storefront {
                        case .steam:
                            if line.contains("%") {
                                emit(.progress(DownloadTelemetry(percent: 50, detail: line)))
                            }
                        case .epic:
                            if let parsed = DownloadProgressParser.parseLegendaryLine(line) {
                                emit(.progress(DownloadTelemetry(
                                    percent: parsed.percent,
                                    downloadedBytes: parsed.downloadedBytes,
                                    totalBytes: parsed.totalBytes,
                                    bytesPerSecond: parsed.bytesPerSecond,
                                    etaSeconds: parsed.etaSeconds,
                                    detail: parsed.detail
                                )))
                            }
                        case .gog:
                            if let parsed = DownloadProgressParser.parseGOGLine(line) {
                                emit(.progress(DownloadTelemetry(
                                    percent: parsed.percent,
                                    downloadedBytes: parsed.downloadedBytes,
                                    totalBytes: parsed.totalBytes,
                                    bytesPerSecond: parsed.bytesPerSecond,
                                    etaSeconds: parsed.etaSeconds,
                                    detail: parsed.detail
                                )))
                            }
                        }
                    }
                }
                await concurrency.leave()
                if handle.isStopRequested || result.wasStopped { throw CancellationError() }
                guard result.terminationStatus == 0 else {
                    throw NSError(domain: "DownloadQueueTests", code: Int(result.terminationStatus))
                }
                return DownloadWorkerOutcome(executablePath: expectedExe.path)
            } catch {
                await concurrency.leave()
                throw error
            }
        }

        let steamEntry = DownloadQueueEntry(storefront: .steam, appID: "730", title: "CS2", origin: .spotlight)
        let epicEntry = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .console)
        let gogEntry = DownloadQueueEntry(storefront: .gog, appID: "1207658924", title: "Witcher 3", origin: .console)

        guard case .enqueued(let steamID) = coordinator.enqueue(steamEntry),
              case .enqueued(let epicID) = coordinator.enqueue(epicEntry),
              case .enqueued(let gogID) = coordinator.enqueue(gogEntry) else {
            return XCTFail("Expected all three store entries to enqueue")
        }

        // Wait until all three sequential workers finish.
        while coordinator.state.hasActiveDownload || !coordinator.state.queuedEntries.isEmpty {
            await coordinator.waitForActiveWorkerExit()
        }

        XCTAssertEqual(coordinator.state.entry(id: steamID)?.status, .completed)
        XCTAssertEqual(coordinator.state.entry(id: epicID)?.status, .completed)
        XCTAssertEqual(coordinator.state.entry(id: gogID)?.status, .completed)

        XCTAssertTrue(fm.fileExists(atPath: steamDest.appendingPathComponent("cs2.exe").path))
        XCTAssertTrue(fm.fileExists(atPath: epicDest.appendingPathComponent("Sugar/RocketLeague.exe").path))
        XCTAssertTrue(fm.fileExists(atPath: gogDest.appendingPathComponent("witcher3.exe").path))

        let executionOrder = await concurrency.order
        let maxConcurrentWorkers = await concurrency.maxLive
        XCTAssertEqual(executionOrder, [.steam, .epic, .gog])
        XCTAssertEqual(maxConcurrentWorkers, 1)
    }

    func testPartialInstallCleanerPreservesPreExistingAndCompletedInstalls() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("download-cleaner-safety-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Pre-existing directory without marker must never be removed.
        let preExistingGOG = root.appendingPathComponent("gog/999", isDirectory: true)
        try fm.createDirectory(at: preExistingGOG, withIntermediateDirectories: true)
        try Data("installed".utf8).write(to: preExistingGOG.appendingPathComponent("game.exe"))
        let ownedPreExisting = try DownloadPartialInstallCleaner.preparePartialDirectory(preExistingGOG, ownerKey: "gog:999")
        XCTAssertFalse(ownedPreExisting)
        XCTAssertFalse(DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(preExistingGOG, ownerKey: "gog:999"))
        XCTAssertTrue(fm.fileExists(atPath: preExistingGOG.appendingPathComponent("game.exe").path))

        // 2. Steam directory with completed manifest sentinel must never be removed even if marker existed.
        let steamCompleted = root.appendingPathComponent("steam/730", isDirectory: true)
        let manifest = steamCompleted.appendingPathComponent("appmanifest_730.acf")
        _ = try DownloadPartialInstallCleaner.preparePartialDirectory(steamCompleted, ownerKey: "steam:730")
        try Data("manifest".utf8).write(to: manifest)
        XCTAssertFalse(DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(
            steamCompleted,
            ownerKey: "steam:730",
            completedSentinel: manifest
        ))
        XCTAssertTrue(fm.fileExists(atPath: steamCompleted.path))

        // 3. Epic cleanup removes only the cancelled entry's owned staging dir and leaves another paused entry and unmarked siblings intact.
        let epicBase = root.appendingPathComponent("epic/games", isDirectory: true)
        let epicConfig = root.appendingPathComponent("epic/config", isDirectory: true)
        let epicTmp = epicConfig.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: epicBase, withIntermediateDirectories: true)
        try fm.createDirectory(at: epicTmp, withIntermediateDirectories: true)

        let entryAID = UUID()
        let entryBID = UUID()
        let stagingA = DownloadPartialInstallCleaner.epicStagingDirectory(baseDir: epicBase, appID: "AppA", entryID: entryAID)
        let stagingB = DownloadPartialInstallCleaner.epicStagingDirectory(baseDir: epicBase, appID: "AppB", entryID: entryBID)
        let ownerA = DownloadPartialInstallCleaner.epicOwnerKey(appID: "AppA", entryID: entryAID)
        let ownerB = DownloadPartialInstallCleaner.epicOwnerKey(appID: "AppB", entryID: entryBID)
        XCTAssertTrue(try DownloadPartialInstallCleaner.preparePartialDirectory(stagingA, ownerKey: ownerA))
        XCTAssertTrue(try DownloadPartialInstallCleaner.preparePartialDirectory(stagingB, ownerKey: ownerB))
        try Data("resumeA".utf8).write(to: epicTmp.appendingPathComponent("AppA.resume"))
        try Data("resumeB".utf8).write(to: epicTmp.appendingPathComponent("AppB.resume"))

        // Attempting to claim, clear, or clean stagingB with ownerA must fail and leave both stagingB and AppB.resume untouched.
        XCTAssertFalse(try DownloadPartialInstallCleaner.preparePartialDirectory(stagingB, ownerKey: ownerA))
        XCTAssertFalse(DownloadPartialInstallCleaner.markCompleted(stagingB, ownerKey: ownerA))
        XCTAssertTrue(fm.fileExists(atPath: stagingB.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path))
        XCTAssertFalse(DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(stagingB, ownerKey: ownerA))
        let unownedRemoved = DownloadPartialInstallCleaner.cleanupCancelledEpicInstall(
            appID: "AppB",
            ownerKey: ownerA,
            stagingDir: stagingB,
            configDir: epicConfig
        )
        XCTAssertTrue(unownedRemoved.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: stagingB.path))
        XCTAssertTrue(fm.fileExists(atPath: epicTmp.appendingPathComponent("AppB.resume").path))

        // Cancel AppA (no in-memory baseline needed; dedicated staging path is deterministic from entryID).
        let removed = DownloadPartialInstallCleaner.cleanupCancelledEpicInstall(
            appID: "AppA",
            ownerKey: ownerA,
            stagingDir: stagingA,
            configDir: epicConfig
        )
        XCTAssertEqual(removed.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: stagingA.path))
        XCTAssertFalse(fm.fileExists(atPath: epicTmp.appendingPathComponent("AppA.resume").path))
        XCTAssertTrue(fm.fileExists(atPath: stagingB.path), "Unrelated paused Epic partial install must remain intact")
        XCTAssertTrue(fm.fileExists(atPath: epicTmp.appendingPathComponent("AppB.resume").path))
    }

    @MainActor
    func testEpicStagingPreservesUnrelatedFileAndDirectoryAcrossPauseRelaunchAndCancel() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("epic-staging-isolation-\(UUID().uuidString)", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let epicGamesRoot = root.appendingPathComponent("epic/games", isDirectory: true)
        let epicConfigRoot = root.appendingPathComponent("epic/config", isDirectory: true)
        let epicTmpRoot = epicConfigRoot.appendingPathComponent("tmp", isDirectory: true)
        let preExistingEpic = epicGamesRoot.appendingPathComponent("PreExistingEpic", isDirectory: true)
        let queueFile = root.appendingPathComponent("download-queue.json")

        for dir in [binDir, epicGamesRoot, epicConfigRoot, epicTmpRoot, preExistingEpic] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("keep-existing".utf8).write(to: preExistingEpic.appendingPathComponent("existing.exe"))
        defer { try? fm.removeItem(at: root) }

        let transferScript = binDir.appendingPathComponent("epic-active-transfer.sh")
        let scriptBody = """
        #!/bin/sh
        STAGING_BASE="$1"
        RESUME_FILE="$2"
        mkdir -p "$STAGING_BASE/SugarInstall"
        printf 'epic-partial-bytes' > "$STAGING_BASE/SugarInstall/game.pak.part"
        mkdir -p "$(dirname "$RESUME_FILE")"
        printf 'resume-token' > "$RESUME_FILE"
        echo "[DLManager] INFO: = Progress: 33.0% (330.0/1000.0 MiB), Running for 00:00:10, ETA: 00:00:20"
        echo "ACTIVE_TRANSFER"
        exec /bin/sleep 30
        """
        try scriptBody.write(to: transferScript, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: transferScript.path)

        let ready = ReadySignal()
        let activePID = PIDBox()
        let coordinator1 = DownloadQueueCoordinator { entry, handle, emit in
            let stagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
                baseDir: epicGamesRoot,
                appID: entry.appID,
                entryID: entry.id
            )
            let ownerKey = DownloadPartialInstallCleaner.epicOwnerKey(
                appID: entry.appID,
                entryID: entry.id
            )
            _ = try DownloadPartialInstallCleaner.preparePartialDirectory(stagingDir, ownerKey: ownerKey)

            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 1.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )
            let resumePath = epicTmpRoot.appendingPathComponent("\(entry.appID).resume").path
            let result = try await owned.run(
                executableURL: transferScript,
                arguments: [stagingDir.path, resumePath]
            ) { line in
                if line.contains("ACTIVE_TRANSFER") {
                    if let pid = owned.processIdentifier {
                        activePID.set(pid)
                    }
                    Task { @MainActor in
                        emit(.progress(DownloadTelemetry(percent: 33, detail: "33.0%")))
                        await ready.signal()
                    }
                }
            }
            if handle.isStopRequested || result.wasStopped {
                throw CancellationError()
            }
            return DownloadWorkerOutcome()
        }

        let epicEntry = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .console)
        guard case .enqueued(let entryID) = coordinator1.enqueue(epicEntry) else {
            return XCTFail("Expected Epic entry to enqueue")
        }

        await ready.wait()
        await Task.yield()
        await Task.yield()

        let stagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
            baseDir: epicGamesRoot,
            appID: epicEntry.appID,
            entryID: entryID
        )
        let ownerKey = DownloadPartialInstallCleaner.epicOwnerKey(
            appID: epicEntry.appID,
            entryID: entryID
        )
        let resumeFile = epicTmpRoot.appendingPathComponent("Sugar.resume")
        XCTAssertTrue(fm.fileExists(atPath: stagingDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path))
        XCTAssertTrue(fm.fileExists(atPath: stagingDir.appendingPathComponent("SugarInstall/game.pak.part").path))
        XCTAssertTrue(fm.fileExists(atPath: resumeFile.path))

        // Create an unrelated file AND an unrelated directory in the shared games directory DURING active transfer.
        let unrelatedFile = epicGamesRoot.appendingPathComponent("user-notes.txt")
        let unrelatedDir = epicGamesRoot.appendingPathComponent("UserCreatedFolder", isDirectory: true)
        let unrelatedDirPayload = unrelatedDir.appendingPathComponent("important.dat")
        try Data("do-not-delete-file".utf8).write(to: unrelatedFile)
        try fm.createDirectory(at: unrelatedDir, withIntermediateDirectories: true)
        try Data("do-not-delete-dir".utf8).write(to: unrelatedDirPayload)

        // 1. Pause during transfer: unrelated file and directory must survive and must NOT be marked as owned.
        coordinator1.pause(id: entryID)
        XCTAssertEqual(coordinator1.state.entry(id: entryID)?.status, .stopping)
        await coordinator1.waitForActiveWorkerExit()

        if let pid = activePID.get() {
            XCTAssertNotEqual(kill(pid, 0), 0, "Owned Epic worker must have exited after pause")
        }
        XCTAssertEqual(coordinator1.state.entry(id: entryID)?.status, .paused)
        XCTAssertTrue(fm.fileExists(atPath: stagingDir.appendingPathComponent("SugarInstall/game.pak.part").path))
        XCTAssertTrue(fm.fileExists(atPath: resumeFile.path))
        XCTAssertTrue(fm.fileExists(atPath: unrelatedFile.path), "Unrelated file must survive pause")
        XCTAssertTrue(fm.fileExists(atPath: unrelatedDirPayload.path), "Unrelated directory must survive pause")
        XCTAssertFalse(
            fm.fileExists(atPath: unrelatedDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path),
            "Pausing must never mark an unrelated directory as owned"
        )

        // 2. Relaunch into a fresh coordinator backed by persisted queue state.
        let persistence = DownloadQueuePersistence(fileURL: queueFile)
        persistence.save(coordinator1.entriesForPersistence())
        let restored = persistence.load()
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored[0].id, entryID)
        XCTAssertEqual(restored[0].status, .paused)

        let coordinator2 = DownloadQueueCoordinator(initialEntries: restored) { _, _, _ in
            DownloadWorkerOutcome()
        }
        coordinator2.onWorkerCancelled = { entry in
            let entryStaging = DownloadPartialInstallCleaner.epicStagingDirectory(
                baseDir: epicGamesRoot,
                appID: entry.appID,
                entryID: entry.id
            )
            let entryOwner = DownloadPartialInstallCleaner.epicOwnerKey(
                appID: entry.appID,
                entryID: entry.id
            )
            _ = DownloadPartialInstallCleaner.cleanupCancelledEpicInstall(
                appID: entry.appID,
                ownerKey: entryOwner,
                stagingDir: entryStaging,
                configDir: epicConfigRoot
            )
        }

        XCTAssertTrue(fm.fileExists(atPath: unrelatedFile.path), "Unrelated file must survive relaunch")
        XCTAssertTrue(fm.fileExists(atPath: unrelatedDirPayload.path), "Unrelated directory must survive relaunch")

        // 3. Cancel after relaunch: only the dedicated staging directory and .resume file are removed;
        //    the unrelated file, unrelated directory, and pre-existing install must all survive intact.
        coordinator2.cancel(id: entryID)
        XCTAssertNil(coordinator2.state.entry(id: entryID))
        XCTAssertFalse(fm.fileExists(atPath: stagingDir.path), "Owned Epic staging dir must be removed on cancel")
        XCTAssertFalse(fm.fileExists(atPath: resumeFile.path), "Epic .resume file must be removed on cancel")
        XCTAssertEqual(try String(contentsOf: unrelatedFile, encoding: .utf8), "do-not-delete-file")
        XCTAssertEqual(try String(contentsOf: unrelatedDirPayload, encoding: .utf8), "do-not-delete-dir")
        XCTAssertTrue(fm.fileExists(atPath: preExistingEpic.appendingPathComponent("existing.exe").path))
        // Sanity check that ownerKey was non-empty and entry-scoped.
        XCTAssertTrue(ownerKey.contains(entryID.uuidString))
    }

    @MainActor
    func testEpicWorkerRefusesForeignStagingMarkerAndPreservesInstalledGameUpdates() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("epic-worker-ownership-\(UUID().uuidString)", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let epicGamesRoot = root.appendingPathComponent("epic/games", isDirectory: true)
        let epicConfigRoot = root.appendingPathComponent("epic/config", isDirectory: true)
        let launchLog = root.appendingPathComponent("legendary-launches.log")

        for dir in [binDir, epicGamesRoot, epicConfigRoot] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }

        let mockLegendary = binDir.appendingPathComponent("mock-legendary.sh")
        let scriptBody = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "$TEST_LAUNCH_LOG"
        BASE_PATH=""
        PREV=""
        for arg in "$@"; do
            if [ "$PREV" = "--base-path" ]; then
                BASE_PATH="$arg"
            fi
            PREV="$arg"
        done
        if [ -n "$TEST_SWAP_FOREIGN_MARKER" ] && [ -n "$BASE_PATH" ]; then
            printf '%s\\n' "$TEST_SWAP_FOREIGN_MARKER" > "$BASE_PATH/.arcane-download-partial"
        fi
        echo "[DLManager] INFO: = Progress: 100.0% (100.0/100.0 MiB), Running for 00:00:01, ETA: 00:00:00"
        exit 0
        """
        try scriptBody.write(to: mockLegendary, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockLegendary.path)

        let baseEnv: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "TEST_LAUNCH_LOG": launchLog.path,
        ]

        // MARK: 1. Foreign marker in fresh Epic staging dir -> zero launches, safe failure, unchanged marker & contents
        let foreignEntry = DownloadQueueEntry(
            storefront: .epic,
            appID: "Sugar",
            title: "Rocket League",
            origin: .console
        )
        let foreignStagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
            baseDir: epicGamesRoot,
            appID: foreignEntry.appID,
            entryID: foreignEntry.id
        )
        let foreignMarkerURL = foreignStagingDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName)
        let foreignPayloadURL = foreignStagingDir.appendingPathComponent("foreign-payload.dat")
        let foreignMarkerText = "epic:OtherApp:foreign-owner-id\n"
        try fm.createDirectory(at: foreignStagingDir, withIntermediateDirectories: true)
        try Data(foreignMarkerText.utf8).write(to: foreignMarkerURL)
        try Data("keep-foreign-contents".utf8).write(to: foreignPayloadURL)

        var recordedFailures: [(UUID, Error)] = []
        let coordinator = DownloadQueueCoordinator { entry, handle, _ in
            try await EpicDownloadWorker.run(
                entry: entry,
                binaryURL: mockLegendary,
                gamesDir: epicGamesRoot,
                configDir: epicConfigRoot,
                handle: handle,
                baseEnvironment: baseEnv
            )
        }
        coordinator.onWorkerFailed = { entry, error, _ in
            recordedFailures.append((entry.id, error))
        }

        guard case .enqueued(let foreignID) = coordinator.enqueue(foreignEntry) else {
            return XCTFail("Expected foreign-marker Epic entry to enqueue")
        }
        await coordinator.waitForActiveWorkerExit()

        XCTAssertEqual(coordinator.state.entry(id: foreignID)?.status, .failed)
        XCTAssertEqual(recordedFailures.count, 1)
        XCTAssertEqual(recordedFailures.first?.0, foreignID)
        XCTAssertEqual(
            recordedFailures.first?.1 as? EpicDownloadWorkerError,
            .stagingOwnershipRefused(foreignStagingDir)
        )
        XCTAssertFalse(
            fm.fileExists(atPath: launchLog.path),
            "Refused Epic worker must perform zero process launches"
        )
        XCTAssertEqual(
            try String(contentsOf: foreignMarkerURL, encoding: .utf8),
            foreignMarkerText,
            "Foreign owner marker must remain unchanged after refusal"
        )
        XCTAssertEqual(
            try String(contentsOf: foreignPayloadURL, encoding: .utf8),
            "keep-foreign-contents",
            "Foreign staging directory contents must remain unchanged after refusal"
        )

        // Direct completion and cancel cleanup with our own ownerKey must also leave the foreign marker & contents intact.
        let ourOwnerKey = DownloadPartialInstallCleaner.epicOwnerKey(appID: foreignEntry.appID, entryID: foreignEntry.id)
        XCTAssertFalse(DownloadPartialInstallCleaner.markCompleted(foreignStagingDir, ownerKey: ourOwnerKey))
        XCTAssertEqual(try String(contentsOf: foreignMarkerURL, encoding: .utf8), foreignMarkerText)
        let cancelRemoved = DownloadPartialInstallCleaner.cleanupCancelledEpicInstall(
            appID: foreignEntry.appID,
            ownerKey: ourOwnerKey,
            stagingDir: foreignStagingDir,
            configDir: epicConfigRoot
        )
        XCTAssertTrue(cancelRemoved.isEmpty)
        XCTAssertEqual(try String(contentsOf: foreignMarkerURL, encoding: .utf8), foreignMarkerText)
        XCTAssertEqual(try String(contentsOf: foreignPayloadURL, encoding: .utf8), "keep-foreign-contents")

        // MARK: 2. Existing installed-game update keeps working against gamesDir directly
        let installedJSON = epicConfigRoot.appendingPathComponent("installed.json")
        try Data("{\"InstalledApp\": {\"install_path\": \"\(epicGamesRoot.path)/InstalledApp\"}}".utf8).write(to: installedJSON)

        let updateEntry = DownloadQueueEntry(
            storefront: .epic,
            appID: "InstalledApp",
            title: "Installed Game",
            origin: .console
        )
        guard case .enqueued(let updateID) = coordinator.enqueue(updateEntry) else {
            return XCTFail("Expected installed Epic update entry to enqueue")
        }
        await coordinator.waitForActiveWorkerExit()

        XCTAssertEqual(coordinator.state.entry(id: updateID)?.status, .completed)
        let updateLines = try String(contentsOf: launchLog, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertEqual(updateLines.count, 1, "Installed-game update should launch legendary once")
        XCTAssertTrue(
            updateLines[0].contains("--base-path \(epicGamesRoot.path)"),
            "Installed-game update must pass gamesDir directly as --base-path"
        )
        let updateStagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
            baseDir: epicGamesRoot,
            appID: updateEntry.appID,
            entryID: updateEntry.id
        )
        XCTAssertFalse(fm.fileExists(atPath: updateStagingDir.path))
        XCTAssertFalse(fm.fileExists(atPath: epicGamesRoot.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path))

        // MARK: 3. Fresh owned Epic install launches against stagingDir and clears only its matching marker on completion
        let freshEntry = DownloadQueueEntry(
            storefront: .epic,
            appID: "FreshApp",
            title: "Fresh Game",
            origin: .console
        )
        guard case .enqueued(let freshID) = coordinator.enqueue(freshEntry) else {
            return XCTFail("Expected fresh Epic entry to enqueue")
        }
        await coordinator.waitForActiveWorkerExit()

        let freshStagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
            baseDir: epicGamesRoot,
            appID: freshEntry.appID,
            entryID: freshEntry.id
        )
        XCTAssertEqual(coordinator.state.entry(id: freshID)?.status, .completed)
        let afterFreshLines = try String(contentsOf: launchLog, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        XCTAssertEqual(afterFreshLines.count, 2)
        XCTAssertTrue(afterFreshLines[1].contains("--base-path \(freshStagingDir.path)"))
        XCTAssertFalse(
            fm.fileExists(atPath: freshStagingDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path),
            "Matching partial marker must be removed after fresh Epic install completes"
        )

        // MARK: 4. Defense in depth: if marker no longer matches at completion, markCompleted must not delete it
        let swappedMarker = "epic:SwappedOwner:foreign-at-completion"
        var swapEnv = baseEnv
        swapEnv["TEST_SWAP_FOREIGN_MARKER"] = swappedMarker
        let swapCoordinator = DownloadQueueCoordinator { entry, handle, _ in
            try await EpicDownloadWorker.run(
                entry: entry,
                binaryURL: mockLegendary,
                gamesDir: epicGamesRoot,
                configDir: epicConfigRoot,
                handle: handle,
                baseEnvironment: swapEnv
            )
        }
        let swapEntry = DownloadQueueEntry(
            storefront: .epic,
            appID: "SwappedApp",
            title: "Swapped Marker Game",
            origin: .console
        )
        guard case .enqueued(let swapID) = swapCoordinator.enqueue(swapEntry) else {
            return XCTFail("Expected swap-marker Epic entry to enqueue")
        }
        await swapCoordinator.waitForActiveWorkerExit()

        let swapStagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
            baseDir: epicGamesRoot,
            appID: swapEntry.appID,
            entryID: swapEntry.id
        )
        let swapMarkerURL = swapStagingDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName)
        XCTAssertEqual(swapCoordinator.state.entry(id: swapID)?.status, .completed)
        XCTAssertEqual(
            try String(contentsOf: swapMarkerURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
            swappedMarker,
            "Completion must not remove a marker that no longer matches the worker's ownerKey"
        )
    }

    @MainActor
    func testDisposableDevQueueTraceSteamGOGEpicCancelRelaunchResumeAndCleanup() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("dev-queue-trace-\(UUID().uuidString)", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let steamRoot = root.appendingPathComponent("steam", isDirectory: true)
        let gogRoot = root.appendingPathComponent("gog", isDirectory: true)
        let epicGamesRoot = root.appendingPathComponent("epic/games", isDirectory: true)
        let epicConfigRoot = root.appendingPathComponent("epic/config", isDirectory: true)
        let epicTmpRoot = epicConfigRoot.appendingPathComponent("tmp", isDirectory: true)
        let preExistingEpic = epicGamesRoot.appendingPathComponent("PreExistingEpic", isDirectory: true)
        let queueFile = root.appendingPathComponent("download-queue.json")

        for dir in [binDir, steamRoot, gogRoot, epicGamesRoot, epicConfigRoot, epicTmpRoot, preExistingEpic] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("keep".utf8).write(to: preExistingEpic.appendingPathComponent("existing.exe"))
        defer { try? fm.removeItem(at: root) }

        func writeExecutable(_ name: String, body: String) throws -> URL {
            let url = binDir.appendingPathComponent(name)
            try body.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }

        // Active-transfer script that writes a partial chunk, signals ACTIVE_TRANSFER, and stays alive until stopped.
        let activeTransferScript = try writeExecutable("active-transfer.sh", body: """
        #!/bin/sh
        DEST="$1"
        PARTIAL_FILE="$2"
        RESUME_FILE="$3"
        PROGRESS_LINE="$4"
        mkdir -p "$DEST"
        printf 'partial-bytes' > "$DEST/$PARTIAL_FILE"
        if [ -n "$RESUME_FILE" ]; then
            mkdir -p "$(dirname "$RESUME_FILE")"
            printf 'resume-state' > "$RESUME_FILE"
        fi
        echo "$PROGRESS_LINE"
        echo "ACTIVE_TRANSFER"
        exec /bin/sleep 30
        """)

        // Resuming/completing script that asserts pre-existing partial file when required, then writes final exe.
        let completeTransferScript = try writeExecutable("complete-transfer.sh", body: """
        #!/bin/sh
        DEST="$1"
        REQUIRE_PARTIAL="$2"
        FINAL_EXE="$3"
        MANIFEST_FILE="$4"
        PROGRESS_LINE="$5"
        mkdir -p "$DEST"
        if [ -n "$REQUIRE_PARTIAL" ] && [ ! -f "$DEST/$REQUIRE_PARTIAL" ]; then
            echo "MISSING_PARTIAL"
            exit 2
        fi
        echo "$PROGRESS_LINE"
        printf 'final-binary' > "$DEST/$FINAL_EXE"
        if [ -n "$MANIFEST_FILE" ]; then
            printf 'manifest-complete' > "$DEST/$MANIFEST_FILE"
        fi
        """)

        // MARK: Phase 1 — Cancel during active transfer (Steam, GOG, Epic)
        let cancelConcurrency = ConcurrencyRecorder()
        let activeReady = StoreReadySignals()
        let activePIDs = StorePIDMap()

        let cancelCoordinator = DownloadQueueCoordinator { entry, handle, emit in
            await cancelConcurrency.enter(entry.storefront)
            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 1.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )

            let dest: URL
            let partialName: String
            let resumePath: String
            let progressLine: String
            switch entry.storefront {
            case .steam:
                dest = steamRoot.appendingPathComponent(entry.appID, isDirectory: true)
                _ = try DownloadPartialInstallCleaner.preparePartialDirectory(dest, ownerKey: entry.deduplicationKey)
                partialName = "depot.part"
                resumePath = ""
                progressLine = " 35.00% game/cs2.exe"
            case .gog:
                dest = gogRoot.appendingPathComponent(entry.appID, isDirectory: true)
                _ = try DownloadPartialInstallCleaner.preparePartialDirectory(dest, ownerKey: entry.deduplicationKey)
                partialName = "gog.part"
                resumePath = ""
                progressLine = "Downloaded: 42.0% (0.84/2.00 GB) 20.0 MB/s ETA: 00:00:58"
            case .epic:
                let stagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
                    baseDir: epicGamesRoot,
                    appID: entry.appID,
                    entryID: entry.id
                )
                let ownerKey = DownloadPartialInstallCleaner.epicOwnerKey(appID: entry.appID, entryID: entry.id)
                _ = try DownloadPartialInstallCleaner.preparePartialDirectory(stagingDir, ownerKey: ownerKey)
                dest = stagingDir.appendingPathComponent("SugarInstall", isDirectory: true)
                partialName = "epic.part"
                resumePath = epicTmpRoot.appendingPathComponent("\(entry.appID).resume").path
                progressLine = "[DLManager] INFO: = Progress: 28.0% (280.0/1000.0 MiB), Running for 00:00:10, ETA: 00:00:25"
            }

            do {
                let result = try await owned.run(
                    executableURL: activeTransferScript,
                    arguments: [dest.path, partialName, resumePath, progressLine]
                ) { line in
                    if line.contains("ACTIVE_TRANSFER") {
                        if let pid = owned.processIdentifier {
                            activePIDs.set(pid, for: entry.storefront)
                        }
                        Task { await activeReady.signal(entry.storefront) }
                    } else if !line.isEmpty {
                        Task { @MainActor in
                            emit(.progress(DownloadTelemetry(percent: 35, detail: line)))
                        }
                    }
                }
                await cancelConcurrency.leave()
                if handle.isStopRequested || result.wasStopped { throw CancellationError() }
                return DownloadWorkerOutcome()
            } catch {
                await cancelConcurrency.leave()
                throw error
            }
        }

        cancelCoordinator.onWorkerCancelled = { entry in
            switch entry.storefront {
            case .steam:
                let dest = steamRoot.appendingPathComponent(entry.appID, isDirectory: true)
                let manifest = dest.appendingPathComponent("appmanifest_\(entry.appID).acf")
                _ = DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(
                    dest,
                    ownerKey: entry.deduplicationKey,
                    completedSentinel: manifest
                )
            case .gog:
                let dest = gogRoot.appendingPathComponent(entry.appID, isDirectory: true)
                _ = DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(dest, ownerKey: entry.deduplicationKey)
            case .epic:
                let stagingDir = DownloadPartialInstallCleaner.epicStagingDirectory(
                    baseDir: epicGamesRoot,
                    appID: entry.appID,
                    entryID: entry.id
                )
                let ownerKey = DownloadPartialInstallCleaner.epicOwnerKey(appID: entry.appID, entryID: entry.id)
                _ = DownloadPartialInstallCleaner.cleanupCancelledEpicInstall(
                    appID: entry.appID,
                    ownerKey: ownerKey,
                    stagingDir: stagingDir,
                    configDir: epicConfigRoot
                )
            }
        }

        let cancelSteam = DownloadQueueEntry(storefront: .steam, appID: "730", title: "CS2", origin: .spotlight)
        let cancelGOG = DownloadQueueEntry(storefront: .gog, appID: "1207658924", title: "Witcher 3", origin: .console)
        let cancelEpic = DownloadQueueEntry(storefront: .epic, appID: "Sugar", title: "Rocket League", origin: .console)

        guard case .enqueued(let cancelSteamID) = cancelCoordinator.enqueue(cancelSteam),
              case .enqueued(let cancelGOGID) = cancelCoordinator.enqueue(cancelGOG),
              case .enqueued(let cancelEpicID) = cancelCoordinator.enqueue(cancelEpic) else {
            return XCTFail("Expected all three cancel-phase entries to enqueue")
        }

        let cancelEpicStaging = DownloadPartialInstallCleaner.epicStagingDirectory(
            baseDir: epicGamesRoot,
            appID: cancelEpic.appID,
            entryID: cancelEpicID
        )
        let cancelCases: [(DownloadStorefront, UUID, URL, URL?)] = [
            (.steam, cancelSteamID, steamRoot.appendingPathComponent("730", isDirectory: true), nil),
            (.gog, cancelGOGID, gogRoot.appendingPathComponent("1207658924", isDirectory: true), nil),
            (.epic, cancelEpicID, cancelEpicStaging, epicTmpRoot.appendingPathComponent("Sugar.resume")),
        ]

        for (storefront, entryID, partialDir, resumeFile) in cancelCases {
            await activeReady.wait(storefront)
            XCTAssertTrue(fm.fileExists(atPath: partialDir.path), "\(storefront.rawValue) partial dir should exist during transfer")
            let pid = activePIDs.get(for: storefront)
            XCTAssertNotNil(pid)
            if let pid {
                XCTAssertEqual(kill(pid, 0), 0, "\(storefront.rawValue) owned process should be alive before cancel")
            }

            cancelCoordinator.cancel(id: entryID)
            XCTAssertEqual(cancelCoordinator.state.entry(id: entryID)?.status, .stopping)
            XCTAssertTrue(cancelCoordinator.state.hasActiveDownload)
            await cancelCoordinator.waitForActiveWorkerExit()

            if let pid {
                XCTAssertNotEqual(kill(pid, 0), 0, "\(storefront.rawValue) owned process must have exited after cancel")
            }
            XCTAssertNil(cancelCoordinator.state.entry(id: entryID), "\(storefront.rawValue) cancelled entry must be removed")
            XCTAssertFalse(fm.fileExists(atPath: partialDir.path), "\(storefront.rawValue) partial install must be cleaned up on cancel")
            if let resumeFile {
                XCTAssertFalse(fm.fileExists(atPath: resumeFile.path), "Epic .resume file must be cleaned up on cancel")
            }
            print("[DevQueueTrace] phase=cancel storefront=\(storefront.rawValue) pid=\(pid ?? -1) exited=true partialRemoved=true")
        }

        let cancelMaxLive = await cancelConcurrency.maxLive
        let cancelOrder = await cancelConcurrency.order
        XCTAssertEqual(cancelMaxLive, 1, "No duplicate worker allowed during cancel sequence")
        XCTAssertEqual(cancelOrder, [.steam, .gog, .epic])
        XCTAssertTrue(fm.fileExists(atPath: preExistingEpic.appendingPathComponent("existing.exe").path), "Pre-existing install must remain intact")

        // MARK: Phase 2 — Restart / resume after relaunch (Steam, GOG, Epic)
        let persistence = DownloadQueuePersistence(fileURL: queueFile)
        let relaunchReady = StoreReadySignals()
        let relaunchPIDs = StorePIDMap()
        let relaunchSteamDir = steamRoot.appendingPathComponent("570", isDirectory: true)
        let relaunchGOGDir = gogRoot.appendingPathComponent("1446213994", isDirectory: true)
        let relaunchEpicDir = epicGamesRoot.appendingPathComponent("CatnipInstall", isDirectory: true)

        let session1Concurrency = ConcurrencyRecorder()
        let coordinator1 = DownloadQueueCoordinator { entry, handle, emit in
            await session1Concurrency.enter(entry.storefront)
            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 1.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )
            _ = try DownloadPartialInstallCleaner.preparePartialDirectory(relaunchSteamDir, ownerKey: entry.deduplicationKey)
            do {
                let result = try await owned.run(
                    executableURL: activeTransferScript,
                    arguments: [relaunchSteamDir.path, "steam-resume.part", "", " 40.00% game/dota2.exe"]
                ) { line in
                    if line.contains("ACTIVE_TRANSFER") {
                        if let pid = owned.processIdentifier {
                            relaunchPIDs.set(pid, for: entry.storefront)
                        }
                        Task { @MainActor in
                            emit(.progress(DownloadTelemetry(percent: 40, detail: "40.00% game/dota2.exe")))
                            await relaunchReady.signal(entry.storefront)
                        }
                    }
                }
                await session1Concurrency.leave()
                if handle.isStopRequested || result.wasStopped { throw CancellationError() }
                return DownloadWorkerOutcome()
            } catch {
                await session1Concurrency.leave()
                throw error
            }
        }

        let steamEntry = DownloadQueueEntry(storefront: .steam, appID: "570", title: "Dota 2", origin: .spotlight)
        let gogEntry = DownloadQueueEntry(storefront: .gog, appID: "1446213994", title: "Cyberpunk", origin: .console)
        let epicEntry = DownloadQueueEntry(storefront: .epic, appID: "Catnip", title: "Hades", origin: .console)

        guard case .enqueued(let steamID) = coordinator1.enqueue(steamEntry),
              case .enqueued(let gogID) = coordinator1.enqueue(gogEntry),
              case .enqueued(let epicID) = coordinator1.enqueue(epicEntry) else {
            return XCTFail("Expected all three relaunch-phase entries to enqueue")
        }

        await relaunchReady.wait(.steam)
        // Allow MainActor progress event (40%) to apply before simulating app quit.
        await Task.yield()
        await Task.yield()
        let quitSteamPID = relaunchPIDs.get(for: .steam)
        XCTAssertNotNil(quitSteamPID)
        XCTAssertTrue(fm.fileExists(atPath: relaunchSteamDir.appendingPathComponent("steam-resume.part").path))

        // Simulate Dev app quit during active transfer.
        persistence.save(coordinator1.entriesForPersistence())
        coordinator1.terminateForAppExit(gracePeriod: 2.0)
        await coordinator1.waitForActiveWorkerExit()

        if let quitSteamPID {
            XCTAssertNotEqual(kill(quitSteamPID, 0), 0, "Active worker must exit cleanly on app quit")
        }
        XCTAssertTrue(
            fm.fileExists(atPath: relaunchSteamDir.appendingPathComponent("steam-resume.part").path),
            "Partial install files must be preserved across app exit for resume"
        )
        let session1Order = await session1Concurrency.order
        let session1MaxLive = await session1Concurrency.maxLive
        XCTAssertEqual(session1Order, [.steam], "App exit must not pump subsequent queued downloads")
        XCTAssertEqual(session1MaxLive, 1)
        print("[DevQueueTrace] phase=app-exit storefront=steam pid=\(quitSteamPID ?? -1) exited=true partialPreserved=true")

        // Simulate Dev app relaunch into a brand-new coordinator backed by the persisted queue file.
        let restored = persistence.load()
        XCTAssertEqual(restored.count, 3)
        XCTAssertEqual(restored[0].id, steamID)
        XCTAssertEqual(restored[0].status, .paused)
        XCTAssertEqual(restored[0].telemetry.percent, 40)
        XCTAssertEqual(restored[1].id, gogID)
        XCTAssertEqual(restored[1].status, .queued)
        XCTAssertEqual(restored[2].id, epicID)
        XCTAssertEqual(restored[2].status, .queued)

        let session2Concurrency = ConcurrencyRecorder()
        let coordinator2 = DownloadQueueCoordinator(initialEntries: restored) { entry, handle, emit in
            await session2Concurrency.enter(entry.storefront)
            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 1.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )

            let dest: URL
            let requirePartial: String
            let finalExe: String
            let manifestName: String
            let progressLine: String
            switch entry.storefront {
            case .steam:
                dest = relaunchSteamDir
                _ = try DownloadPartialInstallCleaner.preparePartialDirectory(dest, ownerKey: entry.deduplicationKey)
                requirePartial = "steam-resume.part"
                finalExe = "dota2.exe"
                manifestName = "appmanifest_570.acf"
                progressLine = "100.00% game/dota2.exe"
            case .gog:
                dest = relaunchGOGDir
                _ = try DownloadPartialInstallCleaner.preparePartialDirectory(dest, ownerKey: entry.deduplicationKey)
                requirePartial = ""
                finalExe = "cyberpunk.exe"
                manifestName = ""
                progressLine = "Downloaded: 100.0% (2.00/2.00 GB) 25.0 MB/s ETA: 00:00:00"
            case .epic:
                dest = relaunchEpicDir
                _ = try DownloadPartialInstallCleaner.preparePartialDirectory(dest, ownerKey: entry.deduplicationKey)
                requirePartial = ""
                finalExe = "hades.exe"
                manifestName = ""
                progressLine = "[DLManager] INFO: = Progress: 100.0% (1000.0/1000.0 MiB), Running for 00:00:20, ETA: 00:00:00"
            }

            do {
                let result = try await owned.run(
                    executableURL: completeTransferScript,
                    arguments: [dest.path, requirePartial, finalExe, manifestName, progressLine]
                ) { line in
                    if !line.isEmpty {
                        Task { @MainActor in
                            emit(.progress(DownloadTelemetry(percent: 100, detail: line)))
                        }
                    }
                }
                await session2Concurrency.leave()
                if handle.isStopRequested || result.wasStopped { throw CancellationError() }
                guard result.terminationStatus == 0 else {
                    throw NSError(domain: "DownloadQueueTests", code: Int(result.terminationStatus))
                }
                DownloadPartialInstallCleaner.markCompleted(dest, ownerKey: entry.deduplicationKey)
                return DownloadWorkerOutcome(executablePath: dest.appendingPathComponent(finalExe).path)
            } catch {
                await session2Concurrency.leave()
                throw error
            }
        }

        // Resume Steam after relaunch; GOG and Epic must follow automatically in FIFO order.
        coordinator2.resume(id: steamID)
        while coordinator2.state.hasActiveDownload || !coordinator2.state.queuedEntries.isEmpty {
            await coordinator2.waitForActiveWorkerExit()
        }

        XCTAssertEqual(coordinator2.state.entry(id: steamID)?.status, .completed)
        XCTAssertEqual(coordinator2.state.entry(id: gogID)?.status, .completed)
        XCTAssertEqual(coordinator2.state.entry(id: epicID)?.status, .completed)

        XCTAssertTrue(fm.fileExists(atPath: relaunchSteamDir.appendingPathComponent("dota2.exe").path))
        XCTAssertTrue(fm.fileExists(atPath: relaunchGOGDir.appendingPathComponent("cyberpunk.exe").path))
        XCTAssertTrue(fm.fileExists(atPath: relaunchEpicDir.appendingPathComponent("hades.exe").path))

        // Partial markers must be cleared upon completion.
        XCTAssertFalse(fm.fileExists(atPath: relaunchSteamDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path))
        XCTAssertFalse(fm.fileExists(atPath: relaunchGOGDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path))
        XCTAssertFalse(fm.fileExists(atPath: relaunchEpicDir.appendingPathComponent(DownloadPartialInstallCleaner.partialMarkerName).path))

        let session2Order = await session2Concurrency.order
        let session2MaxLive = await session2Concurrency.maxLive
        XCTAssertEqual(session2Order, [.steam, .gog, .epic])
        XCTAssertEqual(session2MaxLive, 1, "No duplicate worker allowed after relaunch resume")
        print("[DevQueueTrace] phase=relaunch-resume order=steam,gog,epic maxLiveWorkers=\(session2MaxLive) orphanedPartials=0")
    }
}

// MARK: - Deterministic Test Helpers

private actor DeterministicWorkerGate {
    private(set) var liveWorkers = 0
    private(set) var maxLiveWorkers = 0
    private(set) var launchCount = 0
    private(set) var startedIDs: [UUID] = []

    private let stopCounter = StopSignalCounter()
    private var launchWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var releaseContinuations: [Int: CheckedContinuation<Result<DownloadWorkerOutcome, Error>, Never>] = [:]
    private var pendingReleases: [Int: Result<DownloadWorkerOutcome, Error>] = [:]
    private var emitters: [Int: @MainActor (DownloadWorkerEvent) -> Void] = [:]

    func stopSignalCount(for id: UUID) -> Int {
        stopCounter.count(for: id)
    }

    func waitUntilLaunchCount(_ target: Int) async {
        if launchCount >= target { return }
        await withCheckedContinuation { continuation in
            launchWaiters.append((target: target, continuation: continuation))
        }
    }

    func emitOnLaunch(_ launch: Int, _ event: DownloadWorkerEvent) async {
        guard let emit = emitters[launch] else { return }
        await MainActor.run {
            emit(event)
        }
    }

    func releaseLaunch(_ launch: Int, result: Result<DownloadWorkerOutcome, Error>) {
        if let continuation = releaseContinuations.removeValue(forKey: launch) {
            continuation.resume(returning: result)
        } else {
            pendingReleases[launch] = result
        }
    }

    func runWorker(
        entry: DownloadQueueEntry,
        handle: DownloadWorkerHandle,
        emit: @escaping @MainActor (DownloadWorkerEvent) -> Void
    ) async throws -> DownloadWorkerOutcome {
        liveWorkers += 1
        if liveWorkers > maxLiveWorkers { maxLiveWorkers = liveWorkers }
        launchCount += 1
        let myLaunch = launchCount
        startedIDs.append(entry.id)
        emitters[myLaunch] = emit

        let counter = stopCounter
        let entryID = entry.id
        handle.registerStop {
            counter.increment(for: entryID)
        }

        let ready = launchWaiters.filter { myLaunch >= $0.target }
        launchWaiters.removeAll { myLaunch >= $0.target }
        ready.forEach { $0.continuation.resume() }

        let result: Result<DownloadWorkerOutcome, Error>
        if let queued = pendingReleases.removeValue(forKey: myLaunch) {
            result = queued
        } else {
            result = await withCheckedContinuation { continuation in
                releaseContinuations[myLaunch] = continuation
            }
        }

        liveWorkers -= 1
        return try result.get()
    }
}

private final class StopSignalCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [UUID: Int] = [:]

    func increment(for id: UUID) {
        lock.lock()
        counts[id, default: 0] += 1
        lock.unlock()
    }

    func count(for id: UUID) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[id] ?? 0
    }
}

private actor ReadySignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        guard !signaled else { return }
        signaled = true
        let list = waiters
        waiters.removeAll()
        list.forEach { $0.resume() }
    }

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private final class PIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?

    func set(_ pid: Int32) {
        lock.lock()
        value = pid
        lock.unlock()
    }

    func get() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private actor ConcurrencyRecorder {
    private var live = 0
    private(set) var maxLive = 0
    private(set) var order: [DownloadStorefront] = []

    func enter(_ storefront: DownloadStorefront) {
        live += 1
        if live > maxLive { maxLive = live }
        order.append(storefront)
    }

    func leave() {
        live -= 1
    }
}

private actor StoreReadySignals {
    private var signaled: Set<DownloadStorefront> = []
    private var waiters: [DownloadStorefront: [CheckedContinuation<Void, Never>]] = [:]

    func signal(_ storefront: DownloadStorefront) {
        signaled.insert(storefront)
        if let list = waiters.removeValue(forKey: storefront) {
            list.forEach { $0.resume() }
        }
    }

    func wait(_ storefront: DownloadStorefront) async {
        if signaled.contains(storefront) { return }
        await withCheckedContinuation { continuation in
            waiters[storefront, default: []].append(continuation)
        }
    }
}

private final class StorePIDMap: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: [DownloadStorefront: Int32] = [:]

    func set(_ pid: Int32, for storefront: DownloadStorefront) {
        lock.lock()
        pids[storefront] = pid
        lock.unlock()
    }

    func get(for storefront: DownloadStorefront) -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return pids[storefront]
    }
}
