import XCTest
@testable import NXLibraryCore

final class CatalogProjectionCacheTests: XCTestCase {
    private struct StubHistory: PlayHistory {
        var dates: [UUID: Date] = [:]
        func lastPlayed(for id: UUID) -> Date? { dates[id] }
    }

    private func makeGames(count: Int) -> [CatalogGame] {
        (0..<count).map { index in
            var steam = SteamCatalogGame(appID: UInt32(1_000 + index), name: "Game \(String(format: "%03d", index))")
            steam.hasBeenRecognized = true
            steam.isFavorite = index.isMultiple(of: 5)
            steam.isHidden = index.isMultiple(of: 11)
            return CatalogGame(steam: steam)
        }
    }

    private var enabledSources: [CatalogSourceConfiguration] {
        [
            CatalogSourceConfiguration(integration: .steam, isEnabled: true, rootURL: URL(fileURLWithPath: "/tmp/Steam")),
        ]
    }

    func testCacheReusesVisibleProjectionAndFilteredQueryAcrossRepeatedReads() {
        let games = makeGames(count: 100)
        let cache = CatalogProjectionCache()
        let query = LibraryQuery(filter: .all)
        let history = StubHistory()

        // Reuse a single source snapshot: the initializer generates a different generation UUID each time.
        // Simulate 50 reads of the same snapshot (e.g. cursor moves or unrelated UI ticks).
        let sources = enabledSources
        var lastResult: [CatalogGame] = []
        for _ in 0..<50 {
            cache.update(games: games, sources: sources)
            lastResult = cache.filteredGames(query: query, history: history, historyRevision: 1)
        }

        XCTAssertEqual(cache.visibleProjectionCount, 1)
        XCTAssertEqual(cache.queryEvaluationCount, 1)

        let expectedVisible = CatalogLibraryProjection.visible(games: games, sources: sources)
        XCTAssertEqual(cache.visibleGames, expectedVisible)
        XCTAssertEqual(cache.visibleGamesByID.count, expectedVisible.count)
        XCTAssertEqual(cache.visibleSteamAppIDs, Set(expectedVisible.compactMap { $0.steamGame.map { Int($0.appID) } }))
        XCTAssertEqual(lastResult, query.applyCatalog(to: expectedVisible, history: history))
    }

    func testCacheInvalidatesOnSourceCatalogQueryAndHistoryRevisionChanges() {
        var games = makeGames(count: 20)
        let cache = CatalogProjectionCache()
        let allQuery = LibraryQuery(filter: .all)
        let favQuery = LibraryQuery(filter: .favorites)
        var history = StubHistory()

        cache.update(games: games, sources: enabledSources)
        _ = cache.filteredGames(query: allQuery, history: history, historyRevision: 0)
        XCTAssertEqual(cache.visibleProjectionCount, 1)
        XCTAssertEqual(cache.queryEvaluationCount, 1)

        // Different query evaluates once and caches alongside the first query.
        _ = cache.filteredGames(query: favQuery, history: history, historyRevision: 0)
        _ = cache.filteredGames(query: allQuery, history: history, historyRevision: 0)
        XCTAssertEqual(cache.visibleProjectionCount, 1)
        XCTAssertEqual(cache.queryEvaluationCount, 2)

        // Play history revision bump invalidates filtered queries without recomputing visible projection.
        history.dates[games[3].id] = Date(timeIntervalSince1970: 5_000)
        let sorted = cache.filteredGames(query: allQuery, history: history, historyRevision: 1)
        XCTAssertEqual(cache.visibleProjectionCount, 1)
        XCTAssertEqual(cache.queryEvaluationCount, 3)
        XCTAssertEqual(sorted.first?.id, games[3].id)

        // Source configuration change recomputes visible projection and clears filtered cache.
        let disabledSources = [
            CatalogSourceConfiguration(integration: .steam, isEnabled: false, rootURL: URL(fileURLWithPath: "/tmp/Steam")),
        ]
        cache.update(games: games, sources: disabledSources)
        XCTAssertEqual(cache.visibleProjectionCount, 2)
        XCTAssertTrue(cache.visibleGames.isEmpty)
        XCTAssertTrue(cache.visibleGamesByID.isEmpty)
        XCTAssertTrue(cache.visibleSteamAppIDs.isEmpty)
        XCTAssertTrue(cache.filteredGames(query: allQuery, history: history, historyRevision: 1).isEmpty)
        XCTAssertEqual(cache.queryEvaluationCount, 4)

        // Re-enabling sources and mutating a game recomputes visible projection.
        games[1].setHidden(true)
        cache.update(games: games, sources: enabledSources)
        XCTAssertEqual(cache.visibleProjectionCount, 3)
        XCTAssertNil(cache.visibleGamesByID[games[1].id])
    }
}
