import Foundation

public protocol PlayHistory {
    func lastPlayed(for gameID: UUID) -> Date?
    func totalDuration(for gameID: UUID) -> TimeInterval
}

public extension PlayHistory {
    func totalDuration(for gameID: UUID) -> TimeInterval { 0 }
}

public struct NoPlayHistory: PlayHistory {
    public init() {}
    public func lastPlayed(for gameID: UUID) -> Date? { nil }
}

public enum LibraryFilter: String, CaseIterable, Identifiable, Equatable {
    case all = "All games"
    case installed = "Installed"
    case recentlyPlayed = "Recently played"
    case favorites = "Favorites"
    case notPlayed = "Not played yet"

    public var id: String { rawValue }
}

public enum LibraryPlatformFilter: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case all = "All platforms"
    case `switch` = "Switch"
    case macSteam = "Mac Steam"
    case windows = "Windows"

    public var id: String { rawValue }

    /// The next platform filter, wrapping from the last back to the first.
    public func cycled() -> LibraryPlatformFilter {
        shifted(by: 1)
    }

    /// Steps through platform filters with wrap-around.
    public func shifted(by delta: Int) -> LibraryPlatformFilter {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        let count = all.count
        return all[((index + delta) % count + count) % count]
    }
}

public enum LibrarySortOrder: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case recentlyPlayed = "Recently played"
    case nameAscending = "Name A-Z"
    case nameDescending = "Name Z-A"
    case mostPlayed = "Most played"

    public var id: String { rawValue }

    /// The next sort order, wrapping from the last back to the first.
    public func cycled() -> LibrarySortOrder {
        shifted(by: 1)
    }

    /// Steps through sort orders with wrap-around.
    public func shifted(by delta: Int) -> LibrarySortOrder {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        let count = all.count
        return all[((index + delta) % count + count) % count]
    }

    /// Returns whether `lhs` should precede `rhs` under this sort order, with deterministic tie-breaking.
    public func precedes(_ lhs: LibrarySortEntry, _ rhs: LibrarySortEntry) -> Bool {
        switch self {
        case .recentlyPlayed:
            switch (lhs.lastPlayed, rhs.lastPlayed) {
            case let (l?, r?) where l != r: return l > r
            case (.some, .none): return true
            case (.none, .some): return false
            default: return Self.nameAscendingPrecedes(lhs, rhs)
            }
        case .nameAscending:
            return Self.nameAscendingPrecedes(lhs, rhs)
        case .nameDescending:
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedDescending }
            return lhs.id.uuidString < rhs.id.uuidString
        case .mostPlayed:
            if lhs.playtimeSeconds != rhs.playtimeSeconds {
                return lhs.playtimeSeconds > rhs.playtimeSeconds
            }
            switch (lhs.lastPlayed, rhs.lastPlayed) {
            case let (l?, r?) where l != r: return l > r
            case (.some, .none): return true
            case (.none, .some): return false
            default: return Self.nameAscendingPrecedes(lhs, rhs)
            }
        }
    }

    private static func nameAscendingPrecedes(_ lhs: LibrarySortEntry, _ rhs: LibrarySortEntry) -> Bool {
        let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

/// Source-agnostic metadata used to filter by platform and sort games from any integration
/// (Switch, Mac Steam, Windows) in one unified order.
public struct LibrarySortEntry: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let platform: LibraryPlatformFilter
    public let lastPlayed: Date?
    public let playtimeSeconds: TimeInterval

    public init(id: UUID,
                name: String,
                platform: LibraryPlatformFilter,
                lastPlayed: Date? = nil,
                playtimeSeconds: TimeInterval = 0) {
        self.id = id
        self.name = name
        self.platform = platform
        self.lastPlayed = lastPlayed
        self.playtimeSeconds = playtimeSeconds
    }
}

/// Focus state for the home Filter & Sort quick-picker overlay.
public struct LibraryFilterMenuState: Equatable, Sendable {
    public enum Row: Int, CaseIterable, Equatable, Sendable {
        case platform
        case sort
    }

