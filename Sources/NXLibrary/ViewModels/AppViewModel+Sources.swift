import AppKit
import NXLibraryCore

extension AppViewModel {
    var visibleCatalogGames: [CatalogGame] {
        catalogProjection.visibleGames
    }
    var visibleCatalogGamesByID: [UUID: CatalogGame] {
        catalogProjection.visibleGamesByID
    }
    var visibleCatalogSteamAppIDs: Set<Int> {
        catalogProjection.visibleSteamAppIDs
    }
    func filteredCatalogGames(query: LibraryQuery, playSessions: PlaySessionStore?) -> [CatalogGame] {
        if let playSessions {
            return catalogProjection.filteredGames(
                query: query,
                history: playSessions,
                historyRevision: playSessions.historyRevision,
                hasHistory: true
            )
        }
        return catalogProjection.filteredGames(
            query: query,
            history: NoPlayHistory(),
            historyRevision: 0,
            hasHistory: false
        )
    }
    @MainActor
    func filteredHubGames(hub: GamePortConsoleModel, filter: LibraryFilter, uninstalledSteam: Bool) -> [UnifiedHubGame] {
        let key = HubProjectionKey(
            hubRevision: hub.hubProjectionRevision,
            catalogRevision: catalogProjection.revision,
            filter: filter,
            uninstalledSteam: uninstalledSteam
        )
        if let cached = cachedHubProjection, cached.key == key {
            return cached.games
        }
        let games = hub.visibleHubGames(
            filter: filter,
            besidesSteamAppIDs: visibleCatalogSteamAppIDs,
            uninstalledSteam: uninstalledSteam
        )
        cachedHubProjection = (key: key, games: games)
        return games
    }
    func setCatalogFavorite(_ game: CatalogGame) {
        do { applyCatalog(try catalogRepository.toggleFavorite(for: game.id)) }
        catch { reportCatalogFailure(error) }
    }
    @discardableResult
    func setCatalogHidden(_ hidden: Bool, game: CatalogGame) -> Bool {
        do { applyCatalog(try catalogRepository.setHidden(hidden, for: game.id)); return true }
        catch { reportCatalogFailure(error); return false }
    }
    var currentFocusedCatalogGame: CatalogGame? {
        let id: UUID?
        switch router?.route {
        case .detail(let value): id = value
        case .library: id = spotlight.selectedGameID
        case .collection: id = librarySelection.selectedGameID
        default: id = nil
        }
        guard let id else { return nil }
        return visibleCatalogGamesByID[id]
    }
}
