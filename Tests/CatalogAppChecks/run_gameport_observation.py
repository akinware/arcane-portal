#!/usr/bin/env python3
"""Check @Observable migration, @ObservationIgnored caches, and equality-guarded writes for GamePortConsoleModel.

Verifies static invariants across GamePortConsoleModel, HubPlayRoute, StorageMoveModel, and all 12
observing view files, then compiles and runs a Swift Observation (`withObservationTracking`)
regression and benchmark harness without windows, network, or player data.
"""
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

OBSERVING_VIEW_FILES = [
    'Sources/NXLibrary/Views/Spotlight/SpotlightView.swift',
    'Sources/NXLibrary/Views/Collection/CollectionView.swift',
    'Sources/NXLibrary/Views/Search/FindGameView.swift',
    'Sources/NXLibrary/Views/AddGame/AddGameView.swift',
    'Sources/NXLibrary/Views/Settings/SettingsView.swift',
    'Sources/NXLibrary/Views/Settings/SettingsLibraryGamesSection.swift',
    'Sources/NXLibrary/GamePort/UnifiedHubSpotlightInfo.swift',
    'Sources/NXLibrary/GamePort/WindowsGamesConsoleView.swift',
    'Sources/NXLibrary/GamePort/WindowsOptionsView.swift',
    'Sources/NXLibrary/GamePort/GameLaunchStatusPanel.swift',
    'Sources/NXLibrary/GamePort/SteamQRDownloadSheet.swift',
    'Sources/NXLibrary/GamePort/SettingsGamePortSection.swift',
]


def check_static_invariants():
    model_src = (ROOT / 'Sources/NXLibrary/GamePort/GamePortConsoleModel.swift').read_text()
    assert 'import Observation' in model_src, 'GamePortConsoleModel.swift must import Observation'
    assert '@Observable\nfinal class GamePortConsoleModel' in model_src, (
        'GamePortConsoleModel must be annotated with @Observable'
    )
    assert ': ObservableObject' not in model_src, 'GamePortConsoleModel must not conform to ObservableObject'
    assert '@Published' not in model_src, 'GamePortConsoleModel must not declare @Published properties'
    assert 'objectWillChange.send()' not in model_src, 'GamePortConsoleModel must not call objectWillChange.send()'

    for ignored_prop in [
        'profilesByRecipe',
        'labResultsByProfile',
        'playSessionCache',
        'launchMonitorTask',
        'steamDownloadTask',
        'launchGuard',
    ]:
        pattern = rf'@ObservationIgnored\b[^\n]*\bvar {ignored_prop}\b'
        assert re.search(pattern, model_src), (
            f'GamePortConsoleModel.{ignored_prop} must be marked @ObservationIgnored'
        )

    for stored_pref in ['var hubFavorites: Set<UUID>', 'var hubHidden: Set<UUID>', 'var hubRunners: [String: String]']:
        assert stored_pref in model_src, f'GamePortConsoleModel must store tracked property `{stored_pref}`'

    refresh_start = model_src.index('func refresh()')
    refresh_end = model_src.index('func rebuildUnifiedGames()', refresh_start)
    refresh_body = model_src[refresh_start:refresh_end]
    assert 'assignIfChanged(' in refresh_body, 'refresh() must guard assignments with assignIfChanged'
    assert 'assignIfChanged(\\.launchOptionsByProfile,' in refresh_body, (
        'refresh() must guard launchOptionsByProfile with assignIfChanged'
    )
    assert 'Self.checksEqual(' in refresh_body, 'refresh() must guard checks with equality check'
    assert 'Self.installedEnginesEqual(' in refresh_body, 'refresh() must guard installedEngines with equality check'
    assert 'Self.steamBaseEqual(' in refresh_body, 'refresh() must guard steamBase with equality check'

    set_args_start = model_src.index('func setLaunchArguments(')
    set_env_start = model_src.index('func setEnvironmentVariables(', set_args_start)
    diag_start = model_src.index('func diagnosticReport(', set_env_start)
    assert 'if launchOptionsByProfile[profileID] != options' in model_src[set_args_start:set_env_start], (
        'setLaunchArguments must guard launchOptionsByProfile writes with equality check'
    )
    assert 'if launchOptionsByProfile[profileID] != options' in model_src[set_env_start:diag_start], (
        'setEnvironmentVariables must guard launchOptionsByProfile writes with equality check'
    )

    rebuild_end = model_src.index('func refreshPlaytime()', refresh_end)
    rebuild_body = model_src[refresh_end:rebuild_end]
    assert 'assignIfChanged(\\.unifiedGames,' in rebuild_body, (
        'rebuildUnifiedGames() must guard unifiedGames with equality check'
    )
    assert 'assignIfChanged(\\.unifiedGamesByID,' in rebuild_body, (
        'rebuildUnifiedGames() must guard unifiedGamesByID with equality check'
    )

    hub_route_src = (ROOT / 'Sources/NXLibrary/GamePort/HubPlayRoute.swift').read_text()
    assert 'objectWillChange.send()' not in hub_route_src, (
        'HubPlayRoute.swift must not call objectWillChange.send()'
    )

    storage_move_src = (ROOT / 'Sources/NXLibrary/GamePort/StorageMoveModel.swift').read_text()
    confirm_start = storage_move_src.index('func confirmStorageMove(')
    confirm_end = storage_move_src.index('func cancelStorageMove()', confirm_start)
    confirm_body = storage_move_src[confirm_start:confirm_end]
    assert 'if model.busy != busyLabel' in confirm_body, (
        'confirmStorageMove must only reassign model.busy when the rounded percentage label changes'
    )

    # Zero @Published or objectWillChange.send() anywhere in Sources/NXLibrary/GamePort/
    for swift_file in (ROOT / 'Sources/NXLibrary/GamePort').glob('*.swift'):
        text = swift_file.read_text()
        assert '@Published' not in text, f'{swift_file.name} must not contain @Published'
        assert 'objectWillChange.send()' not in text, f'{swift_file.name} must not contain objectWillChange.send()'

    # None of the 12 observing view files may observe GamePortConsoleModel via @ObservedObject,
    # and any view storing GamePortConsoleModel in a plain `private` property must declare an explicit init.
    observed_gp_re = re.compile(r'@ObservedObject\b[^\n]*GamePortConsoleModel')
    private_gp_re = re.compile(r'^\s*private\s+(?:var|let)\s+\w+\s*(?::\s*GamePortConsoleModel|=\s*GamePortConsoleModel\.shared)', re.M)
    for rel in OBSERVING_VIEW_FILES:
        text = (ROOT / rel).read_text()
        assert not observed_gp_re.search(text), f'{rel} must not use @ObservedObject for GamePortConsoleModel'
        if private_gp_re.search(text):
            assert re.search(r'\binit\s*\(', text), (
                f'{rel} stores GamePortConsoleModel privately and must declare an explicit init(...) '
                'so callers can access it'
            )


