import XCTest
import Combine
@testable import NXLibraryCore

final class SelectionStoreTests: XCTestCase {
    func testSpotlightSelectionStorePublishesOnlyOnChange() {
        let store = SpotlightSelectionStore()
        var emissions = 0
        let cancellable = store.objectWillChange.sink { _ in emissions += 1 }
        defer { cancellable.cancel() }

        let gameA = UUID()
        let gameB = UUID()
        let items: [SpotlightItem] = [.game(gameA), .game(gameB)]

        store.mutate { $0.reconcile(with: items, preferredGameID: gameA) }
        XCTAssertEqual(emissions, 1)
        XCTAssertEqual(store.state.selectedGameID, gameA)

        // No-op mutation does not fire objectWillChange.
        store.mutate { _ = $0.move(by: -1, in: items) }
        XCTAssertEqual(emissions, 1)

        // Moving to gameB fires once.
        store.mutate { _ = $0.move(by: 1, in: items) }
        XCTAssertEqual(emissions, 2)
        XCTAssertEqual(store.state.selectedGameID, gameB)
    }

    func testLibrarySelectionStorePublishesOnlyOnChange() {
        let store = LibrarySelectionStore()
        var emissions = 0
        let cancellable = store.objectWillChange.sink { _ in emissions += 1 }
        defer { cancellable.cancel() }

        let gameA = UUID()
        let gameB = UUID()

        store.mutate { $0.selectedGameID = gameA }
        XCTAssertEqual(emissions, 1)

        // Setting the same value is a no-op.
        store.mutate { $0.selectedGameID = gameA }
        XCTAssertEqual(emissions, 1)

        store.mutate {
            $0.selectedGameID = gameB
            $0.query.filter = .favorites
        }
        XCTAssertEqual(emissions, 2)
        XCTAssertEqual(store.state.selectedGameID, gameB)
        XCTAssertEqual(store.state.query.filter, .favorites)
    }
}
