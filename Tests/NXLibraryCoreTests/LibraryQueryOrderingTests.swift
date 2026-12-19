import XCTest
@testable import NXLibraryCore

final class LibraryQueryOrderingTests: XCTestCase {
    private struct StubHistory: PlayHistory {
        var dates: [UUID: Date] = [:]
        var durations: [UUID: TimeInterval] = [:]

        func lastPlayed(for gameID: UUID) -> Date? { dates[gameID] }
        func totalDuration(for gameID: UUID) -> TimeInterval { durations[gameID] ?? 0 }
    }

    private struct FakeSwitchRecord: CatalogSourceRecord {
        static let integration = CatalogIntegration(rawValue: "nxnative")
        let id: UUID
        var name: String
        var isFavorite: Bool = false
        var isHidden: Bool = false
        var isInstalledForLibrary: Bool = true
        var librarySearchTerms: [String] = []

        func validateRecord(personalizationKey: String) throws {}
        func presence(sourceEnabled: Bool) -> CatalogRecordPresence {
            CatalogRecordPresence(requiresReview: false, isDownloading: false,
                                  isListedNormally: true, launchTarget: nil, installations: [])
        }
    }

    private func switchGame(_ name: String, id: UUID = UUID(), favorite: Bool = false, installed: Bool = true) -> CatalogGame {
        let record = FakeSwitchRecord(id: id, name: name, isFavorite: favorite, isInstalledForLibrary: installed)
        return CatalogGame(record: record, personalizationKey: "switch-\(id.uuidString)")
    }

    private func steamGame(_ name: String, appID: UInt32, id: UUID = UUID(), favorite: Bool = false) -> CatalogGame {
        var record = SteamCatalogGame(id: id, appID: appID, name: name)
        record.hasBeenRecognized = true
        record.isFavorite = favorite
        return CatalogGame(steam: record)
    }

    // MARK: - Platform filter & cycling

    func testPlatformFilterCyclingAndShifting() {
        XCTAssertEqual(LibraryPlatformFilter.all.cycled(), .switch)
        XCTAssertEqual(LibraryPlatformFilter.switch.cycled(), .macSteam)
        XCTAssertEqual(LibraryPlatformFilter.macSteam.cycled(), .windows)
        XCTAssertEqual(LibraryPlatformFilter.windows.cycled(), .all)
        XCTAssertEqual(LibraryPlatformFilter.all.shifted(by: -1), .windows)
        XCTAssertEqual(LibraryPlatformFilter.switch.shifted(by: -1), .all)
    }

    func testSortOrderCyclingAndShifting() {
        XCTAssertEqual(LibrarySortOrder.recentlyPlayed.cycled(), .nameAscending)
        XCTAssertEqual(LibrarySortOrder.nameAscending.cycled(), .nameDescending)
        XCTAssertEqual(LibrarySortOrder.nameDescending.cycled(), .mostPlayed)
        XCTAssertEqual(LibrarySortOrder.mostPlayed.cycled(), .recentlyPlayed)
        XCTAssertEqual(LibrarySortOrder.recentlyPlayed.shifted(by: -1), .mostPlayed)
    }

    // MARK: - Catalog platform filter & sort orders

    func testCatalogQueryFiltersByPlatformAndSortsByAllOrders() {
        let zelda = switchGame("Zelda")
        let mario = switchGame("Mario")
        let hades = steamGame("Hades", appID: 1145360)
        let games = [zelda, mario, hades]

        let history = StubHistory(
            dates: [
                zelda.id: Date(timeIntervalSince1970: 100),
                hades.id: Date(timeIntervalSince1970: 300),
            ],
            durations: [
                zelda.id: 7200,
                mario.id: 1800,
                hades.id: 3600,
            ]
        )

        XCTAssertEqual(
            LibraryQuery(platform: .switch).applyCatalog(to: games, history: history).map(\.name),
            ["Zelda", "Mario"]
        )
        XCTAssertEqual(
            LibraryQuery(platform: .macSteam).applyCatalog(to: games, history: history).map(\.name),
            ["Hades"]
        )
        XCTAssertTrue(
            LibraryQuery(platform: .windows).applyCatalog(to: games, history: history).isEmpty
        )

        XCTAssertEqual(
            LibraryQuery(sort: .recentlyPlayed).applyCatalog(to: games, history: history).map(\.name),
            ["Hades", "Zelda", "Mario"]
        )
        XCTAssertEqual(
            LibraryQuery(sort: .nameAscending).applyCatalog(to: games, history: history).map(\.name),
            ["Hades", "Mario", "Zelda"]
        )
        XCTAssertEqual(
            LibraryQuery(sort: .nameDescending).applyCatalog(to: games, history: history).map(\.name),
            ["Zelda", "Mario", "Hades"]
        )
        XCTAssertEqual(
            LibraryQuery(sort: .mostPlayed).applyCatalog(to: games, history: history).map(\.name),
            ["Zelda", "Hades", "Mario"]
        )
    }

