import AppKit
import Foundation
import GamePortKit
import NXLibraryCore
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

/// Shared bridge connecting Arcane's Console UI to `GamePortKit`.
/// All real operations live in `GamePortKit` so CLI, GamePort.app, and Arcane stay 100% in sync.
@MainActor
final class GamePortConsoleModel: ObservableObject {
    static let shared = GamePortConsoleModel()

    var gameport = GamePort()
    @Published var checks: [GamePort.Check] = []
    @Published var engineCatalog: [EngineCatalogEntry] = []
    @Published var installedEngines: [InstalledEngine] = []
    @Published var recipes: [Recipe] = []
    @Published var profiles: [Profile] = []
    /// The game the Windows games screen should show next time it opens (set by Spotlight's
    /// Options, cleared once the screen has selected it).
    @Published var focusRecipeID: String?
    @Published var steamBase: SteamBase.Stamp?
    /// The chosen GamePort folder when its drive is not connected (the internal folder is used meanwhile).
    @Published var storageOffline: URL?
    @Published var storageInfo: StorageInfo = StorageInfo.inspect(
        Paths.default().root,
        isCustom: StoragePreference.load().customRoot != nil
    )
    @Published var gptkAccepted = false
    @Published var telemetryEnabled = true
    @Published var x87Installed = false
    @Published var x87Version: String?
    @Published var aarchxInstalled = false
    @Published var aarchxVersion: String?
    @Published var bridgeStatus: SteamBridgeStatus = SteamBridgeStatus(
        macSteamInstalled: false,
        macSteamRunning: false,
        steamClientDylib: nil,
        steamClientHasX86_64: false,
        overlayDir: Paths.default().tools.appendingPathComponent("steam-bridge", isDirectory: true),
        overlayInstalled: false,
        probeExecutable: Paths.default().tools.appendingPathComponent("steam-bridge/bridge_probe.exe"),
        steamCmdInstalled: false
    )
    @Published var crossOverInstallation: CrossOverInstallation?
    @Published var crossOverGames: [CrossOverBottleLaunchItem] = []
    @Published var epicInstalled = false
    @Published var epicSignedIn = false
    @Published var epicAccount: String?
    @Published var gogInstalled = false
    @Published var gogSignedIn = false
    @Published var storefrontGames: [StorefrontGame] = []
    @Published var epicLibrary: [StorefrontGame] = []
    @Published var matchedOwnedSteamRecipes: [Recipe] = []
    @Published var unifiedGames: [UnifiedHubGame] = []
    @Published var unifiedGamesByID: [UUID: UnifiedHubGame] = [:]
    /// Arcane's play history: the Windows games' own sessions count in their play time and last played.
    weak var playHistory: PlaySessionStore? {
        didSet { rebuildUnifiedGames() }
    }
    /// Steam's count of each game in the Windows Steams GamePort can see (profiles, CrossOver bottles, Highball).
    private var windowsSteamPlaytime: [Int: LauncherPlaytime] = [:]
    /// Highball's own count of its games, by library id.
    private var highballPlaytime: [String: LauncherPlaytime] = [:]
    @Published var externalEnv: ExternalEnvironment = .empty
    @Published var communityVerdicts: [Int: [CommunityVerdict]] = [:]
    @Published var launchState: LaunchState = .idle
    @Published var busy: String?
    @Published var pendingStorageMove: PendingStorageMove?
    /// Storefront OAuth prompt presented as a Selene overlay in Settings.
    @Published var authPrompt: StorefrontKind?
    @Published var isMovingStorage = false
    @Published var storageMoveProgress: StorageMoveProgress?
    @Published var storageMoveCancelRequested = false
    var storageMoveCancellation: StorageMoveCancellationBox?
    var storageMoveErrorHandler: GamePortSettingsErrorHandler?
    /// Diagnostic console log for Windows Games inspection (never surfaced directly as a Spotlight error).
    @Published var statusLog: [String] = []
    /// Scoped per-game or per-profile Spotlight errors with Dismiss and Retry actions.
    @Published var gameErrors: [GamePortGameErrorKey: GamePortGameError] = [:]
    @Published var steamDownload: SteamDownloadSession?
    @Published var steamDownloadPresented = false
    /// A Windows game Play handed to Mac Steam, while GamePort watches for it (`startInMacSteam`).
    @Published var macSteamStart: MacSteamStart?
    /// Settings → Keep Steam in the background, mirrored by the shell for Mac Steam's Windows games.
    var keepsSteamInBackground = false
    /// Games Mac Steam did not start this time: Play uses another way for them until Mac Steam is tried again.
    @Published var macSteamStartFailed: Set<Int> = []

