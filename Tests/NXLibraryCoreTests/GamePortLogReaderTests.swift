import Foundation
import XCTest
@testable import NXLibraryCore

final class GamePortLogReaderTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GamePortLogReaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testDiscoverFilesIncludesKnownAndOptionalLogsAndIgnoresNonLogs() throws {
        let profileLogs = tempRoot.appendingPathComponent("profile-logs", isDirectory: true)
        let steamLogs = tempRoot.appendingPathComponent("steam-logs", isDirectory: true)
        try FileManager.default.createDirectory(at: profileLogs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: steamLogs, withIntermediateDirectories: true)

        let bridge = profileLogs.appendingPathComponent("bridge-game.log")
        let extraWine = profileLogs.appendingPathComponent("wine-dxmt.log")
        let ignoredPng = profileLogs.appendingPathComponent("capture.png")
        let cef = steamLogs.appendingPathComponent("cef_log.txt")
        let bootstrap = steamLogs.appendingPathComponent("bootstrap_log.txt")

        try "bridge line\n".write(to: bridge, atomically: true, encoding: .utf8)
        try "wine line\n".write(to: extraWine, atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: ignoredPng)
        try "cef line\n".write(to: cef, atomically: true, encoding: .utf8)
        try "bootstrap line\n".write(to: bootstrap, atomically: true, encoding: .utf8)

        let files = GamePortLogReader.discoverFiles(
            profileLogsDirectory: profileLogs,
            steamLogsDirectory: steamLogs
        )
        let names = Set(files.map(\.name))

