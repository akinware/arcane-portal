import AppKit
import Foundation
import GamePortKit
import NXLibraryCore
import Observation
import SwiftUI

/// A user-facing error scoped to one Windows game or GamePort profile on Spotlight,
/// with explicit Dismiss and optional Retry actions.
struct GamePortGameError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let retryTitle: String
    let retry: (@MainActor () -> Void)?
    let occurredAt = Date()

    init(title: String, message: String, retryTitle: String = "Retry", retry: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.message = message
        self.retryTitle = retryTitle
        self.retry = retry
    }
}

/// Cached `plays.json` records for one profile, populated off `@MainActor`.
struct PlaySessionCacheEntry: @unchecked Sendable {
    let modified: Date
    let sessions: [PlayRecord]
}

/// Immutable playtime snapshot computed off `@MainActor` for `refreshPlaytime()` and `refresh()`.
struct GamePortPlaytimeSnapshot: @unchecked Sendable {
    let windowsSteamPlaytime: [Int: LauncherPlaytime]
    let highballPlaytime: [String: LauncherPlaytime]
    let playSessionCache: [String: PlaySessionCacheEntry]
}

/// Immutable full refresh snapshot computed off `@MainActor` and published atomically on `@MainActor`.
struct GamePortRefreshSnapshot: @unchecked Sendable {
    let resolvedPaths: Paths
    let storageOffline: URL?
    let storageInfo: StorageInfo
    let checks: [GamePort.Check]
    let installedEngines: [InstalledEngine]
    let engineCatalog: [EngineCatalogEntry]
    let recipes: [Recipe]
    let profiles: [Profile]
    let profilesByRecipe: [String: Profile]
    let labResultsByProfile: [String: [LabResult]]
    let gptkAccepted: Bool
    let telemetryEnabled: Bool
    let steamBase: SteamBase.Stamp?
    let x87Installed: Bool
    let x87Version: String?
    let aarchxInstalled: Bool
    let aarchxVersion: String?
    let bridgeStatus: SteamBridgeStatus
    let crossOverInstallation: CrossOverInstallation?
    let crossOverGames: [CrossOverBottleLaunchItem]
    let epicInstalled: Bool
    let epicSignedIn: Bool
    let gogInstalled: Bool
    let gogSignedIn: Bool
    let storefrontGames: [StorefrontGame]
    let externalEnv: ExternalEnvironment
    let matchedOwnedSteamRecipes: [Recipe]
    let playtime: GamePortPlaytimeSnapshot
    let baseUnifiedGames: [UnifiedHubGame]
    let cachedCommunityVerdicts: [Int: [CommunityVerdict]]?
}

/// Shared bridge connecting Arcane's Console UI to `GamePortKit`.
/// All real operations live in `GamePortKit` so CLI, GamePort.app, and Arcane stay 100% in sync.
@MainActor
@Observable
final class GamePortConsoleModel {
    static let shared = GamePortConsoleModel()

    static let hubFavoritesKey = "GamePort.hubFavorites"
    static let hubHiddenKey = "GamePort.hubHidden"
    static let hubRunnerKey = "GamePort.hubRunner"

    private struct RefreshInput: @unchecked Sendable {
        let gameport: GamePort
        let resolveDefaultPaths: Bool
        let epicLibrary: [StorefrontGame]
        let playSessionCache: [String: PlaySessionCacheEntry]
        let loadCachedVerdicts: Bool
    }

    private struct PlaytimeInput: @unchecked Sendable {
        let gameport: GamePort
        let profiles: [Profile]
        let crossOverGames: [CrossOverBottleLaunchItem]
        let externalEnv: ExternalEnvironment
        let playSessionCache: [String: PlaySessionCacheEntry]
    }

    private struct ResolvedStorage: @unchecked Sendable {
        let paths: Paths
        let offline: URL?
    }

    var gameport: GamePort
    var checks: [GamePort.Check] = []
    var engineCatalog: [EngineCatalogEntry] = []
    var installedEngines: [InstalledEngine] = []
    var recipes: [Recipe] = []
    var profiles: [Profile] = []
    /// The game the Windows games screen should show next time it opens (set by Spotlight's
    /// Options, cleared once the screen has selected it).
    var focusRecipeID: String?
    var steamBase: SteamBase.Stamp?
    /// The chosen GamePort folder when its drive is not connected (the internal folder is used meanwhile).
    var storageOffline: URL?
    /// Populated by the initial background refresh snapshot (nil while checking storage off `@MainActor`).
    var storageInfo: StorageInfo?
    var gptkAccepted = false
    var telemetryEnabled = true
    var x87Installed = false
    var x87Version: String?
    var aarchxInstalled = false
    var aarchxVersion: String?
    var bridgeStatus: SteamBridgeStatus
    var crossOverInstallation: CrossOverInstallation?
    var crossOverGames: [CrossOverBottleLaunchItem] = []
    var epicInstalled = false
    var epicSignedIn = false
    var epicAccount: String?
    var gogInstalled = false
    var gogSignedIn = false
    var storefrontGames: [StorefrontGame] = []
    var epicLibrary: [StorefrontGame] = []
    var matchedOwnedSteamRecipes: [Recipe] = []
    var unifiedGames: [UnifiedHubGame] = []
    var unifiedGamesByID: [UUID: UnifiedHubGame] = [:]
    var hubFavorites: Set<UUID> = []
    /// Windows games the player hid from Game options: out of Spotlight and search, back from Settings.
    var hubHidden: Set<UUID> = []
    var hubRunners: [String: String] = [:]
    /// Cached base `UnifiedHubGame` list built in the background (with local artwork & depot probes already resolved).
    @ObservationIgnored private var baseUnifiedGames: [UnifiedHubGame] = []
    /// Arcane's play history: the Windows games' own sessions count in their play time and last played.
    @ObservationIgnored weak var playHistory: PlaySessionStore? {
        didSet { rebuildUnifiedGames() }
    }
    /// Steam's count of each game in the Windows Steams GamePort can see (profiles, CrossOver bottles, Highball).
    @ObservationIgnored private var windowsSteamPlaytime: [Int: LauncherPlaytime] = [:]
    /// Highball's own count of its games, by library id.
    @ObservationIgnored private var highballPlaytime: [String: LauncherPlaytime] = [:]
    var externalEnv: ExternalEnvironment = .empty
    var communityVerdicts: [Int: [CommunityVerdict]] = [:]
    var launchState: LaunchState = .idle {
        didSet { revalidateStorageIfNeeded() }
    }
    var busy: String?
    var pendingStorageMove: PendingStorageMove?
    /// Storefront OAuth prompt presented as a Selene overlay in Settings.
    var authPrompt: StorefrontKind?
    var isMovingStorage = false
    var storageMoveProgress: StorageMoveProgress?
    var storageMoveCancelRequested = false
    @ObservationIgnored var storageMoveCancellation: StorageMoveCancellationBox?
    @ObservationIgnored var storageMoveErrorHandler: GamePortSettingsErrorHandler?
    /// Diagnostic console log for Windows Games inspection (never surfaced directly as a Spotlight error).
    var statusLog: [String] = []
    /// Scoped per-game or per-profile Spotlight errors with Dismiss and Retry actions.
    var gameErrors: [GamePortGameErrorKey: GamePortGameError] = [:]
    var steamDownload: SteamDownloadSession? = nil {
        didSet { revalidateStorageIfNeeded() }
    }
    var steamDownloadPresented = false
    /// A Windows game Play handed to Mac Steam, while GamePort watches for it (`startInMacSteam`).
    var macSteamStart: MacSteamStart?
    /// Settings → Keep Steam in the background, mirrored by the shell for Mac Steam's Windows games.
    @ObservationIgnored var keepsSteamInBackground = false
    /// Games Mac Steam did not start this time: Play uses another way for them until Mac Steam is tried again.
    var macSteamStartFailed: Set<Int> = []

