import Foundation

public enum BackgroundShade: String, Codable, CaseIterable, Identifiable, Equatable {
    case light, balanced, deep

    public var id: String { rawValue }
    public var label: String { L10n.text(rawValue.capitalized) }

    public var heroScrimOpacity: Double {
        switch self {
        case .light: return 0.20
        case .balanced: return 0.35
        case .deep: return 0.55
        }
    }

    /// Multiplies Selene's 0.3 left / bottom / top shades over the art.
    public var scrimMultiplier: Double {
        switch self {
        case .light: return 0.7
        case .balanced: return 1
        case .deep: return 1.6
        }
    }
}

/// Which home screen the app opens on (and which one was last used).
public enum StartScreen: String, Codable, CaseIterable {
    case spotlight, collection, last
}

/// How the background artwork is fitted to the window.
public enum BackgroundSizing: String, Codable, CaseIterable, Identifiable, Equatable {
    case fill, fit, stretch

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fill: return L10n.text("Fill")
        case .fit: return L10n.text("Fit")
        case .stretch: return L10n.text("Stretch")
        }
    }
}

/// How much light a wallpaper or live background keeps, left to right. Selene
/// draws it at an even 0.6; the default keeps that under the text on the left
/// and shows the picture at full light on the right.
public enum WallpaperBrightness: String, Codable, CaseIterable, Identifiable, Equatable {
    case dim, balanced, bright

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .dim: return L10n.text("Dim")
        case .balanced: return L10n.text("Bright on the right")
        case .bright: return L10n.text("Bright")
        }
    }

    /// The opacity stops across the window (location 0 = left edge, 1 = right).
    public var stops: [(location: Double, opacity: Double)] {
        switch self {
        case .dim: return [(0, 0.6), (1, 0.6)]
        case .balanced: return [(0, 0.6), (0.3, 0.6), (0.75, 1), (1, 1)]
        case .bright: return [(0, 0.85), (0.35, 1), (1, 1)]
        }
    }

    /// The opacity at a point across the window, between its stops.
    public func opacity(at x: Double) -> Double {
        let stops = self.stops
        guard let after = stops.firstIndex(where: { $0.location >= x }) else { return stops.last!.opacity }
        guard after > 0 else { return stops[0].opacity }
        let (a, b) = (stops[after - 1], stops[after])
        let t = (x - a.location) / (b.location - a.location)
        return a.opacity + (b.opacity - a.opacity) * t
    }
}

/// What a game's launch screen shows while its window starts.
public enum LaunchStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case artAndLogo, artOnly, logoOnBlack, minimal

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .artAndLogo: return L10n.text("Art and logo")
        case .artOnly: return L10n.text("Art only")
        case .logoOnBlack: return L10n.text("Logo on black")
        case .minimal: return L10n.text("Minimal")
        }
    }
}

/// Shading laid over the launch screen art.
public enum LaunchShade: String, Codable, CaseIterable, Identifiable, Equatable {
    case none, soft, dark

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: return L10n.text("None")
        case .soft: return L10n.text("Soft")
        case .dark: return L10n.text("Dark")
        }
    }
}

public struct AppSettings: Codable, Equatable {
    public var appLanguage: AppLanguage = .automatic
    public var appRegion: String? = nil
    public var backgroundShade: BackgroundShade
    public var readableText: Bool
    public var reduceMotion: Bool
    public var showButtonHints: Bool
    public var showClock: Bool
    public var restoreLastGame: Bool
    public var startInFullscreen: Bool
    public var checkEngineAtLaunch: Bool
    public var refreshLibraryAtLaunch: Bool
    public var lastSelectedGameID: UUID?
    public var colorThemeID: String
    public var buttonNames: ButtonNameStyle
    /// The cards the released app knows too; the Mods card is kept apart (`showsModsCard`), so a version that does
    /// not know it still reads this list.
    public var spotlightCards: [SpotlightCard]
    public var showsModsCard: Bool
    public var showsWindowsCard: Bool

