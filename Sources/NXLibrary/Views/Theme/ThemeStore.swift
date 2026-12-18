import Foundation
import NXLibraryCore

/// Holds the active Selene palette. Palettes ship in the app bundle at Resources/Selene/palettes.json;
/// when absent (e.g. `swift run`) the built-in Selene palette is used.
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()

    @Published private(set) var palette: SelenePalette
    private(set) var palettes: [SelenePalette]

    init(palettesURL: URL? = Bundle.main.resourceURL?.appendingPathComponent("Selene/palettes.json"),
         activeID: String = "selene") {
        let loaded = palettesURL.flatMap { try? SelenePaletteCatalog.load(from: $0) } ?? []
        palettes = SelenePaletteCatalog.pickerOrder(loaded)
        palette = SelenePaletteCatalog.resolve(activeID, in: loaded)
        reloadWallpapers()
    }

    /// Bundled wallpapers plus any imported from a Selene folder.
    @Published private(set) var wallpapers: [Wallpaper] = []
    /// Who made each downloaded background (Wallpapers/credits.json).
    @Published private(set) var credits: [String: BackgroundCredit] = [:]

    /// Call on the main thread: `palette` drives every view.
    func apply(id: String) {
        guard id != palette.id else { return }
        palette = SelenePaletteCatalog.resolve(id, in: palettes)
    }

    func reloadWallpapers() {
        var roots: [URL] = []
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Selene/Wallpapers") {
            roots.append(bundled)
        }
        roots.append(SeleneImporter.defaultDestination.appendingPathComponent("Wallpapers"))
        wallpapers = WallpaperCatalog.scan(roots: roots)
        credits = BackgroundCredits.load(from: SeleneImporter.defaultDestination
            .appendingPathComponent("Wallpapers").appendingPathComponent(BackgroundCredits.fileName))
    }

    /// The wallpaper to draw for the setting under the active palette.
    func wallpaper(for wallpaperID: String?) -> Wallpaper? {
        WallpaperCatalog.resolve(wallpaperID, themeID: palette.id, in: wallpapers)
    }

    /// Where the player's own wallpapers are copied (beside imported Selene ones).
    static var customWallpaperFolder: URL {
        SeleneImporter.defaultDestination.appendingPathComponent("Wallpapers")
            .appendingPathComponent(WallpaperCatalog.custom, isDirectory: true)
    }

    /// Copies a picture into the player's own wallpapers; returns its id.
    func importWallpaper(from source: URL) throws -> String {
        let folder = Self.customWallpaperFolder
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = Set(((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [])
            .map { ($0 as NSString).deletingPathExtension })
        let name = WallpaperCatalog.customFileName(for: source.lastPathComponent, existing: existing)
        try fileManager.copyItem(at: source, to: folder.appendingPathComponent(name))
        reloadWallpapers()
        return "\(WallpaperCatalog.custom)/\((name as NSString).deletingPathExtension)"
    }

    /// Whether the player can remove it: their own, or a download.
    static func isRemovable(_ wallpaperID: String) -> Bool {
        [WallpaperCatalog.custom, WallpaperCatalog.online, WallpaperCatalog.live]
            .contains { wallpaperID.hasPrefix($0 + "/") }
    }

    /// Moves one of the player's own wallpapers or a download (Arcane's copy) to the Trash.
    func removeWallpaper(id: String) throws {
        guard Self.isRemovable(id), let wallpaper = wallpapers.first(where: { $0.id == id }) else { return }
        try FileManager.default.trashItem(at: wallpaper.url, resultingItemURL: nil)
        OnlineBackgroundService.forgetCredit(for: id)
        reloadWallpapers()
    }

    /// nil follows the theme, "none" hides it, then every wallpaper by id.
    var wallpaperChoices: [String?] {
        [nil, WallpaperCatalog.none] + wallpapers.map(\.id)
    }

    /// Same as the app, the theme's own, none, then every wallpaper by id.
    var settingsWallpaperChoices: [String?] {
        [nil, WallpaperCatalog.themeOwn, WallpaperCatalog.none] + wallpapers.map(\.id)
    }

    func settingsWallpaperTitle(for settingsID: String?) -> String {
        switch settingsID {
        case nil: return L10n.text("Same as app")
        case WallpaperCatalog.themeOwn?: return wallpaperTitle(for: nil)
        case let id?: return wallpaperTitle(for: id)
        }
    }

    /// The setting's name, as Settings → Look and the control center show it.
    func wallpaperTitle(for wallpaperID: String?) -> String {
        switch wallpaperID {
        case nil:
            return wallpaper(for: nil).map { L10n.format("Theme (%@)", [String(describing: $0.title)]) } ?? L10n.text("Theme (none)")
        case WallpaperCatalog.none?:
            return "None"
        case let id?:
            if let credit = credits[id] { return "\(credit.title) · \(credit.source.title)" }
            return wallpapers.first { $0.id == id }?.title ?? L10n.text("Missing")
        }
    }
}