    @ObservationIgnored private var profilesByRecipe: [String: Profile] = [:]
    @ObservationIgnored private var labResultsByProfile: [String: [LabResult]] = [:]
    @ObservationIgnored private var playSessionCache: [String: PlaySessionCacheEntry] = [:]
    @ObservationIgnored private var needsInitialStorageResolution = true
    @ObservationIgnored private var needsCachedVerdictsLoad = true
    @ObservationIgnored private var refreshCoordinator: CoalescedSnapshotRefresh<RefreshInput, GamePortRefreshSnapshot>!
    @ObservationIgnored private var playtimeCoordinator: CoalescedSnapshotRefresh<PlaytimeInput, GamePortPlaytimeSnapshot>!
    @ObservationIgnored private var storageResolver = OrderedEventResolver<ResolvedStorage>(priority: .userInitiated)
    @ObservationIgnored private var pendingStorageRevalidation = false
    @ObservationIgnored private var jobContextGeneration: UInt64 = 0
    @ObservationIgnored private var activeJobID: UUID?
    @ObservationIgnored private var launchMonitorTask: Task<Void, Never>?
    @ObservationIgnored var macSteamStartTask: Task<Void, Never>?
    @ObservationIgnored var highballStartTask: Task<Void, Never>?
    @ObservationIgnored private var steamDownloadTask: Task<Void, Never>?
    /// Watchdog that stops the launched game's Wine session if Arcane is force quit.
    @ObservationIgnored private var launchGuard: Process?
    @ObservationIgnored private var lastBridgeLaunch: (title: String, executable: URL, allowVACOverride: Bool, resolve: @Sendable (GamePort, @escaping ProgressHandler) throws -> String)?

    private var currentRootPath: String {
        gameport.paths.root.standardizedFileURL.path
    }

    private static func nonBlockingInitialPaths() -> Paths {
        Paths(root: StoragePreference.anchorDirectory)
    }

