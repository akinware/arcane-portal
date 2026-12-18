import Foundation

/// Where Game options was opened from. Only a Spotlight game gets the Move row.
public enum GameOptionsOrigin: Equatable, Sendable {
    case spotlight
    case collection
    case details
}

/// The two levels of Game options. Edit details opens its own list; B returns to the main one.
public enum GameOptionsLevel: Equatable, Sendable {
    case main
    case editDetails
}

/// Every focusable row of Game options. Headings and notes are not rows (see `GameOptionsEntry`).
public enum GameOptionsRow: String, CaseIterable, Sendable {
    case play, launchOptions, move, favorite, hidden
    case fullscreen, fps60, frameRate, metalFX, gameUpscaler, metalHUD, consoleMode, language, rumble, rumbleStrength
    case renderScale, moreSettings, restoreDefaults
    case cheats, mods, rebuild, showInFinder, openSaves, editDetails, removeGame
    case changeArtwork, changeMetadata, storePage, searchStore, attachSources, openLog, removeSources

    public var title: String {
        switch self {
        case .play: return L10n.text("Play")
        case .launchOptions: return L10n.text("Launch options")
        case .move: return L10n.text("Move")
        case .favorite: return L10n.text("Favorite")
        case .hidden: return L10n.text("Hidden")
        case .fullscreen: return L10n.text("Fullscreen")
        case .fps60: return L10n.text("60 FPS")
        case .frameRate: return L10n.text("Frame rate")
        case .gameUpscaler: return L10n.text("Game's upscaler")
        case .moreSettings: return L10n.text("More settings")
        case .metalFX: return L10n.text("MetalFX upscaling")
        case .metalHUD: return L10n.text("Metal HUD")
        case .consoleMode: return L10n.text("Console mode")
        case .language: return L10n.text("Game language")
        case .rumble: return L10n.text("Rumble")
        case .rumbleStrength: return L10n.text("Rumble strength")
        case .renderScale: return L10n.text("3D render scale")
        case .restoreDefaults: return L10n.text("Use new game defaults")
        case .cheats: return L10n.text("Cheats")
        case .mods: return L10n.text("Mods")
        case .rebuild: return L10n.text("Rebuild")
        case .showInFinder: return L10n.text("Show in Finder")
        case .openSaves: return L10n.text("Saves")
        case .editDetails: return L10n.text("Edit details")
        case .removeGame: return L10n.text("Remove game")
        case .changeArtwork: return L10n.text("Change artwork")
        case .changeMetadata: return L10n.text("Change metadata")
        case .storePage: return L10n.text("Store page")
        case .searchStore: return L10n.text("Search Nintendo Store")
        case .attachSources: return L10n.text("Attach sources…")
        case .openLog: return L10n.text("Open log")
        case .removeSources: return L10n.text("Remove sources & build cache")
        }
    }

    public var icon: MaterialIcon {
        switch self {
        case .play: return .play
        case .launchOptions: return .terminal
        case .move: return .swap
        case .favorite: return .star
        case .hidden: return .hidden
        case .fullscreen: return .monitor
        case .fps60, .frameRate: return .sync
        case .gameUpscaler: return .tune
        case .moreSettings: return .settings
        case .metalFX: return .tune
        case .metalHUD: return .timeline
        case .consoleMode: return .gamepad
        case .language: return .language
        case .rumble, .rumbleStrength: return .volume
        case .renderScale: return .tune
        case .restoreDefaults: return .restore
        case .cheats: return .casino
        case .mods: return .puzzle
        case .rebuild: return .build
        case .showInFinder: return .folder
        case .openSaves: return .save
        case .editDetails: return .edit
        case .removeGame, .removeSources: return .delete
        case .changeArtwork: return .image
        case .changeMetadata: return .edit
        case .storePage: return .store
        case .searchStore: return .search
        case .attachSources: return .link
        case .openLog: return .terminal
        }
    }

    /// A switch on the trailing edge: A flips it.
    public var isToggle: Bool {
        switch self {
        case .favorite, .hidden, .fullscreen, .fps60, .metalFX, .metalHUD, .rumble: return true
        default: return false
        }
    }

