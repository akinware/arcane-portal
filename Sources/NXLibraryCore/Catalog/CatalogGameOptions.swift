import Foundation

/// Shared library operations are ordered once. What a game's source can do is fixed by its record's
/// payload: `CatalogRepository` and `CatalogGame` refuse an nxnative change on a Steam game (`wrongIntegration`).
public enum CatalogGameOptions {
    /// The main list's rows every source offers, in the order nxnative's Game options shows them.
    /// The store page sits in Edit details for every source.
    public static func commonRows(origin: GameOptionsOrigin) -> [GameOptionsRow] {
        var rows: [GameOptionsRow] = [.play, .editDetails]
        if origin == .spotlight { rows.append(.move) }
        rows += [.favorite, .hidden, .showInFinder]
        return rows
    }
}

/// A Steam game's Options: only what Arcane can do for it. The shared rows keep
/// nxnative's order and look; nothing about engines, builds, saves or sources.
public struct SteamOptionsPresentation: Equatable, Sendable {
    /// One available, recognized installation in an enabled source.
    public let canPlay: Bool
    /// The installation's app was found, so Finder has something to reveal.
    public let hasApp: Bool
    /// Saved per-game Steam launch arguments, shown as a brief summary on the Launch options row.
    public let launchArguments: String

    public init(canPlay: Bool, hasApp: Bool, launchArguments: String = "") {
        self.canPlay = canPlay
        self.hasApp = hasApp
        self.launchArguments = launchArguments
    }

    public func entries(level: GameOptionsLevel, origin: GameOptionsOrigin) -> [GameOptionsEntry] {
        switch level {
        case .main:
            var rows = CatalogGameOptions.commonRows(origin: origin)
            if let playIndex = rows.firstIndex(of: .play) {
                rows.insert(.launchOptions, at: playIndex + 1)
            } else {
                rows.insert(.launchOptions, at: 0)
            }
            return rows.map(GameOptionsEntry.row)
        case .editDetails:
            return [.heading("Edit details"), .row(.changeArtwork), .row(.changeMetadata), .row(.storePage)]
        }
    }

    public func focusableRows(level: GameOptionsLevel, origin: GameOptionsOrigin) -> [GameOptionsRow] {
        entries(level: level, origin: origin).compactMap { entry in
            if case .row(let row) = entry { return row }
            return nil
        }
    }

    /// Dim rows still take focus; their action explains itself (Play shows why in the head).
    public func isDimmed(_ row: GameOptionsRow) -> Bool {
        switch row {
        case .play: return !canPlay
        case .showInFinder: return !hasApp
        default: return false
        }
    }

    public func about(_ row: GameOptionsRow) -> String? {
        switch row {
        case .play: return L10n.text("Start the game through Steam.")
        case .launchOptions:
            if let summary = LaunchArgumentParser.argumentsSummary(launchArguments) {
                return L10n.format("Arguments: %@", [summary])
            }
            return L10n.text("Pass custom command-line arguments when launching through Steam.")
        case .editDetails: return L10n.text("Artwork, metadata and the store page.")
        case .changeArtwork: return L10n.text("Cover, background, icon and logo, from Steam, online sources or a file.")
        case .storePage: return L10n.text("Open the game’s Steam store page.")
        case .move, .favorite, .hidden, .showInFinder, .changeMetadata:
            return GameOptionsPresentation(supportsRenderScale: false, isPlayable: false, sourcesDetached: false).about(row)
        default: return nil
        }
    }
}
