#!/usr/bin/env python3
"""Exercise the review regressions without opening the app or touching player data.

Compiles the actual store/loader and focus/menu methods. Replaces only their
surrounding UI state and external services; Core readers use generated files.
Run after swift test, like run_notices.py.
"""
import os
import re
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
from products import BIN


def type_source(path):
    """A type's source split over `Name.swift` and its `Name+Part.swift` extensions (conventions.md)."""
    main = ROOT / path
    return ''.join(p.read_text() for p in [main] + sorted(main.parent.glob(main.stem + '+*.swift')))


def find(source, signature):
    """A member's start; a member made internal by a split is found without its old `private `."""
    if signature in source:
        return source.index(signature)
    return source.index(signature.replace('private ', '', 1))


def declaration(path, signature):
    source = type_source(path)
    start = find(source, signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


def binary_kv(entries):
    data = bytearray()
    for key, value in entries:
        data.append(0 if isinstance(value, list) else 2 if isinstance(value, int) else 1)
        data.extend(key.encode() + b'\0')
        if isinstance(value, list):
            data.extend(binary_kv(value))
        elif isinstance(value, int):
            data.extend(struct.pack('<i', value))
        else:
            data.extend(value.encode() + b'\0')
    data.append(8)
    return data


host = r'''
import Foundation
import Combine
import NXLibraryCore
import ArcanePorting

@MainActor var failures = 0
@MainActor func require(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { failures += 1; print("FAIL: " + message) }
}

// Only external enrichment is replaced: no network or player cache writes.
actor SteamMetadataService {
    static let shared = SteamMetadataService()
    func achievementPercents(appID: UInt32) -> [String: Double]? { [:] }
}
@MainActor final class ArtworkStore {
    enum Kind { case hero, logo }
    func cachedURL(titleID: String, kind: Kind) -> URL? { nil }
    func fetch(titleID: String, remoteURL: URL?, kind: Kind) async -> URL? { nil }
}
struct ArtworkPicks {
    static let shared = Self()
    func url(titleID: String, slot: ArtworkSlot) -> URL? { nil }
}
@MainActor enum OnlineArtwork {
    static var platforms: [CriticRatingQuery.Platform] = []
    static func find(names: [String], slot: ArtworkSlot? = nil,
                     platform: CriticRatingQuery.Platform = .switch) async -> [ArtworkCandidate] {
        platforms.append(platform)
        return []
    }
}

struct SpotlightPageModel { var links = [1]; var more: [Int] = [] }
@MainActor final class ModsHost {
    var localMods: Int?
    var game: PortedGame?
    var reloads: [UUID] = []
    func reload(_ game: PortedGame, viewModel: ViewModel) {
        self.game = game
        reloads.append(game.id)
    }
    func stop() {}
    func clearGame() { game = nil }
}
struct UnifiedHubGame: Equatable {
    let id: UUID
    let title: String
    var playable: Bool = true
}
enum PlayedGame: Equatable {
    case nxnative(PortedGame)
    case steam(CatalogGame)
    case windows(UnifiedHubGame)
}
@MainActor final class GamePortConsoleModel {
    struct LaunchState { var isLaunching = false }
    struct PlayRoute { let isPlayable: Bool }
    static let shared = GamePortConsoleModel()
    var busy: String? = nil
    var launchState = LaunchState()
    func playRoute(for game: UnifiedHubGame) -> PlayRoute { PlayRoute(isPlayable: game.playable) }
}
@MainActor final class ViewModel {
    var spotlight = SpotlightState(focus: .actions)
    var showSetupCheck = false
    var isGameOptionsOpen = false
    var alertMessage: String?
    var gameToClose: Int?
    var gameToRemove: Int?
    var launchOverlay: Int?
    var launchDismissRequests = 0
    var isBuilding = false
    var catalogBuildRecoveries: [Int] = []
    var libraryGames: [PortedGame] = []
    var visibleCatalogGames: [CatalogGame] = []
    var visibleWindowsGames: [UUID: UnifiedHubGame] = [:]
    var librarySelection = LibrarySelectionState()
    var playSessionStore: (any PlayHistory)? = nil
    var router: Router? = nil
    var usesFocusedGameLookup = false
    var currentFocusedCatalogGame: CatalogGame?
    var currentFocusedWindowsGame: UnifiedHubGame?
    var currentFocusedGame: PortedGame? { currentFocusedCatalogGame?.nxnativeGame }
    // ACTUAL_FOCUSED_GAME
    var currentFocusedPlayedGame: PlayedGame? {
        if usesFocusedGameLookup {
            return focusedGame(for: router?.route, windowsGames: visibleWindowsGames)
        }
        if let catalog = currentFocusedCatalogGame {
            if let native = catalog.nxnativeGame { return .nxnative(native) }
            if catalog.integration == .steam { return .steam(catalog) }
        }
        return currentFocusedWindowsGame.map(PlayedGame.windows)
    }
    func requestLaunchOverlayDismiss() { launchDismissRequests += 1 }
}
@MainActor final class SoundEffectService {
    enum Cue { case focus }
    static let shared = SoundEffectService()
    var count = 0
    func play(_ cue: Cue) { count += 1 }
}
@MainActor final class ScrollHost {
    let viewModel = ViewModel()
    var currentPage: SpotlightPageModel? = SpotlightPageModel()
    var screenshotCount = 0
    var selectedAchievements: Int? = 1
    var selectedGame: PortedGame?
    let modsHost = ModsHost()
    var scroll: Double = -200
    var holdScroll = false
    func offset(for area: SpotlightFocusArea) -> Double {
        [.pills: 0, .strip: -100, .achievements: -200, .actions: -300, .mods: -400, .more: -500][area]!
    }
    func mutate(_ change: (inout SpotlightState) -> Void) { change(&viewModel.spotlight) }
    func settle() { settleFocusOnScroll() }
    // ACTUAL_SCROLL
    // ACTUAL_MODS_RELOAD
}

@MainActor final class RowGlideHost {
    let viewModel = ViewModel()
    let items: [SpotlightItem] = [.card(.collection), .card(.surprise)]
    func mutate(_ change: (inout SpotlightState) -> Void) { change(&viewModel.spotlight) }
    // ACTUAL_ROW_GLIDE
}

enum LaunchCoverTrace { static func event(_ message: String) {} }
@MainActor final class CoverHandoffHost {
    struct LaunchScreen { let gameID: UUID }
    struct State { let generation: Int; var phase: SteamPlayState.Phase }
    final class SteamClient {
        var isHidden = false
        var hides = 0
        func hide() { hides += 1; isHidden = true }
    }
    static let steamApplication: SteamClient? = SteamClient()
    private static func showSteam() { steamApplication?.isHidden = false }
    var states: [UUID: State] = [:]
    var launchScreen: LaunchScreen?
    var backgrounds: [UUID: Bool] = [:]
    var late: Set<UUID> = []
    private var patience: [UUID: TimeInterval] = [:]
    private var pendingHandOff: PendingHandOff?
    private var handOffDeadline: Task<Void, Never>?
    private static let coverWait: UInt64 = 30_000_000
    // ACTUAL_PENDING_HANDOFF
    // ACTUAL_PREPARE_HANDOFF
    // ACTUAL_COVER_PREPARED
    // ACTUAL_SUBMIT_HANDOFF
    // ACTUAL_FOLLOW_BACKGROUND
    private func phase(ofID id: UUID) -> SteamPlayState.Phase { states[id]?.phase ?? .idle }
    private func followLaunchScreen(now: Date) {}
    func observe(at now: Date) { followBackground(now: now) }
    func prepare(_ id: UUID, send: @escaping () -> Void) {
        states[id] = .init(generation: 1, phase: .starting(since: Date()))
        prepareHandOff(for: id, generation: 1, send: send)
    }

    func waitForCoverDeadline() async {
        await handOffDeadline?.value
    }
}

@MainActor final class PlayFastPathHost {
    struct NSRunningApplication {
        static var byPID: [Int32: NSRunningApplication] = [:]
        let isTerminated: Bool
        let bundleURL: URL?
        let executableURL: URL?

        init(isTerminated: Bool = false, bundleURL: URL?, executableURL: URL?) {
            self.isTerminated = isTerminated
            self.bundleURL = bundleURL
            self.executableURL = executableURL
        }

        init?(processIdentifier pid: Int32) {
            guard let app = Self.byPID[pid] else { return nil }
            self = app
        }
    }
    struct SessionSummary {
        let gameID: UUID
        init?(session: Int, game: CatalogGame, total: TimeInterval) { self.gameID = game.id }
    }
    final class PlaySessionStore {
        var endedGameIDs: [UUID] = []
        func end(gameID: UUID) -> [Int] { endedGameIDs.append(gameID); return [1] }
        func totalDuration(for gameID: UUID) -> TimeInterval { 60 }
    }
    @MainActor final class SteamPlaytimeCoordinator {
        static let shared = SteamPlaytimeCoordinator()
        var endedCount = 0
        func sessionEnded() { endedCount += 1 }
    }
    var states: [UUID: SteamPlayState] = [:]
    var resolutionCache = SteamPlayResolutionCache()
    var sessions: PlaySessionStore? = PlaySessionStore()
    var endedSession: SessionSummary?
    var endedGameIDs: [UUID] = []
    var followBackgroundCount = 0
    private func gameEnded(_ id: UUID) { endedGameIDs.append(id) }
    private func followBackground() { followBackgroundCount += 1 }
    // ACTUAL_RECONCILE_BEFORE_PLAY
    func playDecision(for game: CatalogGame, target: CatalogLaunchTarget, now: Date) -> SteamPlayState.Request {
        reconcileRunningPIDBeforePlay(for: game)
        var state = states[game.id] ?? SteamPlayState()
        let request = state.requestPlay(target: target, clientAvailable: true, now: now)
        states[game.id] = state
        return request
    }
}

final class Router {
    var route = AppRoute.library
    var isScreenshotViewerOpen = false
    var isSearchPresented = false
    var isMenuPresented = false
    func openSettings(_ section: SettingsSection) { route = .settings(section) }
}
final class WindowState { var attachedSheet: Int?; var isSheet = false }
final class ApplicationState {
    var modalWindow: Int?
    var keyWindow: WindowState?
    var mainWindow: WindowState?
}
let NSApp = ApplicationState()
final class NativeMenus { var isTracking = false }
@MainActor final class GameControllerService {
    static let shared = GameControllerService()
    var onAction: ((GamepadAction) -> Void)?
}
@MainActor final class InputRecorder { var actions: [GamepadAction] = [] }
// ACTUAL_ACTION_NAMES
@MainActor struct SteamPlayCoordinator {
    static let shared = Self()
    func canPlay(_ game: CatalogGame) -> Bool { true }
}
// ACTUAL_AVAILABILITY_TYPE
@MainActor final class MenuHost {
    let router = Router()
    let viewModel = ViewModel()
    let nativeMenus = NativeMenus()
    var isCloseGameOpen = false
    var showsWelcome = false
    var showsSettingsNotice = false
    var showsInstallFailure = false
    var showsUpdateOffer = false
    var showsSteamDownloadOverlay = false
    var dialogActions: [GamepadAction] = []
    var isHomeRoute: Bool { router.route == .library || router.route == .collection }
    func availability() -> NativeMenuAvailability { nativeMenuAvailability }
    func connectController() {
        let viewModel = viewModel
        let router = router
        // ACTUAL_CONTROLLER
    }
    func settingsNoticeInput(_ action: GamepadAction) { dialogActions.append(action) }
    func installFailureInput(_ action: GamepadAction) { dialogActions.append(action) }
    func closeGameInput(_ action: GamepadAction) { dialogActions.append(action) }
    func removeGameInput(_ action: GamepadAction) { dialogActions.append(action) }
    func updateOfferInput(_ action: GamepadAction) { dialogActions.append(action) }
    func menuInput(_ action: GamepadAction) { dialogActions.append(action) }
    // ACTUAL_DIALOG
    // ACTUAL_MENU
}

@main struct Check {
    @MainActor static func main() async {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = SteamAchievementsStore()
        store.load(appID: 42, language: "english")
        store.setSources([.init(integration: .steam, isEnabled: true, rootURL: root)])
        for _ in 0..<200 where store.summaries[42] == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(store.summaries[42]?.total == 1,
                "Selection requested before Steam sources must load when the source arrives")
        store.stop()

        for title in ["0100000000000001", "0400000000000001"] {
            let game = PortedGame(name: "Generated fixture", url: root.appendingPathComponent(title + ".app"),
                                  platform: .macApp, sizeBytes: 1, modificationDate: Date(), titleId: title)
            _ = await GameArtLoader.shared.logo(for: game, metadata: nil, artwork: ArtworkStore(), personalizations: .empty)
        }
        require(OnlineArtwork.platforms == [.switch, .switch2], "Automatic logo search must use each game's console")

        let scroll = ScrollHost()
        scroll.settle()
        require(scroll.viewModel.spotlight.focus == .achievements, "Wheel settling must reach the visible achievements card")
        let cues = SoundEffectService.shared.count
        scroll.settle()
        require(SoundEffectService.shared.count == cues, "Settling on the focused card must not play another focus cue")
        scroll.selectedAchievements = nil
        scroll.settle()
        require(scroll.viewModel.spotlight.focus == .actions, "A missing achievements card must not take focus")

        let menu = MenuHost()
        menu.viewModel.currentFocusedCatalogGame = .init(nxnative: PortedGame(name: "Fixture", url: root.appendingPathComponent("Game.app"),
            platform: .macApp, sizeBytes: 1, modificationDate: Date()))
        require(menu.availability().details, "Details must remain available for the selected game")
        let firstModsGame = menu.viewModel.currentFocusedGame!
        let nextModsGame = PortedGame(name: "Next fixture", url: root.appendingPathComponent("Next.app"),
                                      platform: .macApp, sizeBytes: 1, modificationDate: Date())
        scroll.selectedGame = firstModsGame
        scroll.reloadMods()
        scroll.viewModel.spotlight.focus = .row
        scroll.selectedGame = nextModsGame
        scroll.reloadMods()
        require(scroll.modsHost.reloads == [firstModsGame.id] && scroll.modsHost.game == nil,
                "Switching games on the Spotlight row must clear the old Mods band without reading the next one")
        scroll.viewModel.spotlight.focus = .pills
        scroll.reloadMods()
        require(scroll.modsHost.reloads == [firstModsGame.id, nextModsGame.id],
                "The selected game's Mods band must load once the game page is open")

        let row = RowGlideHost()
        row.viewModel.spotlight = SpotlightState(selectedKey: row.items[0].key)
        require(row.handleRowGlide(.navigateRight), "The row must handle Right using only the row items")
        require(row.viewModel.spotlight.selectedKey == row.items[1].key, "Right selects the next tile")
        let rowCues = SoundEffectService.shared.count
        require(row.handleRowGlide(.navigateRight) && SoundEffectService.shared.count == rowCues,
                "Right at the row's edge is handled without playing a move cue")
        row.viewModel.spotlight.focus = .pills
        require(!row.handleRowGlide(.navigateLeft), "Page focus continues to use page navigation")

        let handoff = CoverHandoffHost()
        let pending = UUID()
        var handoffs = 0
        handoff.prepare(pending) { handoffs += 1 }
        require(handoff.launchScreen?.gameID == pending && handoffs == 0,
                "Steam must wait for the cover while its state is being published")
        handoff.launchCoverPrepared(for: UUID())
        require(handoffs == 0, "Another cover cannot release this launch")
        handoff.launchCoverPrepared(for: pending)
        handoff.launchCoverPrepared(for: pending)
        require(handoffs == 1, "The current cover releases Steam exactly once")
        handoff.prepare(pending) { handoffs += 1 }
        handoff.states[pending]?.phase = .idle
        handoff.launchCoverPrepared(for: pending)
        require(handoffs == 1, "Closing the launch state must prevent a stale cover from sending Play")
        handoff.prepare(pending) { handoffs += 1 }
        // The deadline task starts when the main actor schedules it.
        await handoff.waitForCoverDeadline()
        require(handoffs == 2, "Without a visible cover the deadline still lets Play proceed")

        let steam = CoverHandoffHost.steamApplication!
        let start = Date(timeIntervalSince1970: 1_000)
        handoff.states[pending]?.phase = .starting(since: start)
        handoff.backgrounds[pending] = true
        for attempt in 1...10 {
            steam.isHidden = false // Steam reappears while processing Play.
            handoff.observe(at: start.addingTimeInterval(Double(attempt) / 5))
        }
        require(steam.hides == 0 && !steam.isHidden,
                "Startup must let the cover handle Steam coming forward without hiding Steam")
        steam.isHidden = true
        handoff.observe(at: start.addingTimeInterval(16))
        require(handoff.late.contains(pending) && !steam.isHidden,
                "A stalled launch must still show Steam after the wait")

        let fastPath = PlayFastPathHost()
        let steamGame = CatalogGame(steam: .init(appID: 570, name: "Fixture Steam Game"))
        let gameBundle = root.appendingPathComponent("Game.app")
        let gameExec = gameBundle.appendingPathComponent("Contents/MacOS/Game")
        let helperExec = gameBundle.appendingPathComponent("Contents/MacOS/CrashReporter")
        let safariBundle = root.appendingPathComponent("Safari.app")
        let safariExec = safariBundle.appendingPathComponent("Contents/MacOS/Safari")
        let gameProc = NativeProcessObservation(pid: 42, bundleURL: gameBundle, executableURL: gameExec)
        let rawTarget = SteamPlayRawTarget(gameID: steamGame.id, bundleURL: gameBundle, executableURL: gameExec)
        let initialSnapshot = SteamPlayResolutionCache().resolve(
            rawProcesses: [gameProc],
            rawTargets: [steamGame.id: rawTarget]
        )
        fastPath.resolutionCache = initialSnapshot.cache
        var runningState = SteamPlayState()
        require(runningState.observe(initialSnapshot.processIndex, target: initialSnapshot.targets[steamGame.id], now: start) == .started(pid: 42),
                "Steam game must enter running state before Play fast-path checks")
        fastPath.states[steamGame.id] = runningState

        // Live matching app at PID 42 resumes without ending the session.
        PlayFastPathHost.NSRunningApplication.byPID = [
            42: .init(isTerminated: false, bundleURL: gameBundle, executableURL: gameExec)
        ]
        require(fastPath.playDecision(for: steamGame, target: .steam(appID: 570), now: start.addingTimeInterval(5)) == .resume(pid: 42),
                "Play must resume when the active PID still matches the running game's bundle and executable")
        require(fastPath.sessions?.endedGameIDs.isEmpty == true && fastPath.endedGameIDs.isEmpty,
                "Matching live PID must keep the running Steam session alive")

        // Recycled PID 42 now belongs to a live unrelated app: Play must end the stale session and hand off, never .resume.
        PlayFastPathHost.NSRunningApplication.byPID = [
            42: .init(isTerminated: false, bundleURL: safariBundle, executableURL: safariExec)
        ]
        require(fastPath.playDecision(for: steamGame, target: .steam(appID: 570), now: start.addingTimeInterval(10)) == .handOff(URL(string: "steam://run/570")!, generation: 1),
                "Play must not resume an unrelated live app that reused the old game's PID")
        require(fastPath.sessions?.endedGameIDs == [steamGame.id]
                && fastPath.endedSession?.gameID == steamGame.id
                && fastPath.endedGameIDs == [steamGame.id]
                && PlayFastPathHost.SteamPlaytimeCoordinator.shared.endedCount == 1
                && fastPath.followBackgroundCount == 1,
                "Recycled PID on Play must end the stale Steam session immediately")

        // Recycled PID 42 belonging to a different executable in the same bundle must also end the session, never .resume.
        fastPath.states[steamGame.id] = runningState
        PlayFastPathHost.NSRunningApplication.byPID = [
            42: .init(isTerminated: false, bundleURL: gameBundle, executableURL: helperExec)
        ]
        require(fastPath.playDecision(for: steamGame, target: .steam(appID: 570), now: start.addingTimeInterval(20)) == .handOff(URL(string: "steam://run/570")!, generation: 1),
                "Play must not resume a same-bundle helper executable that reused the old game's PID")
        require(fastPath.sessions?.endedGameIDs.count == 2,
                "Same-bundle helper reusing the PID must end the stale Steam session")

        // Terminated PID 42 must end the session and hand off a fresh launch.
        fastPath.states[steamGame.id] = runningState
        PlayFastPathHost.NSRunningApplication.byPID = [
            42: .init(isTerminated: true, bundleURL: gameBundle, executableURL: gameExec)
        ]
        require(fastPath.playDecision(for: steamGame, target: .steam(appID: 570), now: start.addingTimeInterval(30)) == .handOff(URL(string: "steam://run/570")!, generation: 1),
                "Terminated PID on Play must end the stale session and hand off a new launch")
        require(fastPath.sessions?.endedGameIDs.count == 3,
                "Terminated PID must record the ended Steam session")
        PlayFastPathHost.NSRunningApplication.byPID = [:]
        let overlays: [(MenuHost, Bool) -> Void] = [
            { $0.router.isSearchPresented = $1 }, { $0.router.isScreenshotViewerOpen = $1 },
            { $0.viewModel.isGameOptionsOpen = $1 }, { $0.router.isMenuPresented = $1 },
            { $0.viewModel.showSetupCheck = $1 },
            { $0.isCloseGameOpen = $1 }, { $0.viewModel.launchOverlay = $1 ? 1 : nil }
        ]
        for (index, overlay) in overlays.enumerated() {
            overlay(menu, true)
            require(!menu.availability().details, "Details must be disabled under overlay \(index)")
            overlay(menu, false)
        }
        menu.viewModel.currentFocusedCatalogGame = .init(steam: .init(appID: 42, name: "Fixture"))
        require(menu.availability().details, "Steam Details must remain available in Spotlight")
        menu.router.route = .collection
        require(menu.availability().details, "Steam Details must hand off to Spotlight from Collection")
        menu.viewModel.currentFocusedCatalogGame = nil
        menu.viewModel.currentFocusedWindowsGame = UnifiedHubGame(id: UUID(), title: "Windows Fixture", playable: true)
        menu.router.route = .library
        let winSpotlight = menu.availability()
        require(winSpotlight.play && winSpotlight.details && winSpotlight.options,
                "Windows games must enable Play, Details, and Game Options on Spotlight")
        menu.router.route = .collection
        let winCollection = menu.availability()
        require(winCollection.play && winCollection.details && winCollection.options,
                "Windows games must enable Play, Details, and Game Options on Collection")
        menu.viewModel.currentFocusedWindowsGame = UnifiedHubGame(id: UUID(), title: "Unplayable Windows Fixture", playable: false)
        let unplayableWin = menu.availability()
        require(!unplayableWin.play && unplayableWin.details && unplayableWin.options,
                "Unplayable Windows games must disable Play while keeping Details and Game Options enabled")
        menu.viewModel.currentFocusedWindowsGame = nil

        let collectionMenu = MenuHost()
        collectionMenu.viewModel.router = collectionMenu.router
        collectionMenu.viewModel.usesFocusedGameLookup = true
        let nxFixture = PortedGame(name: "Switch Fixture", url: root.appendingPathComponent("Switch.app"),
                                   platform: .macApp, sizeBytes: 1, modificationDate: Date())
        let steamFixture = CatalogGame(steam: .init(appID: 99, name: "Steam Fixture"))
        collectionMenu.viewModel.libraryGames = [nxFixture]
        collectionMenu.viewModel.visibleCatalogGames = [.init(nxnative: nxFixture), steamFixture]
        collectionMenu.router.route = .collection
        collectionMenu.viewModel.librarySelection = LibrarySelectionState(selectedGameID: steamFixture.id)
        _ = collectionMenu.viewModel.librarySelection.reconcileCatalog(
            with: collectionMenu.viewModel.visibleCatalogGames, history: NoPlayHistory())
        let activeCollection = collectionMenu.availability()
        require(activeCollection.play && activeCollection.details && activeCollection.options,
                "Active Collection selection must enable Play, Details, and Game Options")
        collectionMenu.viewModel.librarySelection.query.filter = .favorites
        let preReconcileEmpty = collectionMenu.availability()
        require(!preReconcileEmpty.play && !preReconcileEmpty.details && !preReconcileEmpty.options,
                "Filtering an active Collection selection to zero must disable Play, Details, and Game Options immediately")
        _ = collectionMenu.viewModel.librarySelection.reconcileCatalog(
            with: collectionMenu.viewModel.visibleCatalogGames, history: NoPlayHistory())
        let emptyCollection = collectionMenu.availability()
        require(collectionMenu.viewModel.librarySelection.selectedGameID == nil
                && !emptyCollection.play && !emptyCollection.details && !emptyCollection.options,
                "Empty Collection filter must clear selection and keep Play, Details, and Game Options disabled")
        collectionMenu.viewModel.librarySelection.query.filter = .all
        _ = collectionMenu.viewModel.librarySelection.reconcileCatalog(
            with: collectionMenu.viewModel.visibleCatalogGames, history: NoPlayHistory(), preferredGameID: nil)
        let restoredCollection = collectionMenu.availability()
        require(collectionMenu.viewModel.librarySelection.selectedGameID == steamFixture.id
                && restoredCollection.play && restoredCollection.details && restoredCollection.options,
                "Clearing the Collection filter must return to the previous selection and re-enable Play, Details, and Game Options")
        let winFixture = UnifiedHubGame(id: UUID(), title: "Windows Filter Fixture", playable: true)
        collectionMenu.viewModel.visibleWindowsGames = [winFixture.id: winFixture]
        collectionMenu.viewModel.librarySelection = LibrarySelectionState(selectedGameID: winFixture.id)
        let activeWinCollection = collectionMenu.availability()
        require(activeWinCollection.play && activeWinCollection.details && activeWinCollection.options,
                "Active Windows Collection selection must enable Play, Details, and Game Options")
        collectionMenu.viewModel.librarySelection.query.filter = .favorites
        collectionMenu.viewModel.visibleWindowsGames = [:]
        let emptyWinCollection = collectionMenu.availability()
        require(!emptyWinCollection.play && !emptyWinCollection.details && !emptyWinCollection.options,
                "Filtering an active Windows Collection selection to zero must disable Play, Details, and Game Options")

        let input = MenuHost()
        input.connectController()
        let received = InputRecorder()
        let watch = NotificationCenter.default.addObserver(forName: .nxSpotlightGamepadAction,
                                                           object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                if let action = note.object as? GamepadAction { received.actions.append(action) }
            }
        }
        defer { NotificationCenter.default.removeObserver(watch); GameControllerService.shared.onAction = nil }
        GameControllerService.shared.onAction?(.confirm)
        require(received.actions == [.confirm], "An uncovered library must receive controller actions")
        received.actions = []
        let blockers: [(String, (Bool) -> Void)] = [
            ("pending alert", { input.viewModel.alertMessage = $0 ? "Fixture alert" : nil }),
            ("modal dialog", { NSApp.modalWindow = $0 ? 1 : nil }),
            ("key sheet", { NSApp.keyWindow = $0 ? WindowState() : nil; NSApp.keyWindow?.isSheet = $0 }),
            ("sheet on key window", { NSApp.keyWindow = $0 ? WindowState() : nil; NSApp.keyWindow?.attachedSheet = $0 ? 1 : nil }),
            ("sheet on main window, no key window", { NSApp.mainWindow = $0 ? WindowState() : nil; NSApp.mainWindow?.attachedSheet = $0 ? 1 : nil }),
            ("native menu", { input.nativeMenus.isTracking = $0 })
        ]
        for (name, block) in blockers {
            block(true)
            for action: GamepadAction in [.navigateRight, .confirm, .cancel, .menu, .menuHold] {
                GameControllerService.shared.onAction?(action)
            }
            require(received.actions.isEmpty && input.router.route == .library && !input.router.isMenuPresented,
                    "Controller must not navigate or launch underneath \(name)")
            if name != "native menu" {
                require(!input.availability().general, "Native menu commands must yield to \(name)")
            }
            // An internal update confirmation is also below the native window.
            input.showsUpdateOffer = true
            input.isCloseGameOpen = true
            GameControllerService.shared.onAction?(.confirm)
            require(input.dialogActions.isEmpty, "The update dialog must not receive input underneath \(name)")
            input.showsUpdateOffer = false
            input.isCloseGameOpen = false
            block(false)
            input.router.route = .library
            input.router.isMenuPresented = false
            received.actions = []
            GameControllerService.shared.onAction?(.navigateLeft)
            require(received.actions == [.navigateLeft], "Closing \(name) must restore fresh input without replaying blocked actions")
            received.actions = []
            input.dialogActions = []
        }
        input.showsUpdateOffer = true
        input.isCloseGameOpen = true
        GameControllerService.shared.onAction?(.confirm)
        require(input.dialogActions == [.confirm] && received.actions.isEmpty,
                "An internal update dialog must still receive input when no native window is open")
        input.dialogActions = []
        input.viewModel.launchOverlay = 1
        for action: GamepadAction in [.navigateLeft, .navigateRight, .navigateUp, .navigateDown,
                                      .confirm, .secondaryAction, .contextAction, .tabPrevious,
                                      .tabNext, .menu, .menuHold] {
            GameControllerService.shared.onAction?(action)
        }
        require(received.actions.isEmpty && input.dialogActions.isEmpty
                && input.router.route == .library && !input.router.isMenuPresented
                && input.viewModel.launchDismissRequests == 0,
                "Launch cover must drop all non-cancel controller actions before screens and shell modals")
        GameControllerService.shared.onAction?(.cancel)
        require(input.viewModel.launchDismissRequests == 1 && received.actions.isEmpty && input.dialogActions.isEmpty,
                "Controller cancel while launch cover is visible must request launch cover dismissal only")
        input.viewModel.launchOverlay = nil
        input.showsUpdateOffer = false
        input.isCloseGameOpen = false
        if failures > 0 { exit(1) }
        print("Actual app review checks passed: achievement startup, logo platform, wheel focus, Mods reads, Steam launch, native dialogs and input routing.")
    }
}
'''

host = host.replace('// ACTUAL_SCROLL', declaration(
    'Sources/NXLibrary/Views/Spotlight/SpotlightView+Input.swift', '    private func settleFocusOnScroll()'))
host = host.replace('// ACTUAL_MODS_RELOAD', declaration(
    'Sources/NXLibrary/Views/Spotlight/SpotlightView.swift', '    func reloadMods()'))
host = host.replace('// ACTUAL_ROW_GLIDE', declaration(
    'Sources/NXLibrary/Views/Spotlight/SpotlightView+Input.swift', '    func handleRowGlide('))
coordinator = 'Sources/NXLibrary/Services/SteamPlayCoordinator.swift'
for marker, signature in (
    ('// ACTUAL_PENDING_HANDOFF', '    private struct PendingHandOff'),
    ('// ACTUAL_PREPARE_HANDOFF', '    private func prepareHandOff('),
    ('// ACTUAL_COVER_PREPARED', '    func launchCoverPrepared('),
    ('// ACTUAL_SUBMIT_HANDOFF', '    private func submitHandOff('),
    ('// ACTUAL_FOLLOW_BACKGROUND', '    private func followBackground('),
    ('// ACTUAL_RECONCILE_BEFORE_PLAY', '    private func reconcileRunningPIDBeforePlay('),
):
    host = host.replace(marker, declaration(coordinator, signature))
host = host.replace('// ACTUAL_AVAILABILITY_TYPE', declaration(
    'Sources/NXLibrary/Services/NativeMenuCommands.swift', 'struct NativeMenuAvailability'))
host = host.replace('// ACTUAL_FOCUSED_GAME', declaration(
    'Sources/NXLibrary/ViewModels/AppViewModel+Controller.swift', '    func focusedGame('))
host = host.replace('// ACTUAL_MENU', declaration(
    'Sources/NXLibrary/Views/Shell/AppShellView.swift', '    private var nativeMenuAvailability:'))
host = host.replace('// ACTUAL_DIALOG', declaration(
    'Sources/NXLibrary/Views/Shell/AppShellView.swift', '    private var nativeDialogOwnsInput:'))
controller = declaration('Sources/NXLibrary/Views/Shell/AppShellView.swift',
                         '        GameControllerService.shared.onAction =')
host = host.replace('// ACTUAL_CONTROLLER', controller.replace('[weak viewModel, weak router]', '[self, weak viewModel, weak router]'))
names = sorted(set(re.findall(r'name: \.(nx\w+)', controller)))
host = host.replace('// ACTUAL_ACTION_NAMES', 'extension Notification.Name {\n' + '\n'.join(
    f'    static let {name} = Notification.Name("{name}")' for name in names) + '\n}')

with tempfile.TemporaryDirectory(prefix='catalog-review-check-') as folder:
    scratch = Path(folder)
    (scratch / 'config').mkdir()
    (scratch / 'config/loginusers.vdf').write_text('"users" { "76561197960265735" { "MostRecent" "1" } }')
    stats = scratch / 'appcache/stats'
    stats.mkdir(parents=True)
    schema = [('42', [('stats', [('1', [('bits', [('0', [
        ('name', 'FIRST'), ('display', [('name', [('english', 'First')])])])])])])])]
    (stats / 'UserGameStatsSchema_42.bin').write_bytes(binary_kv(schema))
    (stats / 'UserGameStats_7_42.bin').write_bytes(binary_kv([('cache', [('1', [('AchievementTimes', [('0', 10)])])])]))
    swift = scratch / 'check.swift'
    swift.write_text(host)
    executable = scratch / 'check'
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(swift),
                    str(ROOT / 'Sources/NXLibrary/Services/SteamAchievementsStore.swift'),
                    str(ROOT / 'Sources/NXLibrary/Views/Spotlight/GameArtLoader.swift'),
                    str(ROOT / 'Sources/NXLibrary/Models/GamepadType.swift'),
                    str(BIN / 'NXLibraryCore.o'), str(BIN / 'ArcanePorting.o'), '-o', str(executable)], cwd=ROOT, check=True)
    subprocess.run([str(executable), str(scratch)], check=True,
                   env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)))