    /// A value chip on the trailing edge: Left/Right cycle it, A cycles forward.
    public var isChoice: Bool {
        switch self {
        case .consoleMode, .language, .rumbleStrength, .renderScale, .frameRate, .gameUpscaler: return true
        default: return false
        }
    }

    /// Opens a sub-list (chevron).
    public var opensSubmenu: Bool {
        [.launchOptions, .editDetails, .changeArtwork, .changeMetadata, .cheats, .mods, .openSaves, .moreSettings].contains(self)
    }

    /// The engine setting a row shows, for a build with saved choices.
    public var settingKey: String? {
        switch self {
        case .fullscreen: return "DM_FULLSCREEN"
        case .fps60, .frameRate: return "DM_FPS_TARGET"
        case .metalFX: return "DM_PRESENT_UPSCALE"
        case .gameUpscaler: return "DM_UPSCALER"
        case .metalHUD: return "DM_METAL_HUD"
        case .consoleMode: return "DM_OPMODE"
        case .language: return "DM_LANG"
        case .rumble: return "DM_RUMBLE"
        case .rumbleStrength: return "DM_RUMBLE_GAIN"
        case .renderScale: return "DM_RENDER_SCALE"
        default: return nil
        }
    }

    /// A switch row's "on" value when the build lists the setting as a choice (Display mode, Upscaling).
    public var onValue: String {
        self == .metalFX ? "metalfx" : "1"
    }

    /// The setting rows of the main list, in order, for a build with saved choices.
    public static let settingRows: [GameOptionsRow] = [
        .fullscreen, .frameRate, .metalFX, .gameUpscaler, .metalHUD, .consoleMode, .language,
        .rumble, .rumbleStrength, .renderScale,
    ]

    /// Red title, confirmed in a dialog.
    public var isDestructive: Bool { self == .removeGame || self == .removeSources }
}

/// One line of a Game options level, top to bottom.
public enum GameOptionsEntry: Equatable, Sendable {
    case row(GameOptionsRow)
    case heading(String)
    case note(title: String, text: String)
    /// Breathing room before a danger zone.
    case gap
}

/// Copy for the removal confirmation dialog (Remove game).
public struct GameRemovalCopy: Equatable, Sendable {
    public let title: String
    public let confirmTitle: String
    public let message: String
}

/// What a build's settings decide about Game Options' rows: which setting keys the env file fixes, which keys the
/// main list shows, whether the build offers a render scale, and whether More settings has anything.
public struct GameOptionsBuildSettings: Equatable, Sendable {
    public var fixed: Set<String>
    public var visible: Set<String>
    public var offersRenderScale: Bool
    public var hasMoreSettings: Bool

    public init(fixed: Set<String>, visible: Set<String>, offersRenderScale: Bool, hasMoreSettings: Bool) {
        self.fixed = fixed; self.visible = visible
        self.offersRenderScale = offersRenderScale; self.hasMoreSettings = hasMoreSettings
    }
}

public struct GameOptionsPresentation: Equatable {
    public let showRenderScale: Bool
    public let canPlay: Bool
    public let sourcesDetached: Bool
    /// The Metal gate refuses new builds (a known report that does not pass, without the override).
    public let toolchainBlocked: Bool
    /// What the gate says about the refusal (ToolchainGateCopy.Summary.buildHint); nil keeps the generic line.
    public let toolchainHint: String?
    public let hasStorePage: Bool
    /// The game has no description: Edit details offers a Nintendo store search.
    public let offersStoreSearch: Bool
    public let gameName: String
    public let appPath: String
    public let canDeleteBundle: Bool
    public let resolutionNote: String
    /// The Cheats row's value (CheatStatus.rowValue).
    public let cheatsValue: String
    /// The Mods row's value (ModStore.rowValue).
    public let modsValue: String
    /// What the build's settings decide about the rows, for a build with saved choices; nil keeps the fixed rows
    /// of older builds.
    public let buildSettings: GameOptionsBuildSettings?