    public var focusedRow: Row

    public init(focusedRow: Row = .platform) {
        self.focusedRow = focusedRow
    }

    @discardableResult
    public mutating func moveVertical(by delta: Int) -> Bool {
        let all = Row.allCases
        let current = all.firstIndex(of: focusedRow) ?? 0
        let next = min(max(current + delta, 0), all.count - 1)
        guard next != current else { return false }
        focusedRow = all[next]
        return true
    }
}

public struct LibraryQuery: Equatable, Hashable {
    public var filter: LibraryFilter
    public var platform: LibraryPlatformFilter
    public var sort: LibrarySortOrder
    public var searchText: String

    public init(filter: LibraryFilter = .all,
                platform: LibraryPlatformFilter = .all,
                sort: LibrarySortOrder = .recentlyPlayed,
                searchText: String = "") {
        self.filter = filter
        self.platform = platform
        self.sort = sort
        self.searchText = searchText
    }

    public func applyCatalog(to games: [CatalogGame], history: PlayHistory) -> [CatalogGame] { applyRecords(games, history: history) }

    /// Filters `entries` by `platform` and orders them by `sort`.
    public func orderUnified(_ entries: [LibrarySortEntry]) -> [LibrarySortEntry] {
        let matching = platform == .all ? entries : entries.filter { $0.platform == platform }
        return matching.sorted { sort.precedes($0, $1) }
    }

    package func applyRecords<Game: LibraryQueryRecord>(_ games: [Game], history: PlayHistory) -> [Game] {
        let visible = games.filter { !$0.isHidden && (platform == .all || $0.libraryPlatform == platform) }
        let dates = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, history.lastPlayed(for: $0.id)) })
        func played(_ game: Game) -> Date? { dates[game.id] ?? nil }

        let filtered: [Game]
        switch filter {
        case .all: filtered = visible
        case .installed: filtered = visible.filter(\.isInstalledForLibrary)
        case .recentlyPlayed: filtered = visible.filter { played($0) != nil }
        case .favorites: filtered = visible.filter(\.isFavorite)
        case .notPlayed: filtered = visible.filter { played($0) == nil }
        }

        let query = normalized(searchText)
        let searched = query.isEmpty ? filtered : filtered.filter { game in
            normalized(game.name).contains(query)
                || game.librarySearchTerms.contains { normalized($0).contains(query) }
        }

        let durations: [UUID: TimeInterval]
        if sort == .mostPlayed {
            durations = Dictionary(uniqueKeysWithValues: searched.map { ($0.id, history.totalDuration(for: $0.id)) })
        } else {
            durations = [:]
        }

        let entriesByID = Dictionary(uniqueKeysWithValues: searched.map { game in
            (game.id, LibrarySortEntry(id: game.id,
                                       name: game.name,
                                       platform: game.libraryPlatform,
                                       lastPlayed: played(game),
                                       playtimeSeconds: durations[game.id] ?? 0))
        })

        return searched.sorted { lhs, rhs in
            guard let l = entriesByID[lhs.id], let r = entriesByID[rhs.id] else {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return sort.precedes(l, r)
        }
    }

    private func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive],
                      locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What the library's filter, search and Surprise read from a game of any source.
package protocol LibraryQueryRecord {
    var id: UUID { get }
    var name: String { get }
    var isFavorite: Bool { get }
    var isHidden: Bool { get }
    var isInstalledForLibrary: Bool { get }
    var librarySearchTerms: [String] { get }
    var libraryPlatform: LibraryPlatformFilter { get }
}
extension CatalogGame: LibraryQueryRecord {
    package var isInstalledForLibrary: Bool { record.isInstalledForLibrary }
    package var librarySearchTerms: [String] { record.librarySearchTerms }
    package var libraryPlatform: LibraryPlatformFilter { integration == .steam ? .macSteam : .switch }
}
