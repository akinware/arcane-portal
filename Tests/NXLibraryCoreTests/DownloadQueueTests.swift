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