    public init(supportsRenderScale: Bool, isPlayable: Bool, sourcesDetached: Bool,
                toolchainBlocked: Bool = false, toolchainHint: String? = nil, hasStorePage: Bool = false,
                offersStoreSearch: Bool = false,
                gameName: String = "", appPath: String = "", canDeleteBundle: Bool = false,
                cheatsValue: String = "None", modsValue: String = "None", buildSettings: GameOptionsBuildSettings? = nil) {
        self.cheatsValue = cheatsValue
        self.modsValue = modsValue
        self.buildSettings = buildSettings
        self.showRenderScale = supportsRenderScale
        self.canPlay = isPlayable
        self.sourcesDetached = sourcesDetached
        self.toolchainBlocked = toolchainBlocked
        self.toolchainHint = toolchainHint.flatMap { $0.isEmpty ? nil : $0 }
        self.hasStorePage = hasStorePage
        self.offersStoreSearch = offersStoreSearch
        self.gameName = gameName
        self.appPath = appPath
        self.canDeleteBundle = canDeleteBundle
        self.resolutionNote = L10n.text("Output follows the window or display. This build has no 3D render scale; the game keeps its own internal resolution.")
    }

    // MARK: - Derived copy and state

    /// Rebuild's row looks dim when a base source is missing or the Metal gate refuses builds.
    /// Dim rows still take focus; the action explains the refusal itself.
    public var rebuildDimmed: Bool { sourcesDetached || toolchainBlocked }

    /// Says where to fix a dimmed Rebuild: the sources or the Metal gate.
    public var rebuildAbout: String {
        if sourcesDetached { return L10n.text("Game files are missing or not attached. Attach sources in Edit details.") }
        if toolchainBlocked { return toolchainHint.map { $0 + "." } ?? L10n.text("Blocked by the Metal gate. See Settings → Setup and engine.") }
        return L10n.text("Build a new app; the old app stays if the build fails.")
    }

    public var attachAbout: String {
        sourcesDetached
            ? L10n.text("Game files are missing or not attached. Attach them to rebuild.")
            : L10n.text("Sources attached. Rebuild without touching saves.")
    }

    public var removal: GameRemovalCopy {
        if canDeleteBundle {
            return GameRemovalCopy(
                title: L10n.format("Delete %@?", [String(describing: gameName)]),
                confirmTitle: "Delete",
                message: L10n.format("This deletes %@. Sources, saves and the build cache are not deleted.", [String(describing: appPath)]))
        }
        return GameRemovalCopy(
            title: L10n.format("Remove %@?", [String(describing: gameName)]),
            confirmTitle: "Remove",
            message: L10n.format("This removes the library record only; %@ stays on disk.", [String(describing: appPath)]))
    }

    /// A row that looks disabled. It still takes focus, and its action explains why it cannot run.
    public func isDimmed(_ row: GameOptionsRow) -> Bool {
        if isFixed(row) { return true }
        switch row {
        case .play: return !canPlay
        case .rebuild: return rebuildDimmed
        default: return false
        }
    }

    /// A row whose setting the player's env.txt sets: shown, not changeable, as the engine's own window does.
    public func isFixed(_ row: GameOptionsRow) -> Bool {
        guard let buildSettings, let key = row.settingKey else { return false }
        return buildSettings.fixed.contains(key)
    }