    private var profilesByRecipe: [String: Profile] = [:]
    private var labResultsByProfile: [String: [LabResult]] = [:]
    private var playSessionCache: [String: (modified: Date, sessions: [PlayRecord])] = [:]
    private var launchMonitorTask: Task<Void, Never>?
    var macSteamStartTask: Task<Void, Never>?
    var highballStartTask: Task<Void, Never>?
    private var steamDownloadTask: Task<Void, Never>?
    /// Watchdog that stops the launched game's Wine session if Arcane is force quit.
    private var launchGuard: Process?
    private var lastBridgeLaunch: (title: String, executable: URL, allowVACOverride: Bool, resolve: @Sendable (GamePort, @escaping ProgressHandler) throws -> String)?

    init() {
        communityVerdicts = gameport.telemetry.loadCachedVerdicts()
        // DepotDownloader is a separate process: quitting Arcane must not leave it downloading
        // on its own (a later download of the same game would then fight it for the files).
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let model = GamePortConsoleModel.shared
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
        // Defer full disk/engine/Steam discovery off the static `shared` dispatch_once initializer
        // so SwiftUI never re-enters `shared` during startup layout.
        Task { @MainActor in
            self.refresh()
            self.refreshCommunityVerdicts()
        }
    }

    func reloadStorage() {
        gameport = GamePort()
        communityVerdicts = gameport.telemetry.loadCachedVerdicts()
        refresh()
        refreshCommunityVerdicts()
    }

    /// Switches to the chosen folder when its drive came back, or to the internal one when it went away,
    /// and says so. Not while a game or a job runs: their files must not change place under them.
    func storageMayHaveChanged() {
        guard busy == nil, !launchState.isLaunching, steamDownload?.isActive != true else { return }
        if case .running = launchState { return }
        let wanted = Paths.default().root.standardizedFileURL.path
        guard wanted != gameport.paths.root.standardizedFileURL.path else {
            refresh()
            return
        }
        reloadStorage()
        if let offline = storageOffline {
            say("✗ The drive with your GamePort games is not connected (\(offline.path)). Connect it to play them.")
        } else {
            say("✓ Using your GamePort folder at \(gameport.paths.root.path)")
        }
    }

    func refresh() {
        storageOffline = StoragePreference.offlineRoot()
        storageInfo = StorageInfo.inspect(gameport.paths.root, isCustom: StoragePreference.load().customRoot != nil && storageOffline == nil)
        checks = gameport.doctor()
        installedEngines = gameport.engines.installed()
        engineCatalog = gameport.engineCatalog()
        recipes = gameport.catalog.sorted
        profiles = gameport.profiles.all()
        profilesByRecipe = Dictionary(
            profiles.compactMap { p in p.recipeID.map { ($0, p) } },
            uniquingKeysWith: { first, _ in first }
        )
        labResultsByProfile = profiles.reduce(into: [:]) { $0[$1.id] = gameport.profiles.labResults($1.id) }
        gptkAccepted = gameport.licenses.isAccepted("apple-gptk")
        telemetryEnabled = gameport.telemetry.load().enabled
        steamBase = (try? gameport.steamBase()).flatMap { $0.isReady ? $0.stamp : nil }
        x87Installed = gameport.x87sidecar.isInstalled
        x87Version = gameport.x87sidecar.versionString()
        aarchxInstalled = gameport.aarchx.isInstalled
        aarchxVersion = gameport.aarchx.versionString()
        bridgeStatus = gameport.steamBridge.status()
        crossOverInstallation = CrossOverSupport.detect()
        crossOverGames = CrossOverSupport.discoverBottleGames()
        epicInstalled = gameport.epic.isInstalled
        epicSignedIn = gameport.epic.isSignedIn
        gogInstalled = gameport.gog.isInstalled
        gogSignedIn = gameport.gog.isSignedIn
        storefrontGames = gameport.discoverStorefrontGames(includeUninstalledEpic: false)
        externalEnv = ExternalDiscovery.scan()
        let recipeByAppID = Dictionary(recipes.compactMap { r in r.steamAppID.map { ($0, r) } }, uniquingKeysWith: { first, _ in first })
        matchedOwnedSteamRecipes = externalEnv.macSteamOwnedGames.compactMap { recipeByAppID[$0.appID] }
        refreshPlaytime()
        if epicInstalled && epicSignedIn {
            refreshEpicLibrary()
        } else {
            epicAccount = nil
            epicLibrary = []
        }
    }

