import Foundation

/// Memoizes visible catalog projections, lookup maps, and filtered/sorted query rows.
/// Recomputes only when catalog games, source configurations, filter query, or play history change.
public final class CatalogProjectionCache {
    private struct FilteredEntry {
        let hasHistory: Bool
        let historyRevision: UInt64
        let games: [CatalogGame]
    }

    private static let maxCachedQueries = 16

    private var sourceGames: [CatalogGame] = []
    private var sourceConfigurations: [CatalogSourceConfiguration] = []
    private var hasInitialized = false

    public private(set) var revision: UInt64 = 0
    public private(set) var visibleGames: [CatalogGame] = []
    public private(set) var visibleGamesByID: [UUID: CatalogGame] = [:]
    public private(set) var visibleSteamAppIDs: Set<Int> = []

    private var filteredCache: [LibraryQuery: FilteredEntry] = [:]

    /// Counters for verifying cache hit behavior in unit tests.
    package private(set) var visibleProjectionCount: Int = 0
    package private(set) var queryEvaluationCount: Int = 0

    public init() {}

    public func update(games: [CatalogGame], sources: [CatalogSourceConfiguration]) {
        if hasInitialized, games == sourceGames, sources == sourceConfigurations {
            return
        }
        hasInitialized = true
        sourceGames = games
        sourceConfigurations = sources
        visibleProjectionCount += 1
        let visible = CatalogLibraryProjection.visible(games: games, sources: sources)
        visibleGames = visible
        visibleGamesByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        visibleSteamAppIDs = Set(visible.compactMap { $0.steamGame.map { Int($0.appID) } })
        filteredCache.removeAll(keepingCapacity: true)
        revision &+= 1
    }

    public func filteredGames(query: LibraryQuery,
                              history: PlayHistory,
                              historyRevision: UInt64,
                              hasHistory: Bool = true) -> [CatalogGame] {
        if let cached = filteredCache[query],
           cached.hasHistory == hasHistory,
           cached.historyRevision == historyRevision {
            return cached.games
        }
        queryEvaluationCount += 1
        let computed = query.applyCatalog(to: visibleGames, history: history)
        if filteredCache.count >= Self.maxCachedQueries {
            filteredCache.removeAll(keepingCapacity: true)
        }
        filteredCache[query] = FilteredEntry(
            hasHistory: hasHistory,
            historyRevision: historyRevision,
            games: computed
        )
        return computed
    }
}