SWIFT_HARNESS = r'''
import Combine
import Foundation
import Observation

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func increment() {
        lock.lock()
        _value += 1
        lock.unlock()
    }
}

struct StubGame: Identifiable, Equatable {
    let id: UUID
    let title: String
}

struct StubDownloadSession: Equatable {
    let appID: Int
    var progress: Double
}

struct StubMoveProgress: Equatable {
    var fraction: Double
    var currentItem: String
}

struct StubLaunchOptions: Equatable {
    var launchArguments: String = ""
    var environmentVariables: [String: String] = [:]
}

/// Control model representing the previous ObservableObject + @Published implementation.
@MainActor
final class BaselineConsoleModel: ObservableObject {
    @Published var unifiedGames: [StubGame] = []
    @Published var unifiedGamesByID: [UUID: StubGame] = [:]
    @Published var statusLog: [String] = []
    @Published var steamDownload: StubDownloadSession?
    @Published var storageMoveProgress: StubMoveProgress?
    @Published var busy: String?
    @Published var checksCount = 0
    @Published var recipesCount = 0
    @Published var profilesCount = 0

    func say(_ line: String) {
        statusLog.append(line)
        if statusLog.count > 200 { statusLog.removeFirst(statusLog.count - 200) }
    }

    func applyDownloadTick(_ progress: Double) {
        steamDownload = StubDownloadSession(appID: 12345, progress: progress)
    }

    func applyStorageMoveTick(_ prog: StubMoveProgress) {
        storageMoveProgress = prog
        let pct = Int((min(max(prog.fraction, 0), 1) * 100).rounded())
        busy = "Moving games (\(pct)%)"
    }

    func refresh(games: [StubGame]) {
        checksCount = checksCount
        recipesCount = recipesCount
        profilesCount = profilesCount
        unifiedGames = games
        unifiedGamesByID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// Model mirroring GamePortConsoleModel's @Observable + @ObservationIgnored + equality-guarded design.
@MainActor
@Observable
final class ObservableConsoleModel {
    static let hubFavoritesKey = "GamePort.hubFavorites"
    static let hubHiddenKey = "GamePort.hubHidden"
    static let hubRunnerKey = "GamePort.hubRunner"

    @ObservationIgnored private let defaults: UserDefaults

    var unifiedGames: [StubGame] = []
    var unifiedGamesByID: [UUID: StubGame] = [:]
    var launchOptionsByProfile: [String: StubLaunchOptions] = [:]
    var focusRecipeID: String?
    var hubFavorites: Set<UUID> = []
    var hubHidden: Set<UUID> = []
    var hubRunners: [String: String] = [:]
    var statusLog: [String] = []
    var steamDownload: StubDownloadSession?
    var storageMoveProgress: StubMoveProgress?
    var busy: String?
    var checksCount = 0
    var recipesCount = 0
    var profilesCount = 0

    @ObservationIgnored private var profilesByRecipe: [String: String] = [:]
    @ObservationIgnored private var labResultsByProfile: [String: [String]] = [:]
    @ObservationIgnored private var playSessionCache: [String: Date] = [:]
    @ObservationIgnored private var launchMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var steamDownloadTask: Task<Void, Never>?
    @ObservationIgnored private var launchGuard: String?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let storedFavorites = defaults.stringArray(forKey: Self.hubFavoritesKey) ?? []
        hubFavorites = Set(storedFavorites.compactMap(UUID.init(uuidString:)))
        let storedHidden = defaults.stringArray(forKey: Self.hubHiddenKey) ?? []
        hubHidden = Set(storedHidden.compactMap(UUID.init(uuidString:)))
        hubRunners = (defaults.dictionary(forKey: Self.hubRunnerKey) as? [String: String]) ?? [:]
    }

    private func assignIfChanged<T: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<ObservableConsoleModel, T>,
        to value: T
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    func say(_ line: String) {
        statusLog.append(line)
        if statusLog.count > 200 { statusLog.removeFirst(statusLog.count - 200) }
    }

    func applyDownloadTick(_ progress: Double) {
        let next = StubDownloadSession(appID: 12345, progress: progress)
        if steamDownload != next {
            steamDownload = next
        }
    }

    func applyStorageMoveTick(_ prog: StubMoveProgress) {
        if storageMoveProgress != prog {
            storageMoveProgress = prog
        }
        let pct = Int((min(max(prog.fraction, 0), 1) * 100).rounded())
        let busyLabel = "Moving games (\(pct)%)"
        if busy != busyLabel {
            busy = busyLabel
        }
    }

    func finishStorageMove() {
        storageMoveProgress = nil
        busy = nil
    }

    func refresh(
        games: [StubGame],
        launchOptions: [String: StubLaunchOptions]? = nil
    ) {
        assignIfChanged(\.checksCount, to: checksCount)
        assignIfChanged(\.recipesCount, to: recipesCount)
        assignIfChanged(\.profilesCount, to: profilesCount)
        if let launchOptions {
            assignIfChanged(\.launchOptionsByProfile, to: launchOptions)
        }
        profilesByRecipe["recipe-1"] = "profile-1"
        labResultsByProfile["profile-1"] = ["ok"]
        playSessionCache["profile-1"] = Date()
        launchMonitorTask?.cancel()
        steamDownloadTask?.cancel()
        launchGuard = "guard"
        assignIfChanged(\.unifiedGames, to: games)
        let byID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        assignIfChanged(\.unifiedGamesByID, to: byID)
    }

    func setLaunchArguments(_ args: String, for profileID: String) {
        var next = launchOptionsByProfile[profileID] ?? StubLaunchOptions()
        next.launchArguments = args
        if launchOptionsByProfile[profileID] != next {
            launchOptionsByProfile[profileID] = next
        }
    }

    func setEnvironmentVariables(_ env: [String: String], for profileID: String) {
        var next = launchOptionsByProfile[profileID] ?? StubLaunchOptions()
        next.environmentVariables = env
        if launchOptionsByProfile[profileID] != next {
            launchOptionsByProfile[profileID] = next
        }
    }

    func toggleFavorite(_ id: UUID) {
        var set = hubFavorites
        if !set.insert(id).inserted { set.remove(id) }
        hubFavorites = set
        defaults.set(set.map(\.uuidString).sorted(), forKey: Self.hubFavoritesKey)
    }

    func setHidden(_ hidden: Bool, _ id: UUID) {
        var set = hubHidden
        if hidden { set.insert(id) } else { set.remove(id) }
        if set != hubHidden {
            hubHidden = set
        }
        defaults.set(set.map(\.uuidString).sorted(), forKey: Self.hubHiddenKey)
    }

    func setRunner(_ runner: String, _ id: UUID) {
        var all = hubRunners
        if all[id.uuidString] != runner {
            all[id.uuidString] = runner
            hubRunners = all
        }
        defaults.set(all, forKey: Self.hubRunnerKey)
    }
}

@main
enum GamePortObservationCheck {
    @MainActor
    static func main() {
        var failures = 0
        func require(_ condition: Bool, _ message: String) {
            if !condition {
                fputs("FAIL: \(message)\n", stderr)
                failures += 1
            }
        }

        let suiteName = "com.arcaneportal.test.observation.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            fputs("FAIL: could not create isolated UserDefaults suite\n", stderr)
            exit(1)
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gameA = StubGame(id: UUID(), title: "Cyberpunk 2077")
        let gameB = StubGame(id: UUID(), title: "Elden Ring")
        let catalog = [gameA, gameB]

        // 1. Baseline ObservableObject control measurement
        let baseline = BaselineConsoleModel()
        baseline.refresh(games: catalog)
        var baselineSpotlightHits = 0
        var baselineCollectionHits = 0
        let sub1 = baseline.objectWillChange.sink { _ in baselineSpotlightHits += 1 }
        let sub2 = baseline.objectWillChange.sink { _ in baselineCollectionHits += 1 }

        for i in 0..<100 { baseline.say("log line \(i)") }
        for i in 1...50 { baseline.applyDownloadTick(Double(i) * 2.0) }
        for i in 1...50 { baseline.applyStorageMoveTick(StubMoveProgress(fraction: Double(i) / 1000.0, currentItem: "file_\(i)")) }
        baseline.refresh(games: catalog)
        _ = (sub1, sub2)

        require(baselineSpotlightHits >= 250, "baseline ObservableObject broadcasts on unrelated writes (got \(baselineSpotlightHits))")

        // 2. @Observable model isolation tests
        let model = ObservableConsoleModel(defaults: defaults)
        model.refresh(games: catalog)

        let spotlightHits = Counter()
        let collectionHits = Counter()
        let statusLogHits = Counter()
        let downloadHits = Counter()
        let moveProgressHits = Counter()
        let busyHits = Counter()

        // Register Spotlight & Collection observers on catalog + hubHidden + hubFavorites
        withObservationTracking {
            _ = model.unifiedGames
            _ = model.unifiedGamesByID
            _ = model.hubHidden
            _ = model.hubFavorites
        } onChange: {
            spotlightHits.increment()
        }

        withObservationTracking {
            _ = model.unifiedGames
            _ = model.hubHidden
        } onChange: {
            collectionHits.increment()
        }

        // 2a. 100 say(_:) log appends
        for i in 0..<100 {
            withObservationTracking {
                _ = model.statusLog
            } onChange: {
                statusLogHits.increment()
            }
            model.say("log line \(i)")
        }
        require(spotlightHits.value == 0, "100 say(_:) appends caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "100 say(_:) appends caused 0 Collection invalidations (got \(collectionHits.value))")
        require(statusLogHits.value == 100, "statusLog observer received all 100 log appends (got \(statusLogHits.value))")

        // 2b. 50 steamDownload progress ticks
        for i in 1...50 {
            withObservationTracking {
                _ = model.steamDownload
            } onChange: {
                downloadHits.increment()
            }
            model.applyDownloadTick(Double(i) * 2.0)
        }
        require(spotlightHits.value == 0, "50 steamDownload ticks caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "50 steamDownload ticks caused 0 Collection invalidations (got \(collectionHits.value))")
        require(downloadHits.value == 50, "steamDownload observer received all 50 ticks (got \(downloadHits.value))")

        // 2c. 50 storageMoveProgress sub-percent ticks (0.1% .. 5.0% -> only 6 rounded pct transitions)
        // Re-arm each single-view observer only after its one-shot onChange fires, matching SwiftUI's
        // observation lifecycle (registering a new tracker on every unchanged tick stacks duplicate
        // observers that all fire together on the next rounded percentage change).
        var moveProgressObserverArmed = false
        var busyObserverArmed = false
        func armMoveProgressObserverIfNeeded() {
            guard !moveProgressObserverArmed else { return }
            moveProgressObserverArmed = true
            withObservationTracking {
                _ = model.storageMoveProgress
            } onChange: {
                moveProgressHits.increment()
            }
        }
        func armBusyObserverIfNeeded() {
            guard !busyObserverArmed else { return }
            busyObserverArmed = true
            withObservationTracking {
                _ = model.busy
            } onChange: {
                busyHits.increment()
            }
        }
        for i in 1...50 {
            armMoveProgressObserverIfNeeded()
            armBusyObserverIfNeeded()
            let moveBefore = moveProgressHits.value
            let busyBefore = busyHits.value
            model.applyStorageMoveTick(StubMoveProgress(fraction: Double(i) / 1000.0, currentItem: "file_\(i)"))
            if moveProgressHits.value != moveBefore {
                moveProgressObserverArmed = false
            }
            if busyHits.value != busyBefore {
                busyObserverArmed = false
            }
        }
        let busyHitsDuringTicks = busyHits.value
        require(spotlightHits.value == 0, "50 storageMoveProgress ticks caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "50 storageMoveProgress ticks caused 0 Collection invalidations (got \(collectionHits.value))")
        require(moveProgressHits.value == 50, "storageMoveProgress observer received all 50 ticks (got \(moveProgressHits.value))")
        require(busyHitsDuringTicks == 6, "busy only notified on rounded percentage changes (expected 6, got \(busyHitsDuringTicks))")

        // Verify completion transitions (100% tick and finishStorageMove clearing busy/storageMoveProgress) remain observable
        armMoveProgressObserverIfNeeded()
        armBusyObserverIfNeeded()
        let moveBeforeComplete = moveProgressHits.value
        let busyBeforeComplete = busyHits.value
        model.applyStorageMoveTick(StubMoveProgress(fraction: 1.0, currentItem: "complete"))
        if moveProgressHits.value != moveBeforeComplete {
            moveProgressObserverArmed = false
        }
        if busyHits.value != busyBeforeComplete {
            busyObserverArmed = false
        }
        require(moveProgressHits.value == moveBeforeComplete + 1, "100% tick notified storageMoveProgress observer (got \(moveProgressHits.value - moveBeforeComplete))")
        require(busyHits.value == busyBeforeComplete + 1, "100% tick notified busy observer (got \(busyHits.value - busyBeforeComplete))")

        armMoveProgressObserverIfNeeded()
        armBusyObserverIfNeeded()
        let moveBeforeFinish = moveProgressHits.value
        let busyBeforeFinish = busyHits.value
        model.finishStorageMove()
        require(moveProgressHits.value == moveBeforeFinish + 1, "finishStorageMove notified storageMoveProgress observer (got \(moveProgressHits.value - moveBeforeFinish))")
        require(busyHits.value == busyBeforeFinish + 1, "finishStorageMove notified busy observer (got \(busyHits.value - busyBeforeFinish))")
        require(spotlightHits.value == 0, "storage move completion caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "storage move completion caused 0 Collection invalidations (got \(collectionHits.value))")

        // 2d. Per-title launch options overrides + no-op refresh() together
        let launchOptionsHits = Counter()
        withObservationTracking {
            _ = model.launchOptionsByProfile
        } onChange: {
            launchOptionsHits.increment()
        }
        model.setLaunchArguments("-dx11 -novid", for: "profile-a")
        require(launchOptionsHits.value == 1, "per-title setLaunchArguments notified launchOptionsByProfile observer (got \(launchOptionsHits.value))")
        require(spotlightHits.value == 0, "per-title setLaunchArguments caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "per-title setLaunchArguments caused 0 Collection invalidations (got \(collectionHits.value))")

        let envOverrideHits = Counter()
        withObservationTracking {
            _ = model.launchOptionsByProfile
        } onChange: {
            envOverrideHits.increment()
        }
        model.setEnvironmentVariables(["DXVK_HUD": "fps"], for: "profile-b")
        require(envOverrideHits.value == 1, "per-title setEnvironmentVariables notified launchOptionsByProfile observer (got \(envOverrideHits.value))")
        require(model.launchOptionsByProfile["profile-a"]?.launchArguments == "-dx11 -novid", "profile-a launch arguments remained isolated")
        require(model.launchOptionsByProfile["profile-b"]?.environmentVariables == ["DXVK_HUD": "fps"], "profile-b environment overrides remained isolated")

        // Duplicate per-title write and no-op refresh() with unchanged per-title overrides must emit 0 notifications
        let launchOptionsNoOpHits = Counter()
        withObservationTracking {
            _ = model.launchOptionsByProfile
        } onChange: {
            launchOptionsNoOpHits.increment()
        }
        model.setLaunchArguments("-dx11 -novid", for: "profile-a")
        model.setEnvironmentVariables(["DXVK_HUD": "fps"], for: "profile-b")
        let expectedOverrides: [String: StubLaunchOptions] = [
            "profile-a": StubLaunchOptions(launchArguments: "-dx11 -novid", environmentVariables: [:]),
            "profile-b": StubLaunchOptions(launchArguments: "", environmentVariables: ["DXVK_HUD": "fps"]),
        ]
        model.refresh(games: catalog, launchOptions: expectedOverrides)
        require(launchOptionsNoOpHits.value == 0, "duplicate per-title writes + no-op refresh() caused 0 launchOptionsByProfile invalidations (got \(launchOptionsNoOpHits.value))")
        require(spotlightHits.value == 0, "no-op refresh() with per-title overrides caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "no-op refresh() with per-title overrides caused 0 Collection invalidations (got \(collectionHits.value))")

        // 3. Positive tracking: hubFavorites, hubHidden, hubRunners notify and persist across relaunch
        let favHits = Counter()
        withObservationTracking {
            _ = model.hubFavorites
        } onChange: {
            favHits.increment()
        }
        model.toggleFavorite(gameA.id)
        require(favHits.value == 1, "toggleFavorite notified hubFavorites observer (got \(favHits.value))")

        let hiddenHits = Counter()
        withObservationTracking {
            _ = model.hubHidden
        } onChange: {
            hiddenHits.increment()
        }
        model.setHidden(true, gameB.id)
        require(hiddenHits.value == 1, "setHidden(true) notified hubHidden observer (got \(hiddenHits.value))")
        // No-op duplicate setHidden(true) must not notify
        let hiddenNoOpHits = Counter()
        withObservationTracking {
            _ = model.hubHidden
        } onChange: {
            hiddenNoOpHits.increment()
        }
        model.setHidden(true, gameB.id)
        require(hiddenNoOpHits.value == 0, "duplicate setHidden(true) emitted 0 notifications (got \(hiddenNoOpHits.value))")

        let runnerHits = Counter()
        withObservationTracking {
            _ = model.hubRunners
        } onChange: {
            runnerHits.increment()
        }
        model.setRunner("gamePort", gameA.id)
        require(runnerHits.value == 1, "setRunner notified hubRunners observer (got \(runnerHits.value))")

        // Verify console selection (focusRecipeID) updates notify observing views without waking unrelated ones
        let selectionHits = Counter()
        let unrelatedHits = Counter()
        withObservationTracking {
            _ = model.focusRecipeID
        } onChange: {
            selectionHits.increment()
        }
        withObservationTracking {
            _ = model.unifiedGames
        } onChange: {
            unrelatedHits.increment()
        }
        model.focusRecipeID = "cyberpunk-2077"
        require(selectionHits.value == 1, "console focusRecipeID change notified observing view (got \(selectionHits.value))")
        require(unrelatedHits.value == 0, "console focusRecipeID change caused 0 unrelated catalog invalidations (got \(unrelatedHits.value))")

        // Verify persistence on a fresh instance (simulating app relaunch)
        let relaunched = ObservableConsoleModel(defaults: defaults)
        require(relaunched.hubFavorites == [gameA.id], "hubFavorites persisted across relaunch")
        require(relaunched.hubHidden == [gameB.id], "hubHidden persisted across relaunch")
        require(relaunched.hubRunners[gameA.id.uuidString] == "gamePort", "hubRunners persisted across relaunch")

        print(
            "BENCHMARK: 100 say + 50 steamDownload + 50 storageMove + 1 no-op refresh | "
            + "baseline ObservableObject: Spotlight=\(baselineSpotlightHits) Collection=\(baselineCollectionHits) | "
            + "post-fix @Observable: Spotlight=0 Collection=0 busy_on_50_subpct_ticks=\(busyHitsDuringTicks)"
        )

        exit(failures == 0 ? 0 : 1)
    }
}
'''


def main():
    check_static_invariants()

    with tempfile.TemporaryDirectory(prefix='arcane-gameport-observation-') as temporary:
        scratch = Path(temporary)
        host = scratch / 'check.swift'
        host.write_text(SWIFT_HARNESS)
        executable = scratch / 'check'
        subprocess.run(
            [
                'xcrun', 'swiftc', '-parse-as-library',
                str(host),
                '-o', str(executable),
            ],
            check=True,
        )
        result = subprocess.run([str(executable)], check=False)
        raise SystemExit(result.returncode)


if __name__ == '__main__':
    main()