    /// The cards in Spotlight's row, in their canonical order.
    public var visibleSpotlightCards: [SpotlightCard] {
        get {
            SpotlightCard.allCases.filter {
                switch $0 {
                case .mods: return showsModsCard
                case .windowsGames: return showsWindowsCard
                default: return spotlightCards.contains($0)
                }
            }
        }
        set {
            spotlightCards = SpotlightCard.allCases.filter { $0 != .mods && $0 != .windowsGames && newValue.contains($0) }
            showsModsCard = newValue.contains(.mods)
            showsWindowsCard = newValue.contains(.windowsGames)
        }
    }
    public var spotlightOrder: [String]
    public var startingTab: LibraryFilter.RawValue
    public var libraryPlatformFilter: LibraryPlatformFilter = .all
    public var librarySortOrder: LibrarySortOrder = .recentlyPlayed
    public var surprisePool: SurprisePool
    public var startOn: StartScreen
    /// The home screen last shown: `.spotlight` or `.collection`.
    public var lastHome: StartScreen
    public var introAnimation: Bool
    public var viewButtonSwitches: Bool
    public var interfaceSounds: Bool
    public var soundVolume: Double
    public var quietLaunch: Bool
    /// Nil means the palette's default wallpaper.
    public var wallpaperID: String?
    public var backgroundSizing: BackgroundSizing
    public var animatedBackground: Bool
    public var wallpaperBrightness: WallpaperBrightness
    public var launchStyle: LaunchStyle
    public var launchMotion: Bool
    public var launchShade: LaunchShade
    /// A notification when a porting ends while Arcane is in the background.
    public var notifyPortingEnds: Bool
    /// Look for a newer Arcane release at launch, at most once a day.
    public var checkAppUpdatesAtLaunch: Bool
    /// The Settings screen's own wallpaper: nil is the same as the app's, `WallpaperCatalog.themeOwn` the theme's.
    public var settingsWallpaperID: String? = nil
    /// Spotlight and Collection keep the wallpaper instead of the focused game's art (the game page still shows it).
    public var keepWallpaperOnGames = false
    /// A card with this session's and the total playtime when a game closes.
    public var showsSessionCard = true
    /// Spotlight, Collection and search list the whole Steam library, the games not installed too.
    public var showsUninstalledSteamGames = true
    /// Steam starts silently and stays out of sight while a Steam game starts; it comes back if it needs the player.
    public var steamInBackground = true
    /// The one-time "Welcome to Arcane Portal" screen was shown, or a first setup finished (new installs never see it).
    public var welcomeArcaneShown = false
    /// The modules' own settings, kept as written under `moduleKeys` (Porting reads them in
    /// `AppSettings+Porting.swift`).
    public var moduleValues: [String: CatalogJSON] = [:]
    /// The top-level keys the base keeps for the modules. Any other key it does not read is dropped, as a retired key
    /// may hold a secret (the old SteamGridDB key).
    public static let moduleKeys: Set<String> = ["gameDefaults", "cloudSaves", "cloudSavesPickedFolder"]

