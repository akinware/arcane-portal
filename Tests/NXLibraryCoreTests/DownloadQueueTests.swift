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
}
