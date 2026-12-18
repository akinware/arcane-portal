@testable import ArcanePorting
@testable import NXLibraryCore
import XCTest

private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private struct FakeHistory: PlayHistory {
    var played: [UUID: Date] = [:]
    func lastPlayed(for gameID: UUID) -> Date? { played[gameID] }
}

final class SpotlightRowTests: XCTestCase {
    private func game(_ name: String, playable: Bool = true, hidden: Bool = false) -> PortedGame {
        var g = PortedGame(name: name,
                           url: URL(fileURLWithPath: "/tmp/\(name).app"),
                           platform: .macApp, sizeBytes: 1,
                           modificationDate: Date(timeIntervalSince1970: 1),
                           bundleId: nil, titleId: nil, versionString: nil)
        g.status = playable ? .builtSourcesMissing : .notBuilt
        g.isHidden = hidden
        return g
    }

    func testCardsThenGames() {
        let a = game("a"), b = game("b")
        let row = SpotlightRow.build(gameIDs: [a, b].map(\.id),
                                     enabledCards: [.surprise, .activity, .addGame],
                                     order: [])
        XCTAssertEqual(row, [.card(.surprise), .card(.activity), .card(.addGame), .game(a.id), .game(b.id)])
    }

    func testDisabledCardsDropped() {
        let a = game("a")
        let row = SpotlightRow.build(gameIDs: [a].map(\.id), enabledCards: [.addGame, .collection], order: [])
        XCTAssertEqual(row, [.card(.collection), .card(.addGame), .game(a.id)])
    }

    func testSavedOrderApplied() {
        let a = game("a"), b = game("b")
        let order = [SpotlightItem.game(b.id).key, SpotlightItem.card(.activity).key,
                     SpotlightItem.game(a.id).key, SpotlightItem.card(.surprise).key,
                     "game:\(UUID().uuidString)"]
        let row = SpotlightRow.build(gameIDs: [a, b].map(\.id), enabledCards: [.surprise, .activity], order: order)
        XCTAssertEqual(row, [.game(b.id), .card(.activity), .game(a.id), .card(.surprise)])
    }

    func testNewGameNotInOrderAppendsAfterOrdered() {
        let a = game("a"), b = game("b"), c = game("c")
        let order = [SpotlightItem.game(a.id).key, SpotlightItem.game(b.id).key]
        let row = SpotlightRow.build(gameIDs: [a, b, c].map(\.id), enabledCards: [.surprise], order: order)
        XCTAssertEqual(row, [.card(.surprise), .game(a.id), .game(b.id), .game(c.id)])
    }

    func testNewGameFollowsItsDefaultPredecessor() {
        let a = game("a"), b = game("b"), c = game("c")
        let order = [SpotlightItem.game(b.id).key, SpotlightItem.game(a.id).key]
        let row = SpotlightRow.build(gameIDs: [a, b, c].map(\.id), enabledCards: [], order: order)
        // c followed b in the default sequence, so it stays right after b.
        XCTAssertEqual(row, [.game(b.id), .game(c.id), .game(a.id)])
    }

    func testMoveClampsAtEdges() {
        let items: [SpotlightItem] = [.card(.surprise), .card(.activity), .card(.addGame)]
        XCTAssertEqual(SpotlightRow.moving(.card(.surprise), by: -1, in: items), items)
        XCTAssertEqual(SpotlightRow.moving(.card(.addGame), by: 1, in: items), items)
        XCTAssertEqual(SpotlightRow.moving(.card(.surprise), by: 1, in: items),
                       [.card(.activity), .card(.surprise), .card(.addGame)])
        XCTAssertEqual(SpotlightRow.moving(.card(.surprise), by: 99, in: items),
                       [.card(.activity), .card(.addGame), .card(.surprise)])
        XCTAssertEqual(SpotlightRow.moving(.game(UUID()), by: 1, in: items), items)
    }

    func testEmptyGamesStillReturnsCards() {
        let row = SpotlightRow.build(gameIDs: [], enabledCards: [.surprise, .addGame], order: [])
        XCTAssertEqual(row, [.card(.surprise), .card(.addGame)])
    }

    func testCardTitlesIconsAndKeys() {
        XCTAssertEqual(SpotlightCard.allCases.map(\.title), ["Windows Games", "Collection", "Surprise me", "Activity", "Mods", "Add Game"])
        XCTAssertEqual(SpotlightCard.allCases.map(\.icon), [.monitor, .collections, .casino, .timeline, .puzzle, .add])
        XCTAssertEqual(SpotlightItem.card(.windowsGames).key, "card:windowsGames")
        XCTAssertEqual(SpotlightItem.card(.addGame).key, "card:addGame")
        let id = UUID()
        XCTAssertEqual(SpotlightItem.game(id).key, "game:\(id.uuidString)")
    }