    // MARK: - Unified cross-source ordering & tie-breaking

    func testUnifiedOrderingInterleavesSwitchMacSteamAndWindows() {
        let switchID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let macSteamID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let windowsRecentID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let windowsUnplayedID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!

        let entries = [
            LibrarySortEntry(id: switchID, name: "Metroid", platform: .switch,
                             lastPlayed: Date(timeIntervalSince1970: 200), playtimeSeconds: 5000),
            LibrarySortEntry(id: macSteamID, name: "Balatro", platform: .macSteam,
                             lastPlayed: Date(timeIntervalSince1970: 100), playtimeSeconds: 9000),
            LibrarySortEntry(id: windowsRecentID, name: "Cyberpunk", platform: .windows,
                             lastPlayed: Date(timeIntervalSince1970: 300), playtimeSeconds: 3000),
            LibrarySortEntry(id: windowsUnplayedID, name: "Alan Wake", platform: .windows,
                             lastPlayed: nil, playtimeSeconds: 0),
        ]

        XCTAssertEqual(
            LibraryQuery(sort: .recentlyPlayed).orderUnified(entries).map(\.id),
            [windowsRecentID, switchID, macSteamID, windowsUnplayedID]
        )
        XCTAssertEqual(
            LibraryQuery(sort: .nameAscending).orderUnified(entries).map(\.id),
            [windowsUnplayedID, macSteamID, windowsRecentID, switchID]
        )
        XCTAssertEqual(
            LibraryQuery(sort: .nameDescending).orderUnified(entries).map(\.id),
            [switchID, windowsRecentID, macSteamID, windowsUnplayedID]
        )
        XCTAssertEqual(
            LibraryQuery(sort: .mostPlayed).orderUnified(entries).map(\.id),
            [macSteamID, switchID, windowsRecentID, windowsUnplayedID]
        )
        XCTAssertEqual(
            LibraryQuery(platform: .windows, sort: .nameAscending).orderUnified(entries).map(\.id),
            [windowsUnplayedID, windowsRecentID]
        )
    }

    func testUnifiedOrderingTieBreakingIsDeterministicAcrossSources() {
        let lowID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let highID = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let sameDate = Date(timeIntervalSince1970: 500)

        let sameNameEntries = [
            LibrarySortEntry(id: highID, name: "Hollow Knight", platform: .windows,
                             lastPlayed: sameDate, playtimeSeconds: 1200),
            LibrarySortEntry(id: lowID, name: "Hollow Knight", platform: .switch,
                             lastPlayed: sameDate, playtimeSeconds: 1200),
        ]

        for sort in LibrarySortOrder.allCases {
            XCTAssertEqual(
                LibraryQuery(sort: sort).orderUnified(sameNameEntries).map(\.id),
                [lowID, highID],
                "Tie-breaking must be deterministic for \(sort)"
            )
        }

        // Most played tie breaks by lastPlayed descending before name ascending.
        let newerID = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        let olderID = UUID(uuidString: "00000000-0000-0000-0000-00000000000D")!
        let mostPlayedTie = [
            LibrarySortEntry(id: olderID, name: "Alpha", platform: .macSteam,
                             lastPlayed: Date(timeIntervalSince1970: 100), playtimeSeconds: 3600),
            LibrarySortEntry(id: newerID, name: "Zeta", platform: .windows,
                             lastPlayed: Date(timeIntervalSince1970: 400), playtimeSeconds: 3600),
        ]
        XCTAssertEqual(
            LibraryQuery(sort: .mostPlayed).orderUnified(mostPlayedTie).map(\.id),
            [newerID, olderID]
        )
    }

    // MARK: - Selection reconciliation