    public init(backgroundShade: BackgroundShade = .balanced,
                readableText: Bool = true,
                reduceMotion: Bool = false,
                showButtonHints: Bool = true,
                showClock: Bool = true,
                restoreLastGame: Bool = true,
                startInFullscreen: Bool = false,
                checkEngineAtLaunch: Bool = true,
                refreshLibraryAtLaunch: Bool = true,
                lastSelectedGameID: UUID? = nil,
                colorThemeID: String = "selene",
                buttonNames: ButtonNameStyle = .automatic,
                spotlightCards: [SpotlightCard] = [.surprise, .activity, .addGame],
                showsModsCard: Bool = true,
                showsWindowsCard: Bool = true,
                spotlightOrder: [String] = [],
                startingTab: LibraryFilter.RawValue = "All games",
                surprisePool: SurprisePool = .installed,
                startOn: StartScreen = .spotlight,
                lastHome: StartScreen = .spotlight,
                introAnimation: Bool = true,
                viewButtonSwitches: Bool = true,
                interfaceSounds: Bool = true,
                soundVolume: Double = 0.6,
                quietLaunch: Bool = true,
                wallpaperID: String? = nil,
                backgroundSizing: BackgroundSizing = .fill,
                animatedBackground: Bool = true,
                wallpaperBrightness: WallpaperBrightness = .balanced,
                launchStyle: LaunchStyle = .artAndLogo,
                launchMotion: Bool = true,
                launchShade: LaunchShade = .soft,
                notifyPortingEnds: Bool = true,
                checkAppUpdatesAtLaunch: Bool = true) {
        self.backgroundShade = backgroundShade
        self.readableText = readableText
        self.reduceMotion = reduceMotion
        self.showButtonHints = showButtonHints
        self.showClock = showClock
        self.restoreLastGame = restoreLastGame
        self.startInFullscreen = startInFullscreen
        self.checkEngineAtLaunch = checkEngineAtLaunch
        self.refreshLibraryAtLaunch = refreshLibraryAtLaunch
        self.lastSelectedGameID = lastSelectedGameID
        self.colorThemeID = colorThemeID
        self.buttonNames = buttonNames
        self.spotlightCards = spotlightCards.filter { $0 != .mods }
        self.showsModsCard = showsModsCard
        self.showsWindowsCard = showsWindowsCard
        self.spotlightOrder = spotlightOrder
        self.startingTab = startingTab
        self.surprisePool = surprisePool
        self.startOn = startOn
        self.lastHome = lastHome
        self.introAnimation = introAnimation
        self.viewButtonSwitches = viewButtonSwitches
        self.interfaceSounds = interfaceSounds
        self.soundVolume = soundVolume
        self.quietLaunch = quietLaunch
        self.wallpaperID = wallpaperID
        self.backgroundSizing = backgroundSizing
        self.animatedBackground = animatedBackground
        self.wallpaperBrightness = wallpaperBrightness
        self.launchStyle = launchStyle
        self.launchMotion = launchMotion
        self.launchShade = launchShade
        self.notifyPortingEnds = notifyPortingEnds
        self.checkAppUpdatesAtLaunch = checkAppUpdatesAtLaunch
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case appLanguage, appRegion
        case backgroundShade, readableText, reduceMotion, showButtonHints, showClock
        case restoreLastGame, checkEngineAtLaunch, refreshLibraryAtLaunch, lastSelectedGameID
        case startInFullscreen
        case colorThemeID, buttonNames
        case spotlightCards, showsModsCard, showsWindowsCard, spotlightOrder, startingTab, libraryPlatformFilter, librarySortOrder, surprisePool
        case startOn, lastHome
        case introAnimation, viewButtonSwitches, interfaceSounds, soundVolume, quietLaunch
        case wallpaperID, backgroundSizing, animatedBackground, wallpaperBrightness, launchStyle, launchMotion, launchShade
        case notifyPortingEnds, checkAppUpdatesAtLaunch
        case settingsWallpaperID, keepWallpaperOnGames, showsSessionCard, showsUninstalledSteamGames
        case steamInBackground
        case welcomeArcaneShown
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appLanguage = (try container.decodeIfPresent(String.self, forKey: .appLanguage)).flatMap(AppLanguage.init(rawValue:)) ?? .automatic
        appRegion = AppLocale.validRegion(try container.decodeIfPresent(String.self, forKey: .appRegion))
        self.backgroundShade = try container.decodeIfPresent(BackgroundShade.self, forKey: .backgroundShade) ?? .balanced
        self.readableText = try container.decodeIfPresent(Bool.self, forKey: .readableText) ?? true
        self.reduceMotion = try container.decodeIfPresent(Bool.self, forKey: .reduceMotion) ?? false
        self.showButtonHints = try container.decodeIfPresent(Bool.self, forKey: .showButtonHints) ?? true
        self.showClock = try container.decodeIfPresent(Bool.self, forKey: .showClock) ?? true
        self.restoreLastGame = try container.decodeIfPresent(Bool.self, forKey: .restoreLastGame) ?? true
        self.startInFullscreen = try container.decodeIfPresent(Bool.self, forKey: .startInFullscreen) ?? false
        self.checkEngineAtLaunch = try container.decodeIfPresent(Bool.self, forKey: .checkEngineAtLaunch) ?? true
        self.refreshLibraryAtLaunch = try container.decodeIfPresent(Bool.self, forKey: .refreshLibraryAtLaunch) ?? true
        self.lastSelectedGameID = try container.decodeIfPresent(UUID.self, forKey: .lastSelectedGameID)
        self.colorThemeID = try container.decodeIfPresent(String.self, forKey: .colorThemeID) ?? "selene"
        self.buttonNames = try container.decodeIfPresent(ButtonNameStyle.self, forKey: .buttonNames) ?? .automatic
        let cards = try container.decodeIfPresent([SpotlightCard].self, forKey: .spotlightCards) ?? [.surprise, .activity, .addGame]
        self.spotlightCards = cards.filter { $0 != .mods }
        self.showsModsCard = try container.decodeIfPresent(Bool.self, forKey: .showsModsCard) ?? true
        self.showsWindowsCard = try container.decodeIfPresent(Bool.self, forKey: .showsWindowsCard) ?? true
        self.spotlightOrder = try container.decodeIfPresent([String].self, forKey: .spotlightOrder) ?? []
        self.startingTab = try container.decodeIfPresent(String.self, forKey: .startingTab) ?? "All games"
        self.libraryPlatformFilter = (try container.decodeIfPresent(String.self, forKey: .libraryPlatformFilter))
            .flatMap(LibraryPlatformFilter.init(rawValue:)) ?? .all
        self.librarySortOrder = (try container.decodeIfPresent(String.self, forKey: .librarySortOrder))
            .flatMap(LibrarySortOrder.init(rawValue:)) ?? .recentlyPlayed
        self.surprisePool = try container.decodeIfPresent(SurprisePool.self, forKey: .surprisePool) ?? .installed
        self.startOn = try container.decodeIfPresent(StartScreen.self, forKey: .startOn) ?? .spotlight
        self.lastHome = try container.decodeIfPresent(StartScreen.self, forKey: .lastHome) ?? .spotlight
        self.introAnimation = try container.decodeIfPresent(Bool.self, forKey: .introAnimation) ?? true
        self.viewButtonSwitches = try container.decodeIfPresent(Bool.self, forKey: .viewButtonSwitches) ?? true
        self.interfaceSounds = try container.decodeIfPresent(Bool.self, forKey: .interfaceSounds) ?? true
        self.soundVolume = try container.decodeIfPresent(Double.self, forKey: .soundVolume) ?? 0.6
        self.quietLaunch = try container.decodeIfPresent(Bool.self, forKey: .quietLaunch) ?? true
        self.wallpaperID = try container.decodeIfPresent(String.self, forKey: .wallpaperID)
        self.backgroundSizing = try container.decodeIfPresent(BackgroundSizing.self, forKey: .backgroundSizing) ?? .fill
        self.wallpaperBrightness = try container.decodeIfPresent(WallpaperBrightness.self,
                                                                 forKey: .wallpaperBrightness) ?? .balanced
        self.animatedBackground = try container.decodeIfPresent(Bool.self, forKey: .animatedBackground) ?? true
        self.launchStyle = try container.decodeIfPresent(LaunchStyle.self, forKey: .launchStyle) ?? .artAndLogo
        self.launchMotion = try container.decodeIfPresent(Bool.self, forKey: .launchMotion) ?? true
        self.launchShade = try container.decodeIfPresent(LaunchShade.self, forKey: .launchShade) ?? .soft
        self.notifyPortingEnds = try container.decodeIfPresent(Bool.self, forKey: .notifyPortingEnds) ?? true
        self.checkAppUpdatesAtLaunch = try container.decodeIfPresent(Bool.self, forKey: .checkAppUpdatesAtLaunch) ?? true
        self.settingsWallpaperID = try container.decodeIfPresent(String.self, forKey: .settingsWallpaperID)
        self.keepWallpaperOnGames = try container.decodeIfPresent(Bool.self, forKey: .keepWallpaperOnGames) ?? false
        self.showsSessionCard = try container.decodeIfPresent(Bool.self, forKey: .showsSessionCard) ?? true
        self.showsUninstalledSteamGames = try container.decodeIfPresent(Bool.self, forKey: .showsUninstalledSteamGames) ?? true
        self.steamInBackground = try container.decodeIfPresent(Bool.self, forKey: .steamInBackground) ?? true
        self.welcomeArcaneShown = try container.decodeIfPresent(Bool.self, forKey: .welcomeArcaneShown) ?? false
        let others = try decoder.container(keyedBy: ModuleKey.self)
        for key in others.allKeys where Self.moduleKeys.contains(key.stringValue) {
            moduleValues[key.stringValue] = try others.decode(CatalogJSON.self, forKey: key)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(appLanguage, forKey: .appLanguage)
        try c.encodeIfPresent(appRegion, forKey: .appRegion)
        try c.encode(backgroundShade, forKey: .backgroundShade)
        try c.encode(readableText, forKey: .readableText)
        try c.encode(reduceMotion, forKey: .reduceMotion)
        try c.encode(showButtonHints, forKey: .showButtonHints)
        try c.encode(showClock, forKey: .showClock)
        try c.encode(restoreLastGame, forKey: .restoreLastGame)
        try c.encode(checkEngineAtLaunch, forKey: .checkEngineAtLaunch)
        try c.encode(refreshLibraryAtLaunch, forKey: .refreshLibraryAtLaunch)
        try c.encodeIfPresent(lastSelectedGameID, forKey: .lastSelectedGameID)
        try c.encode(startInFullscreen, forKey: .startInFullscreen)
        try c.encode(colorThemeID, forKey: .colorThemeID)
        try c.encode(buttonNames, forKey: .buttonNames)
        try c.encode(spotlightCards, forKey: .spotlightCards)
        try c.encode(showsModsCard, forKey: .showsModsCard)
        try c.encode(showsWindowsCard, forKey: .showsWindowsCard)
        try c.encode(spotlightOrder, forKey: .spotlightOrder)
        try c.encode(startingTab, forKey: .startingTab)
        try c.encode(libraryPlatformFilter, forKey: .libraryPlatformFilter)
        try c.encode(librarySortOrder, forKey: .librarySortOrder)
        try c.encode(surprisePool, forKey: .surprisePool)
        try c.encode(startOn, forKey: .startOn)
        try c.encode(lastHome, forKey: .lastHome)
        try c.encode(introAnimation, forKey: .introAnimation)
        try c.encode(viewButtonSwitches, forKey: .viewButtonSwitches)
        try c.encode(interfaceSounds, forKey: .interfaceSounds)
        try c.encode(soundVolume, forKey: .soundVolume)
        try c.encode(quietLaunch, forKey: .quietLaunch)
        try c.encodeIfPresent(wallpaperID, forKey: .wallpaperID)
        try c.encode(backgroundSizing, forKey: .backgroundSizing)
        try c.encode(animatedBackground, forKey: .animatedBackground)
        try c.encode(wallpaperBrightness, forKey: .wallpaperBrightness)
        try c.encode(launchStyle, forKey: .launchStyle)
        try c.encode(launchMotion, forKey: .launchMotion)
        try c.encode(launchShade, forKey: .launchShade)
        try c.encode(notifyPortingEnds, forKey: .notifyPortingEnds)
        try c.encode(checkAppUpdatesAtLaunch, forKey: .checkAppUpdatesAtLaunch)
        try c.encodeIfPresent(settingsWallpaperID, forKey: .settingsWallpaperID)
        try c.encode(keepWallpaperOnGames, forKey: .keepWallpaperOnGames)
        try c.encode(showsSessionCard, forKey: .showsSessionCard)
        try c.encode(showsUninstalledSteamGames, forKey: .showsUninstalledSteamGames)
        try c.encode(steamInBackground, forKey: .steamInBackground)
        try c.encode(welcomeArcaneShown, forKey: .welcomeArcaneShown)
        var others = encoder.container(keyedBy: ModuleKey.self)
        for (key, value) in moduleValues.sorted(by: { $0.key < $1.key }) where Self.moduleKeys.contains(key) {
            try others.encode(value, forKey: ModuleKey(key))
        }
    }

    private struct ModuleKey: CodingKey {
        let stringValue: String
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }
}