    /// The row's one-line description, when it has one.
    public func about(_ row: GameOptionsRow) -> String? {
        if isFixed(row) { return L10n.text("Set in env.txt") }
        switch row {
        case .play: return L10n.text("Launch the installed Mac app.")
        case .launchOptions: return L10n.text("Pass custom command-line arguments when launching through Steam.")
        case .cheats: return L10n.text("Install and switch this game's cheats.")
        case .mods: return L10n.text("Turn this game's file mods on and off, and choose which one wins.")
        case .move: return L10n.text("Change its place on Spotlight.")
        case .favorite: return L10n.text("On your Favorites tab.")
        case .hidden: return L10n.text("Hidden games stay out of your lists.")
        case .fullscreen: return L10n.text("Launch mode")
        case .fps60, .frameRate: return L10n.text("Frame-rate target")
        case .gameUpscaler: return L10n.text("The game's own 3D upscaler, or MetalFX instead")
        case .moreSettings: return L10n.text("Other settings this build offers.")
        case .metalFX: return L10n.text("Sharper scaling of the whole picture to your screen")
        case .metalHUD: return L10n.text("Performance overlay")
        case .consoleMode: return L10n.text("Console profile")
        case .language: return L10n.text("Game language")
        case .rumble: return L10n.text("Controller vibration")
        case .rumbleStrength: return L10n.text("Vibration strength")
        case .renderScale: return L10n.text("Internal resolution")
        case .restoreDefaults: return L10n.text("Copy current defaults")
        case .rebuild: return rebuildAbout
        case .showInFinder: return L10n.text("Reveal the app in Finder.")
        case .openSaves: return L10n.text("Back up, import and restore progress.")
        case .editDetails: return L10n.text("Artwork, metadata, store page, sources and the build log.")
        case .removeGame: return removal.message
        case .changeArtwork: return L10n.text("Cover, background, icon and logo, from GameTDB, Title DB or a file.")
        case .changeMetadata: return L10n.text("Description, genres, developer, publisher and release date.")
        case .storePage: return L10n.text("Open the game's Nintendo store page.")
        case .searchStore: return L10n.text("Find this game on the Nintendo store.")
        case .attachSources: return attachAbout
        case .openLog: return L10n.text("Reveal the latest build log.")
        case .removeSources: return L10n.text("Deletes only the source files named in this game and its app-owned workspace. The app and saves stay.")
        }
    }

    /// Longer explanation, shown as a tooltip on hover.
    public func info(_ row: GameOptionsRow) -> String? {
        switch row {
        case .fps60:
            return L10n.text("On targets 60 FPS; Off targets 30 FPS. Some games run too fast at 60 FPS.")
        case .metalFX:
            return L10n.text("Enlarges the game's finished picture, menus and HUD included, to your window or screen with Apple's MetalFX instead of smooth scaling: sharper edges and text, for a little more GPU time. Nothing changes when the picture is already as large as the screen. Not the same as Game's upscaler. (DM_PRESENT_UPSCALE)")
        case .gameUpscaler:
            return L10n.text("Some Switch 2 games, such as Donkey Kong Bananza, enlarge their 3D picture inside the frame with an upscaler of their own before drawing the HUD. Game's own keeps it; MetalFX does the same step with Apple's scaler in a fraction of the GPU time, with Apple's look instead of the game's. MetalFX upscaling is a later step: it enlarges the finished picture to your screen. Both can be on. (DM_UPSCALER)")
        case .metalHUD:
            return L10n.text("Displays Apple's real-time Metal developer HUD (DM_METAL_HUD=1). Shows frame rate, frame pacing graphs, GPU time per frame in milliseconds, and memory allocation.")
        case .consoleMode:
            return L10n.text("Docked uses the game's TV profile; Handheld uses its portable profile.")
        case .renderScale:
            return L10n.text("Scales internal 3D scene resolution from 50% to 100% (DM_RENDER_SCALE). Decreasing internal resolution boosts framerates on demanding titles while UI overlays remain crisp.")
        case .restoreDefaults:
            return L10n.text("Copies your defaults for new games once. Later changes to those defaults leave this game unchanged.")
        case .removeSources:
            return L10n.text("Frees disk space by deleting original NSP/XCI dump files and the compilation cache workspace. The installed game app and all your save files are completely safe.")
        default:
            return nil
        }
    }