    init() {
        let initialPaths = Self.nonBlockingInitialPaths()
        self.gameport = GamePort(paths: initialPaths)
        self.bridgeStatus = SteamBridgeStatus(
            macSteamInstalled: false,
            macSteamRunning: false,
            steamClientDylib: nil,
            steamClientHasX86_64: false,
            overlayDir: initialPaths.tools.appendingPathComponent("steam-bridge", isDirectory: true),
            overlayInstalled: false,
            probeExecutable: initialPaths.tools.appendingPathComponent("steam-bridge/bridge_probe.exe"),
            steamCmdInstalled: false
        )
        let storedFavorites = AppData.preferences.stringArray(forKey: Self.hubFavoritesKey) ?? []
        hubFavorites = Set(storedFavorites.compactMap(UUID.init(uuidString:)))
        let storedHidden = AppData.preferences.stringArray(forKey: Self.hubHiddenKey) ?? []
        hubHidden = Set(storedHidden.compactMap(UUID.init(uuidString:)))
        hubRunners = (AppData.preferences.dictionary(forKey: Self.hubRunnerKey) as? [String: String]) ?? [:]
        let fallbackKit = self.gameport
        let initialRoot = initialPaths.root.standardizedFileURL.path
        self.refreshCoordinator = CoalescedSnapshotRefresh(
            initialRootKey: initialRoot,
            priority: .userInitiated,
            makeInput: { [weak self] in
                guard let self else {
                    return (
                        fallbackKit.paths.root.standardizedFileURL.path,
                        RefreshInput(
                            gameport: fallbackKit,
                            resolveDefaultPaths: false,
                            epicLibrary: [],
                            playSessionCache: [:],
                            loadCachedVerdicts: false
                        )
                    )
                }
                return (
                    self.currentRootPath,
                    RefreshInput(
                        gameport: self.gameport,
                        resolveDefaultPaths: self.needsInitialStorageResolution,
                        epicLibrary: self.epicLibrary,
                        playSessionCache: self.playSessionCache,
                        loadCachedVerdicts: self.needsCachedVerdictsLoad
                    )
                )
            },
            work: { pass in
                Self.buildRefreshSnapshot(input: pass.input)
            },
            apply: { [weak self] snapshot in
                self?.applyRefreshSnapshot(snapshot.output)
            }
        )
        self.playtimeCoordinator = CoalescedSnapshotRefresh(
            initialRootKey: initialRoot,
            priority: .utility,
            makeInput: { [weak self] in
                guard let self else {
                    return (
                        fallbackKit.paths.root.standardizedFileURL.path,
                        PlaytimeInput(
                            gameport: fallbackKit,
                            profiles: [],
                            crossOverGames: [],
                            externalEnv: .empty,
                            playSessionCache: [:]
                        )
                    )
                }
                return (
                    self.currentRootPath,
                    PlaytimeInput(
                        gameport: self.gameport,
                        profiles: self.profiles,
                        crossOverGames: self.crossOverGames,
                        externalEnv: self.externalEnv,
                        playSessionCache: self.playSessionCache
                    )
                )
            },
            work: { pass in
                Self.buildPlaytimeSnapshot(
                    gameport: pass.input.gameport,
                    profiles: pass.input.profiles,
                    crossOverGames: pass.input.crossOverGames,
                    externalEnv: pass.input.externalEnv,
                    existingSessionCache: pass.input.playSessionCache
                )
            },
            apply: { [weak self] snapshot in
                self?.applyPlaytimeSnapshot(snapshot.output)
            }
        )
        // DepotDownloader is a separate process: quitting Arcane must not leave it downloading
        // on its own (a later download of the same game would then fight it for the files).
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let model = GamePortConsoleModel.shared
                model.cancelPendingRefreshes()
                // Windows Steam / the game started from Arcane end with Arcane.
                if let profileID = model.launchState.profileID {
                    model.launchMonitorTask?.cancel()
                    try? model.gameport.stop(profileID)
                }
                model.launchGuard?.terminate()
                guard let s = model.steamDownload, s.isActive else { return }
                model.steamDownloadTask?.cancel()
                let dir = model.gameport.steamDepot.depotDirectory(appID: s.appID)
                model.gameport.steamQRDownloader.tool.stopRunning(directory: dir, timeout: 2)
            }
        }
        // A drive with GamePort's folder (or a Steam library) plugged in or ejected: look again.
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { GamePortConsoleModel.shared.storageMayHaveChanged() }
            }
        }
        // Defer full disk/engine/Steam discovery and cached verdict loading off `@MainActor`
        // so startup layout and Spotlight's entrance animation never block on filesystem I/O.
        Task { @MainActor in
            if await self.refreshAsync() == .published {
                self.refreshCommunityVerdicts()
            }
        }
    }

    func reloadStorage(paths: Paths? = nil, storageOffline: URL? = nil) {
        jobContextGeneration &+= 1
        pendingStorageRevalidation = false
        storageResolver.invalidate()
        needsInitialStorageResolution = false
        needsCachedVerdictsLoad = true
        gameport = paths.map { GamePort(paths: $0) } ?? GamePort()
        if let storageOffline {
            assignIfChanged(\.storageOffline, to: Optional(storageOffline))
        } else if paths != nil {
            assignIfChanged(\.storageOffline, to: nil)
        }
        assignIfChanged(\.communityVerdicts, to: [:])
        playSessionCache = [:]
        let newRoot = currentRootPath
        refreshCoordinator.invalidate(rootKey: newRoot)
        playtimeCoordinator.invalidate(rootKey: newRoot)
        refresh()
        refreshCommunityVerdicts()
    }

    private var isStorageChangeBlocked: Bool {
        if busy != nil || launchState.isLaunching || steamDownload?.isActive == true {
            return true
        }
        if case .running = launchState {
            return true
        }
        return false
    }

    private func revalidateStorageIfNeeded() {
        guard pendingStorageRevalidation, !isStorageChangeBlocked else { return }
        storageMayHaveChanged()
    }

    /// Switches to the chosen folder when its drive came back, or to the internal one when it went away,
    /// and says so. Not while a game or a job runs: their files must not change place under them.
    func storageMayHaveChanged() {
        // Always invalidate any earlier in-flight storage resolution on every new storage notification
        // before checking activity guards so a stale resolution cannot land once activity clears.
        storageResolver.invalidate()
        guard !isStorageChangeBlocked else {
            pendingStorageRevalidation = true
            return
        }
        pendingStorageRevalidation = false
        let previousRoot = currentRootPath
        storageResolver.resolve(
            work: {
                ResolvedStorage(
                    paths: Paths.default(),
                    offline: StoragePreference.offlineRoot()
                )
            },
            deliver: { [weak self] resolved in
                guard let self else { return }
                guard !self.isStorageChangeBlocked else {
                    self.pendingStorageRevalidation = true
                    return
                }
                let wanted = resolved.paths.root.standardizedFileURL.path
                guard wanted != self.currentRootPath, self.currentRootPath == previousRoot else {
                    self.refresh()
                    return
                }
                self.reloadStorage(paths: resolved.paths, storageOffline: resolved.offline)
                if let offline = self.storageOffline {
                    self.say("✗ The drive with your GamePort games is not connected (\(offline.path)). Connect it to play them.")
                } else {
                    self.say("✓ Using your GamePort folder at \(self.gameport.paths.root.path)")
                }
            }
        )
    }

    private func assignIfChanged<T: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<GamePortConsoleModel, T>,
        to value: T
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    private static func checksEqual(_ lhs: [GamePort.Check], _ rhs: [GamePort.Check]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy {
            $0.name == $1.name && $0.ok == $1.ok && $0.detail == $1.detail
        }
    }

    private static func installedEnginesEqual(_ lhs: [InstalledEngine], _ rhs: [InstalledEngine]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy {
            $0.manifest == $1.manifest && $0.root == $1.root
        }
    }

    private static func steamBaseEqual(_ lhs: SteamBase.Stamp?, _ rhs: SteamBase.Stamp?) -> Bool {
        lhs?.engineID == rhs?.engineID && lhs?.builtAt == rhs?.builtAt
    }

    /// Schedules a coalesced background refresh without blocking `@MainActor`.
    func refresh() {
        refreshCoordinator.request()
    }

    /// Schedules a coalesced background refresh and awaits publication of the resulting snapshot.
    @discardableResult
    func refreshAsync() async -> SnapshotRefreshOutcome {
        await refreshCoordinator.requestAsync()
    }

    /// Cancels any active or queued background refresh, storage resolution, and playtime scans
    /// (e.g. on dismissal or quit), discarding late completions and resuming awaiting callers.
    func cancelPendingRefreshes() {
        jobContextGeneration &+= 1
        pendingStorageRevalidation = false
        storageResolver.cancel()
        refreshCoordinator.cancel()
        playtimeCoordinator.cancel()
    }

    private func applyRefreshSnapshot(_ snapshot: GamePortRefreshSnapshot) {
        if needsInitialStorageResolution {
            needsInitialStorageResolution = false
            let resolvedRoot = snapshot.resolvedPaths.root.standardizedFileURL.path
            if resolvedRoot != currentRootPath {
                gameport = GamePort(paths: snapshot.resolvedPaths)
                refreshCoordinator.setActiveRootKey(resolvedRoot)
            }
        }
        needsCachedVerdictsLoad = false
        assignIfChanged(\.storageOffline, to: snapshot.storageOffline)
        assignIfChanged(\.storageInfo, to: Optional(snapshot.storageInfo))
        if !Self.checksEqual(checks, snapshot.checks) { checks = snapshot.checks }
        if !Self.installedEnginesEqual(installedEngines, snapshot.installedEngines) {
            installedEngines = snapshot.installedEngines
        }
        assignIfChanged(\.engineCatalog, to: snapshot.engineCatalog)
        assignIfChanged(\.recipes, to: snapshot.recipes)
        assignIfChanged(\.profiles, to: snapshot.profiles)
        profilesByRecipe = snapshot.profilesByRecipe
        labResultsByProfile = snapshot.labResultsByProfile
        assignIfChanged(\.gptkAccepted, to: snapshot.gptkAccepted)
        assignIfChanged(\.telemetryEnabled, to: snapshot.telemetryEnabled)
        if !Self.steamBaseEqual(steamBase, snapshot.steamBase) { steamBase = snapshot.steamBase }
        assignIfChanged(\.x87Installed, to: snapshot.x87Installed)
        assignIfChanged(\.x87Version, to: snapshot.x87Version)
        assignIfChanged(\.aarchxInstalled, to: snapshot.aarchxInstalled)
        assignIfChanged(\.aarchxVersion, to: snapshot.aarchxVersion)
        assignIfChanged(\.bridgeStatus, to: snapshot.bridgeStatus)
        assignIfChanged(\.crossOverInstallation, to: snapshot.crossOverInstallation)
        assignIfChanged(\.crossOverGames, to: snapshot.crossOverGames)
        assignIfChanged(\.epicInstalled, to: snapshot.epicInstalled)
        assignIfChanged(\.epicSignedIn, to: snapshot.epicSignedIn)
        assignIfChanged(\.gogInstalled, to: snapshot.gogInstalled)
        assignIfChanged(\.gogSignedIn, to: snapshot.gogSignedIn)
        assignIfChanged(\.storefrontGames, to: snapshot.storefrontGames)
        assignIfChanged(\.externalEnv, to: snapshot.externalEnv)
        assignIfChanged(\.matchedOwnedSteamRecipes, to: snapshot.matchedOwnedSteamRecipes)
        windowsSteamPlaytime = snapshot.playtime.windowsSteamPlaytime
        highballPlaytime = snapshot.playtime.highballPlaytime
        playSessionCache = snapshot.playtime.playSessionCache
        baseUnifiedGames = snapshot.baseUnifiedGames
        if let cached = snapshot.cachedCommunityVerdicts, communityVerdicts.isEmpty {
            assignIfChanged(\.communityVerdicts, to: cached)
        }
        playtimeCoordinator.invalidate(rootKey: currentRootPath)
        rebuildUnifiedGames()
        if epicInstalled && epicSignedIn {
            refreshEpicLibrary()
        } else {
            assignIfChanged(\.epicAccount, to: nil)
            assignIfChanged(\.epicLibrary, to: [])
        }
    }

    /// Purely in-memory on `@MainActor`: re-applies launcher playtime and Arcane play history
    /// onto the cached base `UnifiedHubGame` array without any filesystem probes.
    func rebuildUnifiedGames() {
        let list = baseUnifiedGames.map { $0.counting(launcherPlaytime(for: $0), history: playHistory) }
        assignIfChanged(\.unifiedGames, to: list)
        let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        assignIfChanged(\.unifiedGamesByID, to: byID)
    }

    /// Reads again what the launchers counted off `@MainActor` (a game just quit: its Steam, Highball,
    /// or GamePort history wrote its time), then updates the tiles in memory.
    func refreshPlaytime() {
        playtimeCoordinator.request()
    }

    private func applyPlaytimeSnapshot(_ snapshot: GamePortPlaytimeSnapshot) {
        windowsSteamPlaytime = snapshot.windowsSteamPlaytime
        highballPlaytime = snapshot.highballPlaytime
        playSessionCache = snapshot.playSessionCache
        rebuildUnifiedGames()
    }

    private nonisolated static func buildRefreshSnapshot(input: RefreshInput) -> GamePortRefreshSnapshot {
        let resolvedPaths = input.resolveDefaultPaths ? Paths.default() : input.gameport.paths
        let kit = input.resolveDefaultPaths ? GamePort(paths: resolvedPaths) : input.gameport
        let storageOffline = StoragePreference.offlineRoot()
        let storageInfo = StorageInfo.inspect(
            kit.paths.root,
            isCustom: StoragePreference.load().customRoot != nil && storageOffline == nil
        )
        let checks = kit.doctor()
        let installedEngines = kit.engines.installed()
        let engineCatalog = kit.engineCatalog()
        let recipes = kit.catalog.sorted
        let profiles = kit.profiles.all()
        let profilesByRecipe = Dictionary(
            profiles.compactMap { p in p.recipeID.map { ($0, p) } },
            uniquingKeysWith: { first, _ in first }
        )
        let labResultsByProfile = profiles.reduce(into: [String: [LabResult]]()) {
            $0[$1.id] = kit.profiles.labResults($1.id)
        }
        let gptkAccepted = kit.licenses.isAccepted("apple-gptk")
        let telemetryEnabled = kit.telemetry.load().enabled
        let steamBase = (try? kit.steamBase()).flatMap { $0.isReady ? $0.stamp : nil }
        let x87Installed = kit.x87sidecar.isInstalled
        let x87Version = kit.x87sidecar.versionString()
        let aarchxInstalled = kit.aarchx.isInstalled
        let aarchxVersion = kit.aarchx.versionString()
        let bridgeStatus = kit.steamBridge.status()
        let crossOverInstallation = CrossOverSupport.detect()
        let crossOverGames = CrossOverSupport.discoverBottleGames()
        let epicInstalled = kit.epic.isInstalled
        let epicSignedIn = kit.epic.isSignedIn
        let gogInstalled = kit.gog.isInstalled
        let gogSignedIn = kit.gog.isSignedIn
        let storefrontGames = kit.discoverStorefrontGames(includeUninstalledEpic: false)
        let externalEnv = ExternalDiscovery.scan()
        let recipeByAppID = Dictionary(
            recipes.compactMap { r in r.steamAppID.map { ($0, r) } },
            uniquingKeysWith: { first, _ in first }
        )
        let matchedOwnedSteamRecipes = externalEnv.macSteamOwnedGames.compactMap { recipeByAppID[$0.appID] }
        let playtime = buildPlaytimeSnapshot(
            gameport: kit,
            profiles: profiles,
            crossOverGames: crossOverGames,
            externalEnv: externalEnv,
            existingSessionCache: input.playSessionCache
        )
        let effectiveEpicLibrary = (epicInstalled && epicSignedIn) ? input.epicLibrary : []
        let baseUnifiedGames = UnifiedHubGame.buildAll(
            profiles: profiles,
            recipes: recipes,
            externalEnv: externalEnv,
            crossOverInstallation: crossOverInstallation,
            crossOverGames: crossOverGames,
            storefrontGames: storefrontGames,
            epicLibrary: effectiveEpicLibrary,
            steamDepot: kit.steamDepot
        )
        let cachedVerdicts = input.loadCachedVerdicts ? kit.telemetry.loadCachedVerdicts() : nil
        return GamePortRefreshSnapshot(
            resolvedPaths: resolvedPaths,
            storageOffline: storageOffline,
            storageInfo: storageInfo,
            checks: checks,
            installedEngines: installedEngines,
            engineCatalog: engineCatalog,
            recipes: recipes,
            profiles: profiles,
            profilesByRecipe: profilesByRecipe,
            labResultsByProfile: labResultsByProfile,
            gptkAccepted: gptkAccepted,
            telemetryEnabled: telemetryEnabled,
            steamBase: steamBase,
            x87Installed: x87Installed,
            x87Version: x87Version,
            aarchxInstalled: aarchxInstalled,
            aarchxVersion: aarchxVersion,
            bridgeStatus: bridgeStatus,
            crossOverInstallation: crossOverInstallation,
            crossOverGames: crossOverGames,
            epicInstalled: epicInstalled,
            epicSignedIn: epicSignedIn,
            gogInstalled: gogInstalled,
            gogSignedIn: gogSignedIn,
            storefrontGames: storefrontGames,
            externalEnv: externalEnv,
            matchedOwnedSteamRecipes: matchedOwnedSteamRecipes,
            playtime: playtime,
            baseUnifiedGames: baseUnifiedGames,
            cachedCommunityVerdicts: cachedVerdicts
        )
    }

    private nonisolated static func buildPlaytimeSnapshot(
        gameport: GamePort,
        profiles: [Profile],
        crossOverGames: [CrossOverBottleLaunchItem],
        externalEnv: ExternalEnvironment,
        existingSessionCache: [String: PlaySessionCacheEntry]
    ) -> GamePortPlaytimeSnapshot {
        var prefixes = profiles.map { gameport.profiles.prefix($0.id) } + crossOverGames.map(\.bottlePath)
        if let home = externalEnv.highballHome {
            let bottles = home.appendingPathComponent("bottles", isDirectory: true)
            prefixes += Set(externalEnv.highballGames.map(\.environment)).map {
                bottles.appendingPathComponent($0, isDirectory: true)
            }
        }
        let folders = Set(prefixes.map { $0.standardizedFileURL }).map(LauncherPlaytimes.windowsSteamFolder(prefix:))
        let windowsSteamPlaytime = LauncherPlaytimes.steam(folders: folders)
        let highballPlaytime = externalEnv.highballHome.map {
            LauncherPlaytimes.highball(home: $0, games: externalEnv.highballGames)
        } ?? [:]

        var updatedSessions: [String: PlaySessionCacheEntry] = [:]
        updatedSessions.reserveCapacity(profiles.count)
        for profile in profiles {
            let file = gameport.playHistory.file(profile.id)
            let modified = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
            if let cached = existingSessionCache[profile.id], cached.modified == modified {
                updatedSessions[profile.id] = cached
            } else {
                let sessions = gameport.playHistory.sessions(profile.id)
                updatedSessions[profile.id] = PlaySessionCacheEntry(modified: modified, sessions: sessions)
            }
        }
        return GamePortPlaytimeSnapshot(
            windowsSteamPlaytime: windowsSteamPlaytime,
            highballPlaytime: highballPlaytime,
            playSessionCache: updatedSessions
        )
    }

    /// The count of the launcher that runs `game`: its Steam's, Highball's, or GamePort's own plays.
    private func launcherPlaytime(for game: UnifiedHubGame) -> LauncherPlaytime? {
        var count = game.steamAppID.flatMap { windowsSteamPlaytime[$0] }
        switch game.kind {
        case .highball(let item): count = highballPlaytime[item.id]?.combined(with: count) ?? count
        case .profile(let profile, _): count = LauncherPlaytimes.gamePort(playSessions(profile.id))?.combined(with: count) ?? count
        default: break
        }
        return count
    }

    /// Prefers user's installed CrossOver.app (0 MB) when available unless another default is explicitly pinned.
    func preferredWindowsEngineID() -> String? {
        if let cx = crossOverInstallation, cx.hasExecutableWine {
            return CrossOverInstallation.engineID
        }
        return gameport.engines.defaultEngineID() ?? installedEngines.first?.id
    }

    /// A on a Windows game's tile: the same as its Play pill (`playRoute`).
    func activateUnifiedGame(_ game: UnifiedHubGame) {
        perform(playRoute(for: game), for: game)
    }

    func refreshEpicLibrary() {
        let epic = gameport.epic
        let rootPath = currentRootPath
        Task.detached(priority: .utility) {
            let acct = epic.accountDisplayName()
            let games = (try? epic.listGames(includeUninstalled: true)) ?? []
            await MainActor.run {
                guard self.currentRootPath == rootPath, self.epicInstalled, self.epicSignedIn else { return }
                self.assignIfChanged(\.epicAccount, to: acct)
                self.assignIfChanged(\.epicLibrary, to: games)
                self.baseUnifiedGames = UnifiedHubGame.replacingStorefrontItems(
                    in: self.baseUnifiedGames,
                    storefrontGames: self.storefrontGames,
                    epicLibrary: games,
                    crossOverInstallation: self.crossOverInstallation
                )
                self.rebuildUnifiedGames()
            }
        }
    }

    func refreshCommunityVerdicts() {
        let telemetry = gameport.telemetry
        let rootPath = currentRootPath
        Task.detached(priority: .utility) {
            // Reports that could not be sent before (offline) go out first.
            await telemetry.flushOutbox()
            let fresh = await telemetry.refreshCommunityVerdicts()
            await MainActor.run {
                guard self.currentRootPath == rootPath else { return }
                self.assignIfChanged(\.communityVerdicts, to: fresh)
            }
        }
    }

    func profile(for recipe: Recipe) -> Profile? { profilesByRecipe[recipe.id] }

    /// The profile's recent sessions, newest first (kept on this Mac). Pure in-memory lookup;
    /// populated off `@MainActor` by `refresh()` and `refreshPlaytime()`.
    func playSessions(_ profileID: String) -> [PlayRecord] {
        playSessionCache[profileID]?.sessions ?? []
    }

    func labResults(for profile: Profile) -> [LabResult] { labResultsByProfile[profile.id] ?? [] }

    func snapshots(for profile: Profile) -> [GamePortKit.Snapshot] {
        gameport.profiles.listSnapshots(profile.id)
    }

    func evidence(for recipe: Recipe) -> Evidence {
        let p = profile(for: recipe)
        return Evidence.of(
            recipe,
            results: p.flatMap { labResultsByProfile[$0.id] } ?? [],
            antiCheat: AntiCheatDB.bundled.entry(for: recipe)
        )
    }

    func say(_ line: String) {
        statusLog.append(line)
        if statusLog.count > 200 { statusLog.removeFirst(statusLog.count - 200) }
    }

    // MARK: - Scoped Spotlight game errors

    func gameError(for game: UnifiedHubGame) -> GamePortGameError? {
        if let error = gameErrors[.game(game.id)] { return error }
        if case .profile(let profile, _) = game.kind, let error = gameErrors[.profile(profile.id)] {
            return error
        }
        return nil
    }

    func setGameError(
        for game: UnifiedHubGame,
        title: String,
        message: String,
        retryTitle: String = "Retry",
        retry: (@MainActor () -> Void)? = nil
    ) {
        gameErrors[.game(game.id)] = GamePortGameError(
            title: title,
            message: message,
            retryTitle: retryTitle,
            retry: retry
        )
    }

    func setGameError(
        forProfileID profileID: String,
        title: String,
        message: String,
        retryTitle: String = "Retry",
        retry: (@MainActor () -> Void)? = nil
    ) {
        gameErrors[.profile(profileID)] = GamePortGameError(
            title: title,
            message: message,
            retryTitle: retryTitle,
            retry: retry
        )
    }

    func clearGameError(for game: UnifiedHubGame) {
        gameErrors.removeValue(forKey: .game(game.id))
        if case .profile(let profile, _) = game.kind {
            gameErrors.removeValue(forKey: .profile(profile.id))
        }
    }

    func setGameError(
        forGameID gameID: UUID,
        title: String,
        message: String,
        retryTitle: String = "Retry",
        retry: (@MainActor () -> Void)? = nil
    ) {
        gameErrors[.game(gameID)] = GamePortGameError(
            title: title,
            message: message,
            retryTitle: retryTitle,
            retry: retry
        )
    }

    func clearGameError(forGameID gameID: UUID) {
        gameErrors.removeValue(forKey: .game(gameID))
    }

    func clearGameError(forProfileID profileID: String) {
        gameErrors.removeValue(forKey: .profile(profileID))
        gameErrors.removeValue(forKey: .game(UnifiedHubGame.stableUUID(for: "hub:profile:\(profileID)")))
    }

    func launchCrossOverGame(_ item: CrossOverBottleLaunchItem, game: UnifiedHubGame? = nil) {
        guard busy == nil else { return }
        if let game { clearGameError(for: game) }
        do {
            _ = try CrossOverSupport.launch(item: item, installation: crossOverInstallation)
            say("✓ Launched \(item.title) via CrossOver bottle \"\(item.bottleName)\"")
        } catch {
            say("✗ \(error)")
            if let game {
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not start \(item.title) in CrossOver bottle \"\(item.bottleName)\". Check that CrossOver is installed and try again."
                )
                setGameError(
                    for: game,
                    title: "Could not start \(item.title)",
                    message: message,
                    retry: { [weak self] in self?.launchCrossOverGame(item, game: game) }
                )
            }
        }
    }

    func launchStorefrontGame(_ game: StorefrontGame, hubGame: UnifiedHubGame? = nil) {
        if let hubGame { clearGameError(for: hubGame) }
        job(
            "Launching \(game.title) (\(game.store.displayName))",
            onError: { [weak self] error in
                guard let self, let hubGame else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not launch \(game.title) through \(game.store.displayName). Try again."
                )
                self.setGameError(
                    for: hubGame,
                    title: "Could not start \(game.title)",
                    message: message,
                    retry: { [weak self] in self?.launchStorefrontGame(game, hubGame: hubGame) }
                )
            }
        ) { kit, progress in
            _ = try kit.launchStorefrontGame(game, progress: progress)
            return "Launched \(game.title)"
        }
    }

    func signInEpic(code: String, onError: (@MainActor (Error) -> Void)? = nil) {
        job("Signing in to Epic Games", onError: onError) { kit, _ in
            try kit.epic.authenticate(authorizationCode: code)
            return "Signed in to Epic Games"
        }
    }

    func signInGOG(code: String, onError: (@MainActor (Error) -> Void)? = nil) {
        job("Signing in to GOG", onError: onError) { kit, _ in
            try kit.gog.authenticate(authorizationCode: code)
            return "Signed in to GOG"
        }
    }

    func downloadEpicGame(_ game: StorefrontGame, hubGame: UnifiedHubGame? = nil) {
        if let hubGame { clearGameError(for: hubGame) }
        job(
            "Downloading \(game.title) (Epic)",
            onError: { [weak self] error in
                guard let self, let hubGame else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not download \(game.title) from Epic Games. Check your connection and Epic sign-in, then try again."
                )
                self.setGameError(
                    for: hubGame,
                    title: "Download failed",
                    message: message,
                    retry: { [weak self] in self?.downloadEpicGame(game, hubGame: hubGame) }
                )
            }
        ) { kit, progress in
            _ = try await kit.epic.download(appName: game.appID, progress: progress)
            return "Downloaded \(game.title)"
        }
    }

    func downloadGOGGame(gameID: String) {
        job("Downloading GOG \(gameID)") { kit, progress in
            _ = try await kit.gog.download(gameID: gameID, progress: progress)
            return "Downloaded GOG game \(gameID)"
        }
    }

    func launchViaBridge(profile: Profile, recipe: Recipe, executable: URL, allowVACOverride: Bool = false) {
        launchViaBridge(title: recipe.title, executable: executable, allowVACOverride: allowVACOverride) { _, _ in profile.id }
    }

    /// Plays a game through the GamePort Steam Bridge (no Windows Steam): makes sure native Mac Steam
    /// is running and signed in (the game's Steam API needs it), starts the game, and follows it so a
    /// game that quits right away is explained instead of silently disappearing.
    /// `resolveProfile` returns the profile to use (it may create one).
    func launchViaBridge(
        title: String,
        executable: URL,
        allowVACOverride: Bool = false,
        game: UnifiedHubGame? = nil,
        resolveProfile: @escaping @Sendable (GamePort, @escaping ProgressHandler) throws -> String
    ) {
        if launchState.isLaunching { return }
        if case .running = launchState { return }
        guard busy == nil else { return }
        if let game { clearGameError(for: game) }
        lastBridgeLaunch = (title, executable, allowVACOverride, resolveProfile)
        launchMonitorTask?.cancel()
        SoundEffectService.shared.play(.launch)
        job(
            "Launching \(title) via Bridge",
            onError: { [weak self] error in
                guard let self, let game else { return }
                if case .needsAttention = self.launchState { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not start \(title) through the Steam Bridge. Make sure Mac Steam is running and try again."
                )
                self.setGameError(
                    for: game,
                    title: "Could not start \(title)",
                    message: message,
                    retry: { [weak self] in
                        self?.launchViaBridge(
                            title: title,
                            executable: executable,
                            allowVACOverride: allowVACOverride,
                            game: game,
                            resolveProfile: resolveProfile
                        )
                    }
                )
            }
        ) { kit, progress in
            let profileID = try resolveProfile(kit, progress)
            let started = Date()
            @Sendable func show(_ step: String) {
                let text = step.trimmingCharacters(in: CharacterSet(charactersIn: "… ."))
                Task { @MainActor in
                    if case .needsAttention = self.launchState { return }
                    self.launchState = .preparing(profileID: profileID, progress: LaunchProgress(
                        title: title, stage: .startingSteam, seconds: Int(Date().timeIntervalSince(started)),
                        secondsWithoutProgress: 0, bridgeStep: text))
                }
            }
            show("Getting Mac Steam ready")
            let gameLog = kit.profiles.logs(profileID).appendingPathComponent("bridge-game.log")
            let gameLogStart = (try? FileManager.default.attributesOfItem(atPath: gameLog.path)[.size] as? UInt64) ?? 0
            let process: Process
            do {
                process = try kit.launchWithSteamBridge(profileID, executable: executable, allowVACOverride: allowVACOverride) { msg in
                    progress(msg)
                    if !msg.hasPrefix("Automatic snapshot"), !msg.hasPrefix("Launching ") { show(msg) }
                }
            } catch {
                await MainActor.run {
                    self.launchState = .needsAttention(profileID: profileID, diagnosis: LaunchDiagnosis.bridgeLaunchFailed(error))
                }
                throw error
            }
            let guardProcess = try? kit.startOwnerExitGuard(profileID)
            await MainActor.run {
                self.launchGuard?.terminate()
                self.launchGuard = guardProcess
                self.startBridgeWatcher(profileID: profileID, title: title, process: process, gameLogStart: gameLogStart)
            }
            return "Started \(title) via the Steam Bridge (native Mac Steam)"
        }
    }

    /// Repeats the last Bridge launch (after fixing what stopped it, e.g. signing in to Mac Steam).
    func retryBridgeLaunch() {
        guard let last = lastBridgeLaunch else { launchState = .idle; return }
        launchState = .idle
        launchViaBridge(title: last.title, executable: last.executable, allowVACOverride: last.allowVACOverride, resolveProfile: last.resolve)
    }

    private func startBridgeWatcher(profileID: String, title: String, process: Process, gameLogStart: UInt64) {
        launchMonitorTask?.cancel()
        let kit = self.gameport
        launchMonitorTask = Task.detached(priority: .utility) {
            await kit.monitorBridgeLaunch(profileID: profileID, title: title, process: process, gameLogStart: gameLogStart) { state in
                Task { @MainActor in
                    if case .needsAttention(let profileID, let diagnosis) = state,
                       self.tryAutoFix(diagnosis, profileID: profileID, retry: { self.retryBridgeLaunch() }) {
                        self.endLaunchGuard()
                        return
                    }
                    self.launchState = state
                    if case .idle = state { self.endLaunchGuard() }
                    if case .needsAttention = state { self.endLaunchGuard() }
                }
            }
        }
    }

    // MARK: - Native in-app Steam download (Steam Mobile QR sign-in, no Windows Steam, no Terminal)

    /// Starts (or re-shows) the native in-app Windows game download for a Steam AppID.
    /// The first download shows a Steam Mobile App QR code; later ones reuse the remembered session.
    /// Downloads a game without Windows Steam, or with `update`, brings an already downloaded one
    /// up to date (only changed files are fetched; the game stays playable when nothing changed).
    func startSteamDownload(appID: Int, title: String, origin: SteamDownloadSession.Origin, vacNote: Bool = false, update: Bool = false) {
        if let busy {
            say("✗ Wait for \(busy) to finish before downloading \(title).")
            return
        }
        if let current = steamDownload, current.isActive {
            if current.appID == appID {
                steamDownloadPresented = true
                return
            }
            say("✗ Already downloading \(current.title). Cancel it first to start \(title).")
            steamDownloadPresented = true
            return
        }
        let downloader = gameport.steamQRDownloader
        let account = ExternalDiscovery.macSteamAccountName()
        let silent = downloader.canSignInSilently(preferredAccount: account)
        let session = SteamDownloadSession(
            appID: appID,
            title: title,
            origin: origin,
            vacNote: vacNote,
            phase: .preparing(silent ? "Signing in to Steam…" : "Requesting a sign-in QR code…")
        )
        var started = session
        started.isUpdate = update
        steamDownload = started
        steamDownloadPresented = true
        say(update ? "▶ Checking \(title) for updates (Steam \(appID))" : "▶ Downloading \(title) (Steam \(appID))")
        let sessionID = session.id

        steamDownloadTask?.cancel()
        steamDownloadTask = Task { [weak self] in
            let stream = downloader.download(appID: appID, title: title, preferredAccount: account)
            do {
                for try await event in stream {
                    guard let self, self.steamDownload?.id == sessionID else { return }
                    self.steamDownload?.apply(event)
                    if case .completed(_, let exe) = event {
                        switch self.steamDownload?.updateChanged {
                        case false?: self.say("✓ \(title) is up to date")
                        case true?: self.say("✓ Updated \(title)")
                        case nil: self.say("✓ Downloaded \(title)\(exe.map { " (\($0.lastPathComponent))" } ?? "")")
                        }
                        self.refresh()
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        if self.steamDownload?.id == sessionID { self.dismissSteamDownload() }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.steamDownload?.id == sessionID else { return }
                let friendly = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not download \(title). Check your connection and Steam sign-in, then try again."
                )
                self.steamDownload?.phase = .failed(friendly)
                self.say("✗ \(title): \(error)")
                self.refresh()
            }
        }
    }

    /// Stops the running download (DepotDownloader is terminated) and closes the sheet.
    func cancelSteamDownload() {
        if let s = steamDownload, s.isActive { say("✗ Cancelled download of \(s.title)") }
        steamDownloadTask?.cancel()
        steamDownloadTask = nil
        steamDownload = nil
        steamDownloadPresented = false
        refresh()
    }

    /// Closes a finished / failed session. Active downloads keep running when only hidden.
    func dismissSteamDownload() {
        if steamDownload?.isActive == true {
            steamDownloadPresented = false
            return
        }
        steamDownloadTask = nil
        steamDownload = nil
        steamDownloadPresented = false
    }

    func retrySteamDownload() {
        guard let s = steamDownload else { return }
        steamDownload = nil
        startSteamDownload(appID: s.appID, title: s.title, origin: s.origin, vacNote: s.vacNote, update: s.isUpdate)
    }

    /// Forgets every remembered Steam QR sign-in (DepotDownloader's private token store).
    func signOutSteamDownloads() {
        gameport.steamQRDownloader.tool.signOutAll()
        say("✓ Signed out of in-app Steam downloads")
        refresh()
    }

    /// A sheet binding that only presents for one origin, so Spotlight and the Console never both show it.
    func steamDownloadSheetBinding(for origin: SteamDownloadSession.Origin) -> Binding<SteamDownloadSession?> {
        Binding(
            get: { [weak self] in
                guard let self, self.steamDownloadPresented, let s = self.steamDownload, s.origin == origin else { return nil }
                return s
            },
            set: { [weak self] value in
                if value == nil { self?.dismissSteamDownload() }
            }
        )
    }

    /// Runs `work` in the background with progress in the diagnostic status log. `then` runs on the main actor
    /// after a successful job and `onError` runs on the main actor after a failed job — only after `busy` is cleared
    /// and a fresh snapshot for the job's storage root has been published (never if cancelled or superseded).
    func job(_ title: String,
             then: (@MainActor () -> Void)? = nil,
             onError: (@MainActor (Error) -> Void)? = nil,
             _ work: @escaping @Sendable (GamePort, @escaping ProgressHandler) async throws -> String?) {
        guard busy == nil else { return }
        let jobID = UUID()
        let jobRoot = currentRootPath
        let expectedContextGeneration = jobContextGeneration
        activeJobID = jobID
        busy = title
        say("▶ \(title)")
        let kit = self.gameport
        Task.detached {
            let progress: ProgressHandler = { msg in Task { @MainActor in self.say("  \(msg)") } }
            let outcome: Result<String?, Error>
            do {
                outcome = .success(try await work(kit, progress))
            } catch {
                outcome = .failure(error)
            }
            await self.completeJob(
                id: jobID,
                title: title,
                jobRoot: jobRoot,
                expectedContextGeneration: expectedContextGeneration,
                outcome: outcome,
                then: then,
                onError: onError
            )
        }
    }

    private func completeJob(
        id jobID: UUID,
        title: String,
        jobRoot: String,
        expectedContextGeneration: UInt64,
        outcome: Result<String?, Error>,
        then: (@MainActor () -> Void)?,
        onError: (@MainActor (Error) -> Void)?
    ) async {
        switch outcome {
        case .success(let done):
            say("✓ \(done ?? title)")
        case .failure(let error):
            say("✗ \(error)")
        }
        if activeJobID == jobID {
            busy = nil
            activeJobID = nil
        }
        defer { revalidateStorageIfNeeded() }
        guard !Task.isCancelled,
              currentRootPath == jobRoot,
              jobContextGeneration == expectedContextGeneration else {
            return
        }
        let refreshOutcome = await self.refreshAsync()
        guard !Task.isCancelled,
              refreshOutcome == .published,
              currentRootPath == jobRoot,
              jobContextGeneration == expectedContextGeneration else {
            return
        }
        switch outcome {
        case .success:
            then?()
        case .failure(let error):
            onError?(error)
        }
    }

    // MARK: - Snapshots & Uninstall

    private var isLaunchStateActive: Bool {
        switch launchState {
        case .startingSteam, .waitingForGame, .preparing, .running, .closing:
            return true
        case .idle, .needsAttention:
            return false
        }
    }

    /// Returns a blocking reason when snapshot restore/delete or uninstall cannot run safely.
    func maintenanceBlockReason(profileID: String?, appID: Int?) -> GamePortMaintenanceBlockReason? {
        GamePortUninstallScope.blockReason(
            busy: busy,
            activeLaunchProfileID: launchState.profileID,
            isLaunchActive: isLaunchStateActive,
            targetProfileID: profileID,
            activeDownloadAppID: steamDownload?.appID,
            isDownloadActive: steamDownload?.isActive == true,
            targetAppID: appID
        )
    }

    /// Returns GamePort-owned profile and downloaded Steam depot folders that exist for this game.
    func uninstallPlan(profileID: String?, steamAppID: Int?) -> GamePortUninstallPlan {
        let profileDir = profileID.map { gameport.profiles.directory($0) }
        let depotDir = steamAppID.map { gameport.steamDepot.depotDirectory(appID: $0) }
        return GamePortUninstallScope.plan(
            gamePortRoot: gameport.paths.root,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )
    }

    /// Returns GamePort-owned files to remove for a unified hub game. External installs (Mac Steam,
    /// CrossOver bottles, Highball, Epic/GOG storefronts) are never included.
    func uninstallPlan(for game: UnifiedHubGame) -> GamePortUninstallPlan {
        switch game.kind {
        case .profile(let profile, _):
            return uninstallPlan(profileID: profile.id, steamAppID: game.steamAppID)
        case .ownedSteam:
            return uninstallPlan(profileID: nil, steamAppID: game.steamAppID)
        case .crossOverBottle, .highball, .storefront:
            return GamePortUninstallPlan(targets: [])
        }
    }

    /// Stops a profile's Wine session and verifies that its wineserver and Windows Steam have exited.
    /// Throws instead of continuing if stopping fails or processes remain active.
    nonisolated private static func ensureProfileStopped(_ profileID: String, kit: GamePort) throws {
        try kit.stop(profileID)
        let runner = try kit.runner(for: profileID)
        let stopped = try runner.waitForServer(timeout: 5)
        guard stopped else {
            throw GamePortUninstallError.profileStillRunning(profileID)
        }
        if let steam = try? kit.steam(for: profileID), steam.isRunning {
            throw GamePortUninstallError.profileStillRunning(profileID)
        }
    }

    /// Stops any running profile process and restores the chosen APFS snapshot.
    func restoreSnapshot(
        _ snapshot: GamePortKit.Snapshot,
        for profile: Profile,
        title: String? = nil,
        appID: Int? = nil,
        then: (@MainActor () -> Void)? = nil
    ) {
        if let reason = maintenanceBlockReason(profileID: profile.id, appID: appID) {
            say("✗ \(reason.explanation)")
            return
        }
        let displayTitle = title ?? profile.title
        let profileID = profile.id
        let snapshotName = snapshot.name
        clearGameError(forProfileID: profileID)
        job(
            "Restoring snapshot \(snapshotName)",
            then: then,
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "GamePort could not restore snapshot \(snapshotName) for \(displayTitle). Try again."
                )
                self.setGameError(
                    forProfileID: profileID,
                    title: "Could not restore snapshot",
                    message: message
                )
            }
        ) { kit, _ in
            try Self.ensureProfileStopped(profileID, kit: kit)
            _ = try kit.restore(profileID, snapshot: snapshotName)
            return "Restored \(displayTitle) to \(snapshotName)"
        }
    }

    /// Permanently removes a single APFS snapshot from a GamePort profile.
    func deleteSnapshot(
        _ snapshot: GamePortKit.Snapshot,
        for profile: Profile,
        appID: Int? = nil,
        then: (@MainActor () -> Void)? = nil
    ) {
        if let reason = maintenanceBlockReason(profileID: profile.id, appID: appID) {
            say("✗ \(reason.explanation)")
            return
        }
        let profileID = profile.id
        let snapshotName = snapshot.name
        clearGameError(forProfileID: profileID)
        job(
            "Deleting snapshot \(snapshotName)",
            then: then,
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "GamePort could not delete snapshot \(snapshotName). Try again."
                )
                self.setGameError(
                    forProfileID: profileID,
                    title: "Could not delete snapshot",
                    message: message
                )
            }
        ) { kit, _ in
            try kit.profiles.deleteSnapshot(profileID, name: snapshotName)
            return "Deleted snapshot \(snapshotName)"
        }
    }

    /// Stops any running profile process, preserves Windows saves by default, and moves the confirmed
    /// GamePort-owned targets to the Trash (or permanently deletes them when `mode == .permanent`).
    /// External installs (Mac Steam, CrossOver, Highball, storefronts) and other titles' saves are never touched.
    func uninstallWindowsGame(
        title: String,
        plan: GamePortUninstallPlan,
        profileID: String?,
        steamAppID: Int?,
        gameID: UUID? = nil,
        mode: GamePortUninstallMode = .trash,
        preserveSaves: Bool = true,
        alreadyPreservedSavesURL: URL? = nil,
        onTrashFailed: (@MainActor (GamePortUninstallPlan, String, URL?) -> Void)? = nil,
        then: (@MainActor () -> Void)? = nil
    ) {
        if let reason = maintenanceBlockReason(profileID: profileID, appID: steamAppID) {
            say("✗ \(reason.explanation)")
            return
        }
        guard !plan.isEmpty else { return }
        let resolvedGameID = gameID ?? steamAppID.map { UnifiedHubGame.stableUUID(for: "hub:steam:\($0)") }
        if let profileID { clearGameError(forProfileID: profileID) }
        if let resolvedGameID { clearGameError(forGameID: resolvedGameID) }
        job(
            mode == .trash ? "Moving \(title) to Trash" : "Uninstalling \(title)",
            then: { [weak self] in
                if let profileID { self?.clearGameError(forProfileID: profileID) }
                if let resolvedGameID { self?.clearGameError(forGameID: resolvedGameID) }
                then?()
            },
            onError: { [weak self] error in
                guard let self else { return }
                if let uninstallError = error as? GamePortUninstallError,
                   case .trashFailed(let remaining, let reason, let preservedSavesURL) = uninstallError,
                   let onTrashFailed, !remaining.isEmpty {
                    onTrashFailed(remaining, reason, preservedSavesURL)
                    return
                }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "GamePort could not finish uninstalling \(title). Try again."
                )
                if let profileID {
                    self.setGameError(
                        forProfileID: profileID,
                        title: "Could not uninstall \(title)",
                        message: message
                    )
                } else if let resolvedGameID {
                    self.setGameError(
                        forGameID: resolvedGameID,
                        title: "Could not uninstall \(title)",
                        message: message
                    )
                }
            }
        ) { kit, _ in
            let root = kit.paths.root
            let stopHandler: (() throws -> Bool)? = {
                guard let profileID, plan.includesProfile else { return nil }
                return {
                    try Self.ensureProfileStopped(profileID, kit: kit)
                    return true
                }
            }()
            let result = try GamePortUninstallScope.execute(
                plan,
                within: root,
                mode: mode,
                preserveSaves: preserveSaves,
                alreadyPreservedSavesURL: alreadyPreservedSavesURL,
                stopProfile: stopHandler
            )
            let saveNote = result.preservedSavesURL != nil ? " (saves preserved)" : ""
            switch mode {
            case .trash:
                return "Moved \(title) to the Trash\(saveNote)"
            case .permanent:
                return "Uninstalled \(title)\(saveNote)"
            }
        }
    }

    func updateProfile(_ profileID: String, mutate: (inout Profile) -> Void) {
        do {
            var p = try gameport.profiles.load(profileID)
            mutate(&p)
            try gameport.profiles.save(p)
            clearGameError(forProfileID: profileID)
            refresh()
        } catch {
            say("✗ \(error)")
            let message = GamePortErrorPresentation.message(
                for: error,
                fallback: "GamePort could not save the settings for this game. Try again."
            )
            setGameError(forProfileID: profileID, title: "Could not save game settings", message: message)
        }
    }

    func launchGame(profile: Profile, recipe: Recipe) {
        guard busy == nil else { return }
        // A second press while Windows Steam is starting (or closing) would only queue another launch.
        if launchState.profileID == profile.id {
            switch launchState {
            case .startingSteam, .waitingForGame, .preparing, .running, .closing: return
            default: break
            }
        }
        clearGameError(forProfileID: profile.id)
        launchMonitorTask?.cancel()
        launchState = .startingSteam(profileID: profile.id)
        SoundEffectService.shared.play(.launch)
        let kit = self.gameport
        let steamLogs = try? kit.steam(for: profile.id).logs
        let cefLog = steamLogs?.appendingPathComponent("cef_log.txt")
        let bootstrapLog = steamLogs?.appendingPathComponent("bootstrap_log.txt")
        func fileSize(_ url: URL?) -> UInt64 {
            guard let url else { return 0 }
            return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        }
        let cefStart = fileSize(cefLog)
        let bootstrapStart = fileSize(bootstrapLog)
        let marks = kit.steamLaunchLogMarks(profile.id)

        job(
            "Launching \(recipe.title)",
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not start \(recipe.title) through Windows Steam. Try again."
                )
                self.setGameError(
                    forProfileID: profile.id,
                    title: "Could not start \(recipe.title)",
                    message: message,
                    retry: { [weak self] in self?.launchGame(profile: profile, recipe: recipe) }
                )
            }
        ) { kit, progress in
            do {
                _ = try kit.play(profile.id, progress: progress)
            } catch {
                await MainActor.run { self.launchState = .idle }
                throw error
            }
            let guardProcess = try? kit.startOwnerExitGuard(profile.id)
            await MainActor.run {
                self.launchGuard?.terminate()
                self.launchGuard = guardProcess
                self.startLaunchWatcher(profile: profile, recipe: recipe, cefStart: cefStart, bootstrapStart: bootstrapStart, marks: marks)
            }
            return "Starting \(recipe.title) through Windows Steam"
        }
    }

    private func startLaunchWatcher(profile: Profile, recipe: Recipe, cefStart: UInt64, bootstrapStart: UInt64, marks: SteamLaunchLogMarks? = nil) {
        launchMonitorTask?.cancel()
        let kit = self.gameport
        launchMonitorTask = Task.detached(priority: .utility) {
            await kit.monitorLaunch(profile: profile, recipe: recipe, cefStart: cefStart, bootstrapStart: bootstrapStart,
                                    marks: marks, closeSteamWhenGameExits: true) { state in
                Task { @MainActor in
                    if case .needsAttention(let profileID, let diagnosis) = state {
                        self.endLaunchGuard()
                        if self.tryAutoFix(diagnosis, profileID: profileID, retry: {
                            guard let updated = try? kit.profiles.load(profileID) else { return }
                            self.launchGame(profile: updated, recipe: recipe)
                        }) { return }
                    }
                    self.launchState = state
                    if case .idle = state { self.endLaunchGuard() }
                }
            }
        }
    }

    /// After a failed launch: when the log names a sure fix, GamePort applies it by itself and starts
    /// the game once more (`GamePort.applyAutoFix`). Returns true when it did; otherwise the player
    /// gets the diagnosis and its choices as before.
    private func tryAutoFix(_ diagnosis: LaunchDiagnosis, profileID: String, retry: @escaping @MainActor () -> Void) -> Bool {
        guard let fix = gameport.applyAutoFix(diagnosis, profileID: profileID) else { return false }
        say("\(diagnosis.headline). GamePort did this by itself: \(fix.title). Starting the game again…")
        launchState = .idle
        refresh()
        retry()
        return true
    }

    private func endLaunchGuard() {
        launchGuard?.terminate()
        launchGuard = nil
    }

    /// Stops every Windows program (all profiles, CrossOver bottles, and leftovers from earlier sessions).
    func stopAllWindowsApps() {
        launchMonitorTask?.cancel()
        launchMonitorTask = nil
        launchState = .idle
        endLaunchGuard()
        let kit = gameport
        Task.detached {
            let n = kit.stopAllWindowsProcesses()
            await MainActor.run {
                self.say(n == 0 ? "✓ No Windows apps were running" : "✓ Stopped \(n) Windows process\(n == 1 ? "" : "es")")
            }
        }
    }

    /// Stops a launch in progress or the running game (Windows Steam and the game in that profile).
    func stopLaunch(profileID: String) {
        launchMonitorTask?.cancel()
        launchMonitorTask = nil
        launchState = .idle
        endLaunchGuard()
        let kit = gameport
        Task.detached {
            do {
                try kit.stop(profileID)
                await MainActor.run {
                    self.clearGameError(forProfileID: profileID)
                    self.say("✓ Stopped")
                }
            } catch {
                await MainActor.run {
                    self.say("✗ \(error)")
                    let message = GamePortErrorPresentation.message(
                        for: error,
                        fallback: "GamePort could not stop the running Windows process. Try again or use Stop All Windows Apps in Settings."
                    )
                    self.setGameError(
                        forProfileID: profileID,
                        title: "Could not stop game",
                        message: message,
                        retry: { [weak self] in self?.stopLaunch(profileID: profileID) }
                    )
                }
            }
        }
    }

    func applyRecovery(_ action: RecoveryAction, to profile: Profile, recipe: Recipe, retry: Bool) {
        clearGameError(forProfileID: profile.id)
        launchState = .idle
        job(
            action.title,
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not apply \(action.title). Try again."
                )
                self.setGameError(
                    forProfileID: profile.id,
                    title: "\(action.title) failed",
                    message: message,
                    retry: { [weak self] in self?.applyRecovery(action, to: profile, recipe: recipe, retry: retry) }
                )
            }
        ) { kit, progress in
            let msg = try kit.applyRecovery(action.kind, to: profile.id, progress: progress)
            if retry {
                let updated = try kit.profiles.load(profile.id)
                await MainActor.run { self.launchGame(profile: updated, recipe: recipe) }
            }
            return msg
        }
    }

    static func steamPosterURL(appID: Int) -> URL? {
        URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/library_600x900_2x.jpg")
    }

    static func steamHeroURL(appID: Int) -> URL? {
        URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/header.jpg")
    }
}
