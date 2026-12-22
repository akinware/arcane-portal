import Foundation
import NXLibraryCore
import ArcanePorting

extension AppViewModel {
    /// The selected game on the active route, across Switch (nxnative), Steam and Windows (GamePort).
    /// Returns nil when a Spotlight card is selected, a filter is empty, or no game matches the selection.
    @MainActor
    var currentFocusedPlayedGame: PlayedGame? {
        let existingSteamAppIDs = Set(visibleCatalogGames.compactMap { $0.steamGame.map { Int($0.appID) } })
        let visibleWindows = GamePortConsoleModel.shared.visibleHubGames(
            filter: librarySelection.query.filter,
            besidesSteamAppIDs: existingSteamAppIDs,
            uninstalledSteam: settingsStore?.settings.showsUninstalledSteamGames ?? true
        )
        let windowsByID = Dictionary(visibleWindows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return focusedGame(for: router?.route, windowsGames: windowsByID)
    }

    func focusedGame(for route: AppRoute?, windowsGames: [UUID: UnifiedHubGame]) -> PlayedGame? {
        let id: UUID?
        switch route {
        case .detail(let value):
            id = value
        case .library:
            id = spotlight.selectedGameID
        case .collection:
            id = librarySelection.selectedGameID
        default:
            id = nil
        }
        guard let id else { return nil }
        if case .detail = route {
            return libraryGames.first { $0.id == id }.map(PlayedGame.nxnative)
        }
        if route == .collection {
            let games = librarySelection.query.applyCatalog(to: visibleCatalogGames, history: playSessionStore ?? NoPlayHistory())
            if let catalog = games.first(where: { $0.id == id }) {
                if let native = catalog.nxnativeGame { return .nxnative(native) }
                if catalog.integration == .steam { return .steam(catalog) }
                return nil
            }
            return windowsGames[id].map(PlayedGame.windows)
        }
        if let catalog = visibleCatalogGames.first(where: { $0.id == id }) {
            if let native = catalog.nxnativeGame { return .nxnative(native) }
            if catalog.integration == .steam { return .steam(catalog) }
            return nil
        }
        return windowsGames[id].map(PlayedGame.windows)
    }

    /// The nxnative game the menu-bar or metadata preloader acts on. On
    /// Spotlight that is the selected tile, and nothing while a card is
    /// selected; on Collection, the exact selected cover (never falling back to another game).
    var currentFocusedGame: PortedGame? {
        guard case .nxnative(let game) = focusedGame(for: router?.route, windowsGames: [:]) else { return nil }
        return game
    }
}