    /// The rows of one level, in display order, with headings and notes between them.
    public func entries(level: GameOptionsLevel, origin: GameOptionsOrigin) -> [GameOptionsEntry] {
        switch level {
        case .main:
            var entries: [GameOptionsEntry] = [.row(.play), .row(.editDetails), .row(.cheats), .row(.mods), .row(.openSaves)]
            if origin == .spotlight { entries.append(.row(.move)) }
            entries += [.row(.favorite), .row(.hidden), .heading("Next launch")]
            if let buildSettings {
                entries += GameOptionsRow.settingRows
                    .filter { $0.settingKey.map(buildSettings.visible.contains) ?? false }
                    .map(GameOptionsEntry.row)
                if !buildSettings.offersRenderScale {
                    entries.append(.note(title: L10n.text("Internal resolution"), text: resolutionNote))
                }
                if buildSettings.hasMoreSettings { entries.append(.row(.moreSettings)) }
            } else {
                entries += [.fullscreen, .fps60, .metalFX, .metalHUD, .consoleMode, .language, .rumble, .rumbleStrength]
                    .map(GameOptionsEntry.row)
                if showRenderScale {
                    entries.append(.row(.renderScale))
                } else {
                    entries.append(.note(title: L10n.text("Internal resolution"), text: resolutionNote))
                }
            }
            entries += [.row(.restoreDefaults), .row(.rebuild), .row(.showInFinder),
                        .gap, .row(.removeGame)]
            return entries
        case .editDetails:
            var entries: [GameOptionsEntry] = [.heading("Edit details"), .row(.changeArtwork), .row(.changeMetadata)]
            if hasStorePage { entries.append(.row(.storePage)) }
            if offersStoreSearch { entries.append(.row(.searchStore)) }
            entries += [.row(.attachSources), .row(.openLog), .gap, .row(.removeSources)]
            return entries
        }
    }

    /// The focusable rows of one level, top to bottom.
    public func focusableRows(level: GameOptionsLevel, origin: GameOptionsOrigin) -> [GameOptionsRow] {
        entries(level: level, origin: origin).compactMap { entry in
            if case .row(let row) = entry { return row }
            return nil
        }
    }
}

/// Focus within one level. Movement clamps at the ends; it does not wrap.
/// Focus is found by row identity (`init(row:in:)`), so a row that appears above
/// the focused one (a Store page arriving late) does not move the focus.
public struct GameOptionsFocus: Equatable, Sendable {
    public private(set) var index: Int

    public init(index: Int = 0) {
        self.index = max(0, index)
    }

    /// Focus on `row`'s place in `rows`. A row that is not listed, or none, starts at the top.
    public init(row: GameOptionsRow?, in rows: [GameOptionsRow]) {
        self.index = row.flatMap { rows.firstIndex(of: $0) } ?? 0
    }

    public mutating func move(by delta: Int, count: Int) {
        index = Self.clamped(index + delta, count: count)
    }

    public mutating func focus(_ row: GameOptionsRow, in rows: [GameOptionsRow]) {
        if let found = rows.firstIndex(of: row) { index = found }
    }

    public func row(in rows: [GameOptionsRow]) -> GameOptionsRow? {
        rows.indices.contains(index) ? rows[index] : nil
    }

    public static func clamped(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index, 0), count - 1)
    }
}

/// Values for the choice rows. Left/Right step through them, wrapping at the ends.
public enum GameOptionsValues {
    public static let rumbleStrengthCount = 4
    public static let renderScaleStops = Array(stride(from: 50, through: 100, by: 5))

    public static func consoleModeLabel(docked: Bool) -> String {
        docked ? "Docked" : "Handheld"
    }

    public static func renderScalePercent(_ scale: Double) -> Int {
        Int((scale * 100).rounded())
    }

    public static func renderScaleLabel(_ scale: Double) -> String {
        "\(renderScalePercent(scale))%"
    }

    /// The next 5% stop in the direction, wrapping (100% forward goes to 50%, 50% back to 100%).
    public static func steppedRenderScale(_ scale: Double, by delta: Int) -> Double {
        let percent = renderScalePercent(scale)
        let next: Int
        if delta > 0 {
            next = renderScaleStops.first { $0 > percent } ?? renderScaleStops[0]
        } else {
            next = renderScaleStops.last { $0 < percent } ?? renderScaleStops[renderScaleStops.count - 1]
        }
        return Double(next) / 100
    }

    public static func steppedRumbleStrength(_ gain: Int, by delta: Int) -> Int {
        let count = rumbleStrengthCount
        return ((gain + delta) % count + count) % count
    }

    /// Steps a list index with wrapping. No current index (an unknown value) starts at the first item.
    public static func steppedIndex(_ index: Int?, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        guard let index else { return 0 }
        return ((index + delta) % count + count) % count
    }
}
