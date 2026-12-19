import Foundation
import NXLibraryCore
import ArcanePorting

extension AppViewModel {
    /// The game the menu-bar Play / Details / Options commands act on. On
    /// Spotlight that is the selected tile, and nothing while a card is
    /// selected; on Collection, the selected cover (nothing when the filter is empty).
    var currentFocusedGame: PortedGame? {
        if case .detail(let id) = router?.route { return libraryGamesByID[id] }
        if router?.route == .library {
            guard let id = spotlight.selectedGameID, let game = libraryGamesByID[id], !game.isHidden else { return nil }
            return game
        }
        guard router?.route == .collection else { return nil }
        let games = filteredCatalogGames(query: librarySelection.query, playSessions: playSessionStore)
        guard !games.isEmpty else { return nil }
        let selected = games.first { $0.id == librarySelection.selectedGameID } ?? games.first
        return selected?.nxnativeGame
    }
}
