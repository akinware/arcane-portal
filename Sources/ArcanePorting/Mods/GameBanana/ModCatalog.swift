import Foundation
import NXLibraryCore

/// The store's own categories, grouped from GameBanana's per-game root categories by name.
public enum ModCategory: String, CaseIterable, Codable, Sendable {
    case characters, worlds, graphics, sound, interface, gameplay, more

    public var title: String {
        switch self {
        case .characters: return L10n.text("Characters & skins")
        case .worlds: return L10n.text("Worlds & stages")
        case .graphics: return L10n.text("Graphics & effects")
        case .sound: return L10n.text("Music & sound")
        case .interface: return L10n.text("Interface & text")
        case .gameplay: return L10n.text("Gameplay")
        case .more: return L10n.text("More mods")
        }
    }

    public var icon: MaterialIcon {
        switch self {
        case .characters: return .person
        case .worlds: return .landscape
        case .graphics: return .palette
        case .sound: return .music
        case .interface: return .translate
        case .gameplay: return .gamepad
        case .more: return .puzzle
        }
    }

    /// Words in GameBanana's category names, most specific group first.
    private static let words: [(ModCategory, [String])] = [
        (.sound, ["sound", "music", "audio", "voice", "song", "sfx"]),
        (.interface, ["gui", "ui", "hud", "menu", "font", "text", "translation", "language", "localization", "theme"]),
        (.worlds, ["map", "stage", "level", "world", "area", "track", "course", "arena"]),
        (.graphics, ["texture", "effect", "visual", "graphic", "shader", "lighting", "animation", "particle", "overhaul"]),
        (.characters, ["skin", "model", "character", "costume", "outfit", "fighter", "player", "npc", "armor", "weapon"]),
        (.gameplay, ["gameplay", "item", "event", "ai", "modpack", "mode", "balance", "difficulty", "spirit", "quest"])
    ]

    public static func of(_ rootCategory: String) -> ModCategory {
        let tokens = GameBananaMatch.normalized(rootCategory).split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return .more }
        for (category, words) in words {
            // A word matches a token, or a plural of it ("Maps", "GUIs").
            if tokens.contains(where: { token in words.contains { token == $0 || token == $0 + "s" || token == $0 + "es" } }) {
                return category
            }
        }
        return .more
    }
}

/// How the store orders its mods. Sorting is local, over the mods already found: instant, no request.
public enum ModStoreSort: String, CaseIterable, Codable, Sendable {
    case popular, liked, newest, updated

    public var title: String {
        switch self {
        case .popular: return L10n.text("Popular")
        case .liked: return L10n.text("Most liked")
        case .newest: return L10n.text("Newest")
        case .updated: return L10n.text("Recently updated")
        }
    }

    public var icon: MaterialIcon {
        switch self {
        case .popular: return .trending
        case .liked: return .thumbUp
        case .newest: return .newReleases
        case .updated: return .update
        }
    }

    /// The title of the row of mods across your games.
    public var rowTitle: String {
        switch self {
        case .popular: return "Popular for your games"
        case .liked: return "Most liked for your games"
        case .newest: return "New for your games"
        case .updated: return "Recently updated for your games"
        }
    }
}

/// A mod in the store, with the game it is for.
public struct ModCatalogEntry: Equatable, Identifiable, Sendable {
    public let mod: AvailableMod
    public let titleID: String
    public let gameName: String
    public var id: Int { mod.id }
    public var category: ModCategory { ModCategory.of(mod.category) }

    public init(mod: AvailableMod, titleID: String, gameName: String) {
        self.mod = mod
        self.titleID = titleID
        self.gameName = gameName
    }
}

/// One of your games and its mods that work.
public struct ModCatalogGame: Equatable, Sendable {
    public let titleID: String
    public let name: String
    public let mods: [AvailableMod]

    public init(titleID: String, name: String, mods: [AvailableMod]) {
        self.titleID = titleID
        self.name = name
        self.mods = mods
    }

    public var entries: [ModCatalogEntry] { mods.map { ModCatalogEntry(mod: $0, titleID: titleID, gameName: name) } }
}

public enum ModStoreSectionKind: Hashable, Sendable {
    case sort, retry, featured, popular
    case category(ModCategory)
    /// One of your games, by title ID.
    case game(String)
}

public struct ModStoreSection: Equatable, Identifiable, Sendable {
    public let kind: ModStoreSectionKind
    public let title: String
    public let entries: [ModCatalogEntry]
    public var id: ModStoreSectionKind { kind }
    /// What Left/Right moves through: the sort choices, the retry action, or the tiles.
    public var count: Int {
        switch kind {
        case .sort: return ModStoreSort.allCases.count
        case .retry: return 1
        case .featured, .popular, .category, .game: return entries.count
        }
    }
}

/// The store page, top to bottom: the sort bar, Featured, the mods across your games, a row per category, a row per
/// game (in the order given, last played first). Every section has a fixed height, so the page scrolls without
/// measuring anything.
public enum ModStoreLayout {
    public static let rowLimit = 12
    public static let featuredCount = 5

