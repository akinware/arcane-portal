import XCTest
@testable import NXLibraryCore

final class PlaySessionStoreLastPlayedTests: XCTestCase {
    private var now: Date!
    private var url: URL!

    override func setUp() {
        super.setUp()
        now = Date(timeIntervalSince1970: 10_000)
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NXLastPlayed-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        let totalsURL = url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-totals.json")
        try? FileManager.default.removeItem(at: totalsURL)
        super.tearDown()
    }

    private func makeStore() -> PlaySessionStore {
        PlaySessionStore(fileURL: url, now: { [unowned self] in self.now })
    }

    /// Reference O(sessions) linear scan used to verify parity with `PlaySessionStore.lastPlayed(for:)`.
    private func linearLastPlayed(in store: PlaySessionStore, for gameID: UUID) -> Date? {
        let sessionLatest = store.sessions
            .filter { $0.gameID == gameID }
            .map(\.startedAt)
            .max()
        let carriedLatest = store.carried[gameID]?.lastPlayed
        let externalLatest = store.external[gameID]?.lastPlayed
        return [sessionLatest, carriedLatest, externalLatest].compactMap { $0 }.max()
    }

    func testLastPlayedMatchesLinearScanAcrossSessionsCarriedAndExternal() {
        let store = makeStore()
        let gameA = UUID()
        let gameB = UUID()
        let gameC = UUID()
        let unplayed = UUID()

        // Generate more than maxSessions ended sessions so oldest sessions fold into `carried`.
        let totalSessions = PlaySessionStore.maxSessions + 25
        for index in 0..<totalSessions {
            let gameID = index.isMultiple(of: 2) ? gameA : gameB
            let revisionBeforeStart = store.historyRevision
            XCTAssertTrue(store.start(gameID: gameID, sourceID: "steam-\(index % 2)", bundleID: nil))
            XCTAssertEqual(store.historyRevision, revisionBeforeStart + 1)
            now = now.addingTimeInterval(30)
            let revisionBeforeEnd = store.historyRevision
            store.end(gameID: gameID)
            XCTAssertEqual(store.historyRevision, revisionBeforeEnd + 1)
            now = now.addingTimeInterval(15)
        }

        XCTAssertFalse(store.carried.isEmpty, "trimming must fold oldest sessions into carried")

        // Add external playtimes: one newer than sessions (gameA), one older (gameB), one external-only (gameC).
        let revisionBeforeExternal = store.historyRevision
        store.setExternal([
            gameA: ExternalPlaytime(duration: 1_200, lastPlayed: now.addingTimeInterval(500), since: now),
            gameB: ExternalPlaytime(duration: 600, lastPlayed: Date(timeIntervalSince1970: 5_000), since: now),
            gameC: ExternalPlaytime(duration: 900, lastPlayed: Date(timeIntervalSince1970: 12_345), since: now),
        ])
        XCTAssertEqual(store.historyRevision, revisionBeforeExternal + 1)

        // Setting the exact same external map is a no-op for historyRevision.
        store.setExternal(store.external)
        XCTAssertEqual(store.historyRevision, revisionBeforeExternal + 1)

        for gameID in [gameA, gameB, gameC, unplayed] {
            XCTAssertEqual(store.lastPlayed(for: gameID), linearLastPlayed(in: store, for: gameID))
        }

        // Reload from disk and verify parity is preserved after re-indexing on load.
        let reloaded = makeStore()
        reloaded.setExternal(store.external)
        for gameID in [gameA, gameB, gameC, unplayed] {
            XCTAssertEqual(reloaded.lastPlayed(for: gameID), linearLastPlayed(in: reloaded, for: gameID))
        }
    }

    func testLastPlayedFiveHundredGamesTwoHundredSessionsBenchmark() {
        let store = makeStore()
        let gameIDs = (0..<500).map { _ in UUID() }

        for index in 0..<PlaySessionStore.maxSessions {
            let gameID = gameIDs[index % gameIDs.count]
            XCTAssertTrue(store.start(gameID: gameID, sourceID: "steam-\(index)", bundleID: nil))
            now = now.addingTimeInterval(10)
            store.end(gameID: gameID)
            now = now.addingTimeInterval(5)
        }

        // Verify parity across all 500 games.
        for gameID in gameIDs {
            XCTAssertEqual(store.lastPlayed(for: gameID), linearLastPlayed(in: store, for: gameID))
        }

        // Measure sorting 500 games by lastPlayed (as LibraryQuery.sort(.recentlyPlayed) does).
        let start = CFAbsoluteTimeGetCurrent()
        var checksum: Double = 0
        for _ in 0..<20 {
            let sorted = gameIDs.sorted {
                (store.lastPlayed(for: $0) ?? .distantPast) > (store.lastPlayed(for: $1) ?? .distantPast)
            }
            checksum += sorted.first.flatMap { store.lastPlayed(for: $0)?.timeIntervalSince1970 } ?? 0
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertGreaterThan(checksum, 0)
        XCTAssertLessThan(elapsed, 2.0, "Indexed lastPlayed sorting for 500 games x 20 iterations should stay fast")
    }
}