        XCTAssertEqual(names, ["bridge-game.log", "wine-dxmt.log", "cef_log.txt", "bootstrap_log.txt"])
        XCTAssertEqual(files.first(where: { $0.name == "bridge-game.log" })?.kind, .bridge)
        XCTAssertEqual(files.first(where: { $0.name == "wine-dxmt.log" })?.kind, .bridge)
        XCTAssertEqual(files.first(where: { $0.name == "cef_log.txt" })?.kind, .steam)
        XCTAssertEqual(files.first(where: { $0.name == "bootstrap_log.txt" })?.kind, .steam)
    }

    func testDiscoverInventoryCapsManyFilesAndReportsOmittedCount() throws {
        let profileLogs = tempRoot.appendingPathComponent("many-profile-logs", isDirectory: true)
        try FileManager.default.createDirectory(at: profileLogs, withIntermediateDirectories: true)

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        for idx in 0..<32 {
            let fileURL = profileLogs.appendingPathComponent(String(format: "game-%02d.log", idx))
            try "entry \(idx)\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: baseDate.addingTimeInterval(Double(idx))],
                ofItemAtPath: fileURL.path
            )
        }

        let budget = GamePortLogBudget(maxFiles: 12)
        let inventory = GamePortLogReader.discoverInventory(
            profileLogsDirectory: profileLogs,
            steamLogsDirectory: nil,
            budget: budget
        )

        XCTAssertEqual(inventory.totalDiscoveredCount, 32)
        XCTAssertEqual(inventory.files.count, 12)
        XCTAssertEqual(inventory.omittedFileCount, 20)
        XCTAssertEqual(inventory.files.first?.name, "game-31.log")
        XCTAssertEqual(inventory.files.last?.name, "game-20.log")
    }

    func testMissingDirectoriesDegradeGracefully() {
        let missingProfile = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        let missingSteam = tempRoot.appendingPathComponent("also-missing", isDirectory: true)

        let snapshot = GamePortLogReader.loadSelectedSnapshot(
            profileLogsDirectory: missingProfile,
            steamLogsDirectory: missingSteam
        )

        XCTAssertTrue(snapshot.files.isEmpty)
        XCTAssertNil(snapshot.latestFile())
        XCTAssertEqual(snapshot.totalBytesRead, 0)
        XCTAssertEqual(snapshot.totalLinesRead, 0)
        XCTAssertTrue(snapshot.lines(for: .latest).isEmpty)
        XCTAssertTrue(snapshot.lines(for: .bridge).isEmpty)
        XCTAssertTrue(snapshot.lines(for: .steam).isEmpty)
    }

    func testReadTailBoundsMultiMegabyteFileAndDropsLeadingPartialLine() throws {
        let largeLog = tempRoot.appendingPathComponent("bridge-game.log")
        var content = ""
        content.reserveCapacity(3 * 1024 * 1024)
        for idx in 1...40_000 {
            content += String(format: "line-%05d payload-0123456789abcdef0123456789abcdef0123456789abcdef\n", idx)
        }
        try content.write(to: largeLog, atomically: true, encoding: .utf8)

        let tail = GamePortLogReader.readTail(
            of: largeLog,
            maxBytes: GamePortLogReader.defaultMaxBytes,
            maxLines: GamePortLogReader.defaultMaxLines
        )

        XCTAssertTrue(tail.wasTruncated)
        XCTAssertLessThanOrEqual(tail.bytesRead, GamePortLogReader.defaultMaxBytes)
        XCTAssertLessThanOrEqual(tail.lines.count, GamePortLogReader.defaultMaxLines)
        XCTAssertGreaterThan(tail.totalBytes, UInt64(GamePortLogReader.defaultMaxBytes))
        XCTAssertEqual(tail.lines.last, "line-40000 payload-0123456789abcdef0123456789abcdef0123456789abcdef")
        XCTAssertTrue(tail.lines.first?.hasPrefix("line-") == true, "Expected leading partial line to be dropped")
    }

    func testLoadSnapshotEnforcesAggregateFileByteAndLineBudgetsAcross32Synthetic256KiBFiles() throws {
        let profileLogs = tempRoot.appendingPathComponent("profile-32", isDirectory: true)
        try FileManager.default.createDirectory(at: profileLogs, withIntermediateDirectories: true)

        let chunkLine = String(repeating: "a", count: 127) + "\n" // 128 bytes
        let payload256KiB = String(repeating: chunkLine, count: 2_048) // 262,144 bytes exactly
        XCTAssertEqual(payload256KiB.utf8.count, 256 * 1024)

        for idx in 0..<32 {
            let fileURL = profileLogs.appendingPathComponent(String(format: "log-%02d.log", idx))
            try payload256KiB.write(to: fileURL, atomically: true, encoding: .utf8)
        }

        let budget = GamePortLogBudget.default
        let snapshot = GamePortLogReader.loadSnapshot(
            profileLogsDirectory: profileLogs,
            steamLogsDirectory: nil,
            budget: budget
        )

        XCTAssertEqual(snapshot.totalDiscoveredFileCount, 32)
        XCTAssertLessThanOrEqual(snapshot.files.count, budget.maxFiles)
        XCTAssertLessThanOrEqual(snapshot.totalBytesRead, budget.maxTotalBytes)
        XCTAssertLessThanOrEqual(snapshot.totalLinesRead, budget.maxTotalLines)
        XCTAssertTrue(snapshot.wasBudgetCapped)
    }

    func testLoadSelectedSnapshotReadsOnlySelectedFileAndZeroBytesWhenIdleAcross32Files() throws {
        let profileLogs = tempRoot.appendingPathComponent("profile-selected-32", isDirectory: true)
        try FileManager.default.createDirectory(at: profileLogs, withIntermediateDirectories: true)

        let chunkLine = String(repeating: "b", count: 127) + "\n"
        let payload256KiB = String(repeating: chunkLine, count: 2_048)

        var targetURL: URL!
        for idx in 0..<32 {
            let fileURL = profileLogs.appendingPathComponent(String(format: "log-%02d.log", idx))
            try payload256KiB.write(to: fileURL, atomically: true, encoding: .utf8)
            if idx == 31 { targetURL = fileURL }
        }

        let budget = GamePortLogBudget.default
        let first = GamePortLogReader.loadSelectedSnapshot(
            profileLogsDirectory: profileLogs,
            steamLogsDirectory: nil,
            source: .bridge,
            selectedFileID: targetURL.standardizedFileURL.path,
            previousTail: nil,
            budget: budget
        )

        XCTAssertEqual(first.tailsByFileID.count, 1)
        XCTAssertLessThanOrEqual(first.totalBytesRead, budget.maxBytesPerFile)
        XCTAssertLessThanOrEqual(first.totalLinesRead, budget.maxLinesPerFile)
        XCTAssertEqual(first.selectedFileID, targetURL.standardizedFileURL.path)

        let previousTail = first.selectedTail(for: .bridge)
        XCTAssertNotNil(previousTail)

        // Idle refresh should read 0 bytes and report didChange == false.
        let idle = GamePortLogReader.loadSelectedSnapshot(
            profileLogsDirectory: profileLogs,
            steamLogsDirectory: nil,
            source: .bridge,
            selectedFileID: targetURL.standardizedFileURL.path,
            previousTail: previousTail,
            budget: budget
        )

        XCTAssertEqual(idle.tailsByFileID.count, 1)
        XCTAssertEqual(idle.totalBytesRead, 0)
        XCTAssertEqual(idle.selectedTail(for: .bridge)?.didChange, false)
        XCTAssertEqual(idle.selectedTail(for: .bridge)?.lines, previousTail?.lines)
    }

    func testIncrementalReadAppendsDeltaStitchesPartialLinesAndCapsRetention() throws {
        let logURL = tempRoot.appendingPathComponent("bridge-game.log")
        try "line-1\npart".write(to: logURL, atomically: true, encoding: .utf8)

        let initial = GamePortLogReader.readIncremental(
            of: logURL,
            previous: nil,
            maxBytes: 4_096,
            maxLines: 4
        )
        XCTAssertEqual(initial.lines, ["line-1", "part"])
        XCTAssertTrue(initial.didChange)
        XCTAssertFalse(initial.wasRotated)

        // Idle poll reads 0 bytes.
        let idle = GamePortLogReader.readIncremental(
            of: logURL,
            previous: initial,
            maxBytes: 4_096,
            maxLines: 4
        )
        XCTAssertEqual(idle.bytesRead, 0)
        XCTAssertFalse(idle.didChange)
        XCTAssertEqual(idle.lines, ["line-1", "part"])

        // Append completion of partial line plus two more lines.
        let appendText = "ial-2\nline-3\nline-4\n"
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appendText.utf8))
        try handle.close()

        let updated = GamePortLogReader.readIncremental(
            of: logURL,
            previous: idle,
            maxBytes: 4_096,
            maxLines: 4
        )
        XCTAssertEqual(updated.bytesRead, appendText.utf8.count)
        XCTAssertTrue(updated.didChange)
        XCTAssertFalse(updated.wasRotated)
        XCTAssertEqual(updated.lines, ["line-1", "partial-2", "line-3", "line-4"])

        // Append two more lines to exceed maxLines == 4 and verify retention cap.
        let overflowText = "line-5\nline-6\n"
        let handle2 = try FileHandle(forWritingTo: logURL)
        try handle2.seekToEnd()
        try handle2.write(contentsOf: Data(overflowText.utf8))
        try handle2.close()

        let capped = GamePortLogReader.readIncremental(
            of: logURL,
            previous: updated,
            maxBytes: 4_096,
            maxLines: 4
        )
        XCTAssertEqual(capped.bytesRead, overflowText.utf8.count)
        XCTAssertTrue(capped.wasTruncated)
        XCTAssertEqual(capped.lines, ["line-3", "line-4", "line-5", "line-6"])
    }

    func testIncrementalReadDetectsLogRotationByReplacementEvenWhenNewFileIsLarger() throws {
        let logURL = tempRoot.appendingPathComponent("bridge-game.log")
        let rotatedURL = tempRoot.appendingPathComponent("bridge-game.log.1")
        try "old-1\nold-2\n".write(to: logURL, atomically: true, encoding: .utf8)

        let before = GamePortLogReader.readIncremental(of: logURL, previous: nil)
        XCTAssertEqual(before.lines, ["old-1", "old-2"])

        // Simulate log rotation: move old file aside and create a brand-new larger file at the same path.
        try FileManager.default.moveItem(at: logURL, to: rotatedURL)
        try "new-generation-line-1\nnew-generation-line-2\nnew-generation-line-3\n".write(
            to: logURL,
            atomically: true,
            encoding: .utf8
        )

        let after = GamePortLogReader.readIncremental(of: logURL, previous: before)
        XCTAssertTrue(after.wasRotated)
        XCTAssertTrue(after.didChange)
        XCTAssertEqual(after.lines, [
            "new-generation-line-1",
            "new-generation-line-2",
            "new-generation-line-3",
        ])
    }

    func testIncrementalReadDetectsInPlaceTruncation() throws {
        let logURL = tempRoot.appendingPathComponent("bridge-game.log")
        try "first-run-line-1\nfirst-run-line-2\nfirst-run-line-3\n".write(
            to: logURL,
            atomically: true,
            encoding: .utf8
        )

        let before = GamePortLogReader.readIncremental(of: logURL, previous: nil)
        XCTAssertEqual(before.lines.count, 3)

        // Truncate the same file in-place to a smaller payload.
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("restarted\n".utf8))
        try handle.close()

        let after = GamePortLogReader.readIncremental(of: logURL, previous: before)
        XCTAssertTrue(after.wasRotated)
        XCTAssertTrue(after.didChange)
        XCTAssertEqual(after.lines, ["restarted"])
    }

    func testScrubbedCopyTextRedactsHomePathsAndSecrets() {
        let lines = [
            "Launching /Users/alice/Library/Application Support/GamePort/profiles/p1/bridge-game.log",
            "Authorization: Bearer supersecrettoken12345",
            "session_key = 0123456789abcdef0123456789abcdef",
        ]

        let scrubbed = GamePortLogReader.scrubbedCopyText(lines: lines, home: "/Users/alice")

        XCTAssertFalse(scrubbed.contains("/Users/alice"))
        XCTAssertTrue(scrubbed.contains("~/Library/Application Support/GamePort/profiles/p1/bridge-game.log"))
        XCTAssertFalse(scrubbed.contains("supersecrettoken12345"))
        XCTAssertFalse(scrubbed.contains("0123456789abcdef0123456789abcdef"))
        XCTAssertTrue(scrubbed.contains("<redacted>"))
    }
}