    func rebuildUnifiedGames() {
        var list = UnifiedHubGame.buildAll(
            profiles: profiles,
            recipes: recipes,
            externalEnv: externalEnv,
            crossOverInstallation: crossOverInstallation,
            crossOverGames: crossOverGames,
            storefrontGames: storefrontGames,
            epicLibrary: epicLibrary,
            steamDepot: gameport.steamDepot
        )
        list = list.map { $0.counting(launcherPlaytime(for: $0), history: playHistory) }
        unifiedGames = list
        unifiedGamesByID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Reads again what the launchers counted (a game just quit: its Steam or Highball wrote its time), then the tiles.
    func refreshPlaytime() {
        var prefixes = profiles.map { gameport.profiles.prefix($0.id) } + crossOverGames.map(\.bottlePath)
        if let home = externalEnv.highballHome {
            let bottles = home.appendingPathComponent("bottles", isDirectory: true)
            prefixes += Set(externalEnv.highballGames.map(\.environment)).map { bottles.appendingPathComponent($0, isDirectory: true) }
        }
        let folders = Set(prefixes.map { $0.standardizedFileURL }).map(LauncherPlaytimes.windowsSteamFolder(prefix:))
        windowsSteamPlaytime = LauncherPlaytimes.steam(folders: folders)
        highballPlaytime = externalEnv.highballHome.map { LauncherPlaytimes.highball(home: $0, games: externalEnv.highballGames) } ?? [:]
        rebuildUnifiedGames()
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
        Task.detached(priority: .utility) {
            let acct = epic.accountDisplayName()
            let games = (try? epic.listGames(includeUninstalled: true)) ?? []
            await MainActor.run {
                self.epicAccount = acct
                self.epicLibrary = games
                self.rebuildUnifiedGames()
            }
        }
    }

    func refreshCommunityVerdicts() {
        let telemetry = gameport.telemetry
        Task.detached(priority: .utility) {
            // Reports that could not be sent before (offline) go out first.
            await telemetry.flushOutbox()
            let fresh = await telemetry.refreshCommunityVerdicts()
            await MainActor.run { self.communityVerdicts = fresh }
        }
    }

    func profile(for recipe: Recipe) -> Profile? { profilesByRecipe[recipe.id] }

    /// The profile's recent sessions, newest first (kept on this Mac). Re-read only when the file changes,
    /// since Spotlight asks on every redraw.
    func playSessions(_ profileID: String) -> [PlayRecord] {
        let file = gameport.playHistory.file(profileID)
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
        if let cached = playSessionCache[profileID], cached.modified == modified { return cached.sessions }
        let sessions = gameport.playHistory.sessions(profileID)
        playSessionCache[profileID] = (modified, sessions)
        return sessions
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
    /// after a successful job and `onError` runs on the main actor after a failed job — always after `busy` is cleared
    /// and state is refreshed.
    func job(_ title: String,
             then: (@MainActor () -> Void)? = nil,
             onError: (@MainActor (Error) -> Void)? = nil,
             _ work: @escaping @Sendable (GamePort, @escaping ProgressHandler) async throws -> String?) {
        guard busy == nil else { return }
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
            await MainActor.run {
                switch outcome {
                case .success(let done):
                    self.say("✓ \(done ?? title)")
                case .failure(let error):
                    self.say("✗ \(error)")
                }
                self.busy = nil
                self.refresh()
                switch outcome {
                case .success:
                    then?()
                case .failure(let error):
                    onError?(error)
                }
            }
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