    // Canvas units.
    public static let tileWidth: CGFloat = 336
    public static let tileHeight: CGFloat = 189
    public static let gap: CGFloat = 20
    /// The screenshot strip's clip, so every row ends at the same edge.
    public static let clipWidth: CGFloat = 1788

    /// A section's height. A row is its title (about 32), its tiles, and a 68 gap to the next title: room for the
    /// focused tile's grow and ring.
    public static func height(_ kind: ModStoreSectionKind) -> CGFloat {
        switch kind {
        case .sort: return 110
        case .retry: return 340
        case .featured: return 470
        case .popular, .category, .game: return tileHeight + 100
        }
    }

    /// The top of section `index`, from the page's top.
    public static func top(of index: Int, in kinds: [ModStoreSectionKind]) -> CGFloat {
        kinds.prefix(max(index, 0)).reduce(0) { $0 + height($1) }
    }

    /// How far a row slides so tile `index` and its ring stay inside the clip: nothing until the tile reaches the
    /// right edge, as in the screenshot strip.
    public static func rowScroll(index: Int?) -> CGFloat {
        guard let index, index > 0 else { return 0 }
        let right = CGFloat(index) * (tileWidth + gap) + tileWidth + 28
        return max(0, right - clipWidth)
    }

    /// Whether a row of `count` tiles, slid for tile `index`, has tiles hidden past the clip's right edge: the row
    /// shows a small chevron there. The tiles start 14 inside the clip (room for the focus ring).
    public static func moreToTheRight(count: Int, index: Int?) -> Bool {
        guard count > 0 else { return false }
        let right = 14 + CGFloat(count) * (tileWidth + gap) - gap - rowScroll(index: index)
        return right > clipWidth
    }

    public static func sorted(_ entries: [ModCatalogEntry], by sort: ModStoreSort) -> [ModCatalogEntry] {
        func key(_ e: ModCatalogEntry) -> (Double, Double) {
            let m = e.mod
            switch sort {
            case .popular: return (Double(m.downloads), Double(m.likes))
            case .liked: return (Double(m.likes), Double(m.downloads))
            case .newest: return ((m.added ?? m.updated).timeIntervalSince1970, Double(m.downloads))
            case .updated: return (m.updated.timeIntervalSince1970, Double(m.downloads))
            }
        }
        return entries.sorted { a, b in
            let ka = key(a), kb = key(b)
            if ka != kb { return ka > kb }
            return a.id < b.id
        }
    }

    public static func sections(games: [ModCatalogGame], sort: ModStoreSort, canRetry: Bool = false) -> [ModStoreSection] {
        var sections = [ModStoreSection(kind: .sort, title: L10n.text("Sort"), entries: [])]
        var seen = Set<Int>()
        // A mod listed under two games (shared by both) appears once, under the first.
        let all = sorted(games.flatMap(\.entries).filter { seen.insert($0.id).inserted }, by: sort)
        guard !all.isEmpty else {
            if canRetry {
                sections.append(ModStoreSection(kind: .retry, title: L10n.text("Try again"), entries: []))
            }
            return sections
        }

        sections.append(ModStoreSection(kind: .featured, title: L10n.text("Featured"), entries: featured(all)))
        sections.append(ModStoreSection(kind: .popular, title: sort.rowTitle, entries: Array(all.prefix(rowLimit))))
        for category in ModCategory.allCases {
            let entries = all.filter { $0.category == category }
            if !entries.isEmpty {
                sections.append(ModStoreSection(kind: .category(category), title: category.title,
                                                entries: Array(entries.prefix(rowLimit))))
            }
        }
        for game in games where !game.mods.isEmpty {
            sections.append(ModStoreSection(kind: .game(game.titleID), title: game.name,
                                            entries: Array(sorted(game.entries, by: sort).prefix(rowLimit))))
        }
        return sections.filter { $0.kind == .sort || !$0.entries.isEmpty }
    }

    /// The Mods card's face: up to four Featured mods' art by popularity. It ignores the store's sort and takes the
    /// games in title ID order (a mod shared by two counts for the first), so the cover read from the snapshots at
    /// launch is the one the open store finds: the card never changes art when the store opens.
    public static func coverArt(games: [ModCatalogGame]) -> [URL] {
        let ordered = games.sorted { $0.titleID < $1.titleID }
        let featured = sections(games: ordered, sort: .popular).first { $0.kind == .featured }?.entries ?? []
        return Array(featured.compactMap { $0.mod.images.first ?? $0.mod.thumbnailURL }.prefix(4))
    }

    /// Mods with art, each game's best first so the banner is varied, then the next best.
    private static func featured(_ sorted: [ModCatalogEntry]) -> [ModCatalogEntry] {
        let withArt = sorted.filter { !$0.mod.images.isEmpty || $0.mod.thumbnailURL != nil }
        var games = Set<String>()
        let firsts = withArt.filter { games.insert($0.titleID).inserted }
        let firstIDs = Set(firsts.map(\.id))
        let rest = withArt.filter { !firstIDs.contains($0.id) }
        return Array((firsts + rest).prefix(featuredCount))
    }
}