    func testSurpriseRespectsPoolAndExclusion() {
        let a = game("a"), b = game("b"), c = game("c", playable: false), h = game("h", hidden: true)
        let hist = FakeHistory(played: [a.id: Date()])
        var rng = SplitMix64(state: 42)
        for _ in 0 ..< 50 {
            XCTAssertEqual(Surprise.pick(from: [a, b, c, h], pool: .installed, history: hist,
                                         excluding: a.id, random: &rng), b.id)
            let p = Surprise.pick(from: [a, b, c, h], pool: .notPlayed, history: hist,
                                  excluding: nil, random: &rng)
            XCTAssertTrue(p == b.id || p == c.id)
            let all = Surprise.pick(from: [a, b, c, h], pool: .all, history: hist,
                                    excluding: nil, random: &rng)
            XCTAssertNotEqual(all, h.id)
        }
    }

    func testSurpriseEmptyPoolReturnsNil() {
        var rng = SplitMix64(state: 1)
        let a = game("a")
        XCTAssertNil(Surprise.pick(from: [], pool: .all, history: NoPlayHistory(), excluding: nil, random: &rng))
        XCTAssertNil(Surprise.pick(from: [a], pool: .all, history: NoPlayHistory(), excluding: a.id, random: &rng))
        XCTAssertNil(Surprise.pick(from: [game("x", playable: false)], pool: .installed,
                                   history: NoPlayHistory(), excluding: nil, random: &rng))
        XCTAssertNil(Surprise.pick(from: [game("h", hidden: true)], pool: .all,
                                   history: NoPlayHistory(), excluding: nil, random: &rng))
    }
}

final class SpotlightRowMergeTests: XCTestCase {
    func testSavingVisibleMoveRetainsDisabledHiddenAndCardPositions() {
        let a = UUID(), steam = UUID(), hidden = UUID(), b = UUID()
        let key: (UUID) -> String = { SpotlightItem.game($0).key }
        let saved = [key(a), key(steam), key(hidden), key(b), SpotlightItem.card(.mods).key]
        // Only A and B are visible; Steam is disabled, another game hidden,
        // and Mods disabled. All still belong to the saved layout.
        let changed = SpotlightRow.saving(visibleOrder: [key(b), key(a)],
                                          gameIDs: [a, steam, hidden, b], previousOrder: saved)
        let restored = SpotlightRow.build(gameIDs: [a, steam, hidden, b], enabledCards: [], order: changed)
        XCTAssertEqual(restored, [.game(b), .game(steam), .game(hidden), .game(a)])
        XCTAssertTrue(changed.contains(SpotlightItem.card(.mods).key))
        let back = SpotlightRow.saving(visibleOrder: [key(a), key(b)], gameIDs: [a, steam, hidden, b], previousOrder: changed)
        XCTAssertEqual(SpotlightRow.build(gameIDs: [a, steam, hidden, b], enabledCards: [], order: back),
                       [.game(a), .game(steam), .game(hidden), .game(b)])
    }
    func testFilteredMoveKeepsHiddenSlots() {
        // Saved A…E as D,A,B,C,E; Installed shows A,C,E; C moved first.
        let merged = SpotlightRow.merging(visibleOrder: ["C", "A", "E"],
                                          into: ["D", "A", "B", "C", "E"])
        XCTAssertEqual(merged, ["D", "C", "B", "A", "E"])
    }

    func testAllFilterEqualsPlainOrder() {
        let full = ["A", "B", "C", "D"]
        XCTAssertEqual(SpotlightRow.merging(visibleOrder: ["B", "A", "C", "D"], into: full),
                       ["B", "A", "C", "D"])
    }

    func testUnknownKeysIgnored() {
        XCTAssertEqual(SpotlightRow.merging(visibleOrder: ["Z", "B", "A"], into: ["A", "X", "B"]),
                       ["B", "X", "A"])
    }
}

/// A game that starts becomes the first game of the row, the rest of a saved order staying as it was.
final class SpotlightRowPlayedTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    private func key(_ id: UUID) -> String { SpotlightItem.game(id).key }
    private var cards: [String] { SpotlightCard.allCases.map { SpotlightItem.card($0).key } }

    func testPlayedGameBecomesTheFirstGame() {
        let order = SpotlightRow.playing(c, previousOrder: cards + [key(a), key(b), key(c)])
        XCTAssertEqual(SpotlightRow.build(gameIDs: [a, b, c], enabledCards: [], order: order), [.game(c), .game(a), .game(b)])
        XCTAssertEqual(order, cards + [key(c), key(a), key(b)])
    }

    func testCardsPlacedAmongGamesStayWhereTheyAre() {
        let mods = SpotlightItem.card(.mods).key
        XCTAssertEqual(SpotlightRow.playing(b, previousOrder: [key(a), mods, key(b)]), [key(b), key(a), mods])
    }

    func testAGameNotInTheSavedOrderIsPlacedFirst() {
        XCTAssertEqual(SpotlightRow.playing(d, previousOrder: cards + [key(a), key(b)]), cards + [key(d), key(a), key(b)])
    }

    func testNoSavedOrderStaysEmptyBecauseRecencyAlreadyLeads() {
        XCTAssertEqual(SpotlightRow.playing(a, previousOrder: []), [])
    }

    func testTheFirstGameStaysPut() {
        let order = cards + [key(a), key(b)]
        XCTAssertEqual(SpotlightRow.playing(a, previousOrder: order), order)
    }
}