    func testSelectionReconcileKeepsVisibleGameOrFallsBackToFirst() {
        let a = UUID(), b = UUID(), c = UUID()
        var state = LibrarySelectionState(selectedGameID: b)
        state.reconcileIDs([c, b, a], preferred: a)
        XCTAssertEqual(state.selectedGameID, b)

        // Filtering out b falls back to first visible item when preferred is also absent.
        state.reconcileIDs([c, a], preferred: nil)
        XCTAssertEqual(state.selectedGameID, c)
    }

    func testSelectionAndNavigationWhenFilterEmptiesCollection() {
        let a = UUID(), b = UUID()
        var state = LibrarySelectionState(selectedGameID: b)

        // Emptying the collection clears selection cleanly.
        state.reconcileIDs([], preferred: b)
        XCTAssertNil(state.selectedGameID)

        // Left/right movement and jumps on an empty collection keep selection nil without crashing.
        XCTAssertNil(state.moveIDs([], by: -1))
        XCTAssertNil(state.selectedGameID)
        XCTAssertNil(state.moveIDs([], by: 1))
        XCTAssertNil(state.selectedGameID)
        XCTAssertNil(state.jumpIDs([], toEnd: false))
        XCTAssertNil(state.selectedGameID)
        XCTAssertNil(state.jumpIDs([], toEnd: true))
        XCTAssertNil(state.selectedGameID)

        // Relaxing the filter restores the preferred game if visible, or falls back to the first item.
        state.reconcileIDs([a, b], preferred: b)
        XCTAssertEqual(state.selectedGameID, b)
        state.reconcileIDs([], preferred: b)
        XCTAssertNil(state.selectedGameID)
        state.reconcileIDs([a], preferred: b)
        XCTAssertEqual(state.selectedGameID, a)
    }

    // MARK: - SpotlightRow effectiveOrder & leaders

    func testSpotlightEffectiveOrderPreservesManualOrderOnDefaultSortAndLift() {
        let g1 = UUID(), g2 = UUID()
        let saved = [
            SpotlightItem.card(.surprise).key,
            SpotlightItem.game(g2).key,
            SpotlightItem.game(g1).key,
            SpotlightItem.card(.addGame).key,
        ]
        let lift = [SpotlightItem.game(g1).key, SpotlightItem.game(g2).key]

        // Active lift always wins.
        XCTAssertEqual(
            SpotlightRow.effectiveOrder(saved: saved, liftOrder: lift, sort: .nameAscending),
            lift
        )
        // Default sort keeps full manual spotlightOrder.
        XCTAssertEqual(
            SpotlightRow.effectiveOrder(saved: saved, liftOrder: nil, sort: .recentlyPlayed),
            saved
        )
        // Explicit non-default sort drops saved game keys while preserving card order.
        XCTAssertEqual(
            SpotlightRow.effectiveOrder(saved: saved, liftOrder: nil, sort: .nameAscending),
            [SpotlightItem.card(.surprise).key, SpotlightItem.card(.addGame).key]
        )

        // Building with non-default sort keeps porting/downloading leaders at the front.
        let effective = SpotlightRow.effectiveOrder(saved: saved, liftOrder: nil, sort: .nameAscending)
        let row = SpotlightRow.build(
            gameIDs: [g1, g2],
            enabledCards: [.surprise, .addGame],
            order: effective,
            front: SpotlightRow.leaders(porting: g2, downloads: [], row: [g1, g2])
        )
        XCTAssertEqual(row, [.card(.surprise), .card(.addGame), .game(g2), .game(g1)])
    }

    // MARK: - Settings persistence & menu state

    func testAppSettingsPersistsPlatformFilterAndSortOrder() throws {
        var settings = AppSettings()
        settings.libraryPlatformFilter = .windows
        settings.librarySortOrder = .mostPlayed
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(decoded.libraryPlatformFilter, .windows)
        XCTAssertEqual(decoded.librarySortOrder, .mostPlayed)

        // Legacy settings file without new keys defaults cleanly.
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.libraryPlatformFilter, .all)
        XCTAssertEqual(legacy.librarySortOrder, .recentlyPlayed)
    }

    func testFilterMenuStateNavigation() {
        var menu = LibraryFilterMenuState()
        XCTAssertEqual(menu.focusedRow, .platform)
        XCTAssertFalse(menu.moveVertical(by: -1))
        XCTAssertTrue(menu.moveVertical(by: 1))
        XCTAssertEqual(menu.focusedRow, .sort)
        XCTAssertFalse(menu.moveVertical(by: 1))
        XCTAssertTrue(menu.moveVertical(by: -1))
        XCTAssertEqual(menu.focusedRow, .platform)
    }
}
