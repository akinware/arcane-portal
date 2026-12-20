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

    func testMissingDirectoriesDegradeGracefully() {
        let missingProfile = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        let missingSteam = tempRoot.appendingPathComponent("also-missing", isDirectory: true)

        let snapshot = GamePortLogReader.loadSnapshot(
            profileLogsDirectory: missingProfile,
            steamLogsDirectory: missingSteam
        )

        XCTAssertTrue(snapshot.files.isEmpty)
        XCTAssertNil(snapshot.latestFile())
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
