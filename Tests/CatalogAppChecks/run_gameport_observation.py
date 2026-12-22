#!/usr/bin/env python3
"""Check @Observable migration, @ObservationIgnored caches, and equality-guarded writes for GamePortConsoleModel.

Verifies static invariants across GamePortConsoleModel, HubPlayRoute, StorageMoveModel, and all 12
observing view files, then compiles and runs a Swift Observation (`withObservationTracking`)
regression and benchmark harness without windows, network, or player data.
"""
import os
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
        'baseUnifiedGames',
        'profilesByRecipe',
        'labResultsByProfile',
        'playSessionCache',
        'refreshCoordinator',
        'playtimeCoordinator',
        'gogLibraryCoordinator',
        'activeGOGAuthSession',
        'storageResolver',
        'pendingStorageRevalidation',
        'jobContextGeneration',
        'activeJobID',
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

    for storefront_prop in [
        'var authPrompt: StorefrontKind?',
        'var gogAccount: String?',
        'var gogLibrary: [StorefrontGame] = []',
        'var gogLibraryLoading = false',
        'var gogLibraryError: String?',
    ]:
        assert storefront_prop in model_src, f'GamePortConsoleModel must store tracked property `{storefront_prop}`'

    gog_refresh_start = model_src.index('func refreshGOGLibrary(')
    gog_refresh_end = model_src.index('func refreshCommunityVerdicts()', gog_refresh_start)
    gog_refresh_body = model_src[gog_refresh_start:gog_refresh_end]
    assert 'Task.detached' not in gog_refresh_body, (
        'refreshGOGLibrary() must not spawn untracked Task.detached tasks directly; route through gogLibraryCoordinator'
    )
    assert 'gogLibraryCoordinator.request(' in gog_refresh_body, (
        'refreshGOGLibrary() must route through gogLibraryCoordinator'
    )
    assert 'func signOutGOG()' in model_src, 'GamePortConsoleModel must provide signOutGOG() to invalidate in-flight GOG refreshes'
    assert 'gogLibraryCoordinator.cancel()' in model_src, 'cancelPendingRefreshes() must cancel gogLibraryCoordinator'
    assert 'gogLibraryCoordinator.invalidateAndClear()' in model_src, (
        'reloadStorage/signInGOG/signOutGOG must invalidate and clear gogLibraryCoordinator'
    )

    refresh_start = model_src.index('func refresh()')
    refresh_end = model_src.index('func rebuildUnifiedGames()', refresh_start)
    refresh_body = model_src[refresh_start:refresh_end]
    assert 'assignIfChanged(' in refresh_body, 'refresh() must guard assignments with assignIfChanged'
    assert 'assignIfChanged(\\.gogLibrary,' in refresh_body, (
        'refresh() must guard gogLibrary with equality check'
    )
    assert 'assignIfChanged(\\.gogLibraryLoading,' in refresh_body, (
        'refresh() must guard gogLibraryLoading with equality check'
    )
    assert 'assignIfChanged(\\.gogLibraryError,' in refresh_body, (
        'refresh() must guard gogLibraryError with equality check'
    )
    assert 'Self.checksEqual(' in refresh_body, 'refresh() must guard checks with equality check'
    assert 'Self.installedEnginesEqual(' in refresh_body, 'refresh() must guard installedEngines with equality check'
    assert 'Self.steamBaseEqual(' in refresh_body, 'refresh() must guard steamBase with equality check'

    settings_gp_src = (ROOT / 'Sources/NXLibrary/GamePort/SettingsGamePortSection.swift').read_text()
    assert 'gp.authPrompt = .epic' in settings_gp_src, (
        'SettingsGamePortSection must hand off Epic sign-in via gp.authPrompt = .epic'
    )
    settings_view_src = (ROOT / 'Sources/NXLibrary/Views/Settings/SettingsView.swift').read_text()
    assert 'if let kind = gp.authPrompt' in settings_view_src and 'gp.signInEpic(code: code)' in settings_view_src, (
        'SettingsView must observe gp.authPrompt and hand off the captured code to gp.signInEpic'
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
@testable import NXLibraryCore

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

struct StubGame: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
}

struct StubSnapshot: Sendable {
    let checksCount: Int
    let recipesCount: Int
    let profilesCount: Int
    let baseGames: [StubGame]
}

struct StubRefreshInput: Sendable {
    let gateKey: String?
    let snapshot: StubSnapshot
}

actor KeyedGate {
    private var entered: Set<String> = []
    private var enterWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var releaseWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var preReleased: Set<String> = []

    func enter(_ key: String) async {
        entered.insert(key)
        if let waiters = enterWaiters.removeValue(forKey: key) {
            for waiter in waiters { waiter.resume() }
        }
        if preReleased.remove(key) != nil {
            return
        }
        await withCheckedContinuation { releaseWaiters[key] = $0 }
    }

    func waitForEnter(_ key: String) async {
        if entered.contains(key) { return }
        await withCheckedContinuation { cont in
            if entered.contains(key) { cont.resume() } else { enterWaiters[key, default: []].append(cont) }
        }
    }

    func release(_ key: String) {
        if let cont = releaseWaiters.removeValue(forKey: key) {
            cont.resume()
        } else {
            preReleased.insert(key)
        }
    }
}

struct StubDownloadSession: Equatable {
    let appID: Int
    var progress: Double
}

struct StubMoveProgress: Equatable {
    var fraction: Double
    var currentItem: String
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
    var focusRecipeID: String?
    var authPrompt: String?
    var epicSignedIn = false
    var epicAccount: String?
    var epicLibrary: [StubGame] = []
    var gogLibrary: [StubGame] = []
    var gogLibraryLoading = false
    var gogLibraryError: String?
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

    @ObservationIgnored private var baseUnifiedGames: [StubGame] = []
    @ObservationIgnored private var profilesByRecipe: [String: String] = [:]
    @ObservationIgnored private var labResultsByProfile: [String: [String]] = [:]
    @ObservationIgnored private var playSessionCache: [String: Date] = [:]
    @ObservationIgnored private var launchMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var steamDownloadTask: Task<Void, Never>?
    @ObservationIgnored private var launchGuard: String?
    @ObservationIgnored private var currentRootKey = "/Volumes/DriveA/GamePort"
    @ObservationIgnored private var nextScanGateKey: String?
    @ObservationIgnored private var nextScanSnapshot = StubSnapshot(
        checksCount: 0,
        recipesCount: 0,
        profilesCount: 0,
        baseGames: []
    )
    @ObservationIgnored let scanGate = KeyedGate()
    @ObservationIgnored private var refreshCoordinator: CoalescedSnapshotRefresh<StubRefreshInput, StubSnapshot>!

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let storedFavorites = defaults.stringArray(forKey: Self.hubFavoritesKey) ?? []
        hubFavorites = Set(storedFavorites.compactMap(UUID.init(uuidString:)))
        let storedHidden = defaults.stringArray(forKey: Self.hubHiddenKey) ?? []
        hubHidden = Set(storedHidden.compactMap(UUID.init(uuidString:)))
        hubRunners = (defaults.dictionary(forKey: Self.hubRunnerKey) as? [String: String]) ?? [:]
        let gate = self.scanGate
        self.refreshCoordinator = CoalescedSnapshotRefresh(
            initialRootKey: self.currentRootKey,
            priority: .userInitiated,
            makeInput: { [weak self] in
                guard let self else {
                    return (
                        "/Volumes/DriveA/GamePort",
                        StubRefreshInput(
                            gateKey: nil,
                            snapshot: StubSnapshot(checksCount: 0, recipesCount: 0, profilesCount: 0, baseGames: [])
                        )
                    )
                }
                return (
                    self.currentRootKey,
                    StubRefreshInput(gateKey: self.nextScanGateKey, snapshot: self.nextScanSnapshot)
                )
            },
            work: { pass in
                if let gateKey = pass.input.gateKey {
                    await gate.enter(gateKey)
                }
                return pass.input.snapshot
            },
            apply: { [weak self] snapshot in
                self?.applyRefreshSnapshot(snapshot.output)
            }
        )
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

    var discardedStaleSnapshots: Int { refreshCoordinator.discardedStaleSnapshots }
    var completedScans: Int { refreshCoordinator.completedScans }

    func configureNextScan(rootKey: String? = nil, gateKey: String? = nil, snapshot: StubSnapshot) {
        if let rootKey { currentRootKey = rootKey }
        nextScanGateKey = gateKey
        nextScanSnapshot = snapshot
    }

    func invalidateRoot(_ rootKey: String, gateKey: String? = nil, snapshot: StubSnapshot) {
        currentRootKey = rootKey
        nextScanGateKey = gateKey
        nextScanSnapshot = snapshot
        refreshCoordinator.invalidate(rootKey: rootKey)
    }

    func requestBackgroundRefresh() {
        refreshCoordinator.request()
    }

    func refreshAsync() async {
        _ = await refreshCoordinator.requestAsync()
    }

    func applyRefreshSnapshot(_ snapshot: StubSnapshot) {
        assignIfChanged(\.checksCount, to: snapshot.checksCount)
        assignIfChanged(\.recipesCount, to: snapshot.recipesCount)
        assignIfChanged(\.profilesCount, to: snapshot.profilesCount)
        profilesByRecipe["recipe-1"] = "profile-1"
        labResultsByProfile["profile-1"] = ["ok"]
        playSessionCache["profile-1"] = Date()
        baseUnifiedGames = snapshot.baseGames
        launchMonitorTask?.cancel()
        steamDownloadTask?.cancel()
        launchGuard = "guard"
        rebuildUnifiedGames()
    }

    func rebuildUnifiedGames() {
        assignIfChanged(\.unifiedGames, to: baseUnifiedGames)
        let byID = Dictionary(baseUnifiedGames.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        assignIfChanged(\.unifiedGamesByID, to: byID)
        assignIfChanged(\.gogLibrary, to: gogLibrary)
        assignIfChanged(\.gogLibraryLoading, to: gogLibraryLoading)
        assignIfChanged(\.gogLibraryError, to: gogLibraryError)
    }

    func completeEpicSignIn(account: String, games: [StubGame]) {
        authPrompt = nil
        assignIfChanged(\.epicSignedIn, to: true)
        assignIfChanged(\.epicAccount, to: account)
        assignIfChanged(\.epicLibrary, to: games)
    }

    func refresh(games: [StubGame]) {
        applyRefreshSnapshot(StubSnapshot(
            checksCount: checksCount,
            recipesCount: recipesCount,
            profilesCount: profilesCount,
            baseGames: games
        ))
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
    static func main() async {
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

        // 2d. No-op background refresh() via CoalescedSnapshotRefresh with unchanged snapshot + @ObservationIgnored cache mutations
        let metadataHits = Counter()
        withObservationTracking {
            _ = model.checksCount
            _ = model.recipesCount
            _ = model.profilesCount
        } onChange: {
            metadataHits.increment()
        }
        model.configureNextScan(
            rootKey: "/Volumes/DriveA/GamePort",
            gateKey: nil,
            snapshot: StubSnapshot(checksCount: 0, recipesCount: 0, profilesCount: 0, baseGames: catalog)
        )
        await model.refreshAsync()
        require(spotlightHits.value == 0, "no-op background refreshAsync() caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "no-op background refreshAsync() caused 0 Collection invalidations (got \(collectionHits.value))")
        require(metadataHits.value == 0, "no-op background refreshAsync() caused 0 checks/recipes/profiles invalidations (got \(metadataHits.value))")

        // 2e. Superseded background scan: stale scan on DriveA finishes out of order after DriveB's unchanged snapshot
        let staleGame = StubGame(id: UUID(), title: "Stale Superseded Game")
        let gameC = StubGame(id: UUID(), title: "Hades II")
        model.configureNextScan(
            rootKey: "/Volumes/DriveA/GamePort",
            gateKey: "superseded-drive-a",
            snapshot: StubSnapshot(checksCount: 999, recipesCount: 999, profilesCount: 999, baseGames: [staleGame])
        )
        model.requestBackgroundRefresh()
        await model.scanGate.waitForEnter("superseded-drive-a")

        model.invalidateRoot(
            "/Volumes/DriveB/GamePort",
            gateKey: "replacement-drive-b",
            snapshot: StubSnapshot(checksCount: 0, recipesCount: 0, profilesCount: 0, baseGames: catalog)
        )
        let replacementTask = Task { @MainActor in
            await model.refreshAsync()
        }
        await model.scanGate.waitForEnter("replacement-drive-b")
        await model.scanGate.release("replacement-drive-b")
        await replacementTask.value

        let completedBeforeStale = model.completedScans
        await model.scanGate.release("superseded-drive-a")
        while model.completedScans < completedBeforeStale + 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(model.discardedStaleSnapshots == 1, "superseded out-of-order scan was discarded (got \(model.discardedStaleSnapshots))")
        require(model.unifiedGames == catalog && model.checksCount == 0, "superseded scan did not overwrite newer applied snapshot")
        require(spotlightHits.value == 0, "superseded scan + unchanged replacement caused 0 Spotlight invalidations (got \(spotlightHits.value))")
        require(collectionHits.value == 0, "superseded scan + unchanged replacement caused 0 Collection invalidations (got \(collectionHits.value))")
        require(metadataHits.value == 0, "superseded scan + unchanged replacement caused 0 checks/recipes/profiles invalidations (got \(metadataHits.value))")

        // 2f. Superseded scan with a changed replacement notifies once for the new snapshot and 0 times for the late stale scan
        let updatedCatalog = [gameA, gameB, gameC]
        model.configureNextScan(
            rootKey: "/Volumes/DriveB/GamePort",
            gateKey: "superseded-drive-b",
            snapshot: StubSnapshot(checksCount: 777, recipesCount: 777, profilesCount: 777, baseGames: [staleGame])
        )
        model.requestBackgroundRefresh()
        await model.scanGate.waitForEnter("superseded-drive-b")

        model.invalidateRoot(
            "/Volumes/DriveC/GamePort",
            gateKey: "replacement-drive-c",
            snapshot: StubSnapshot(checksCount: 3, recipesCount: 3, profilesCount: 3, baseGames: updatedCatalog)
        )
        let changedTask = Task { @MainActor in
            await model.refreshAsync()
        }
        await model.scanGate.waitForEnter("replacement-drive-c")
        await model.scanGate.release("replacement-drive-c")
        await changedTask.value
        require(spotlightHits.value == 1, "changed replacement snapshot notified Spotlight once (got \(spotlightHits.value))")
        require(collectionHits.value == 1, "changed replacement snapshot notified Collection once (got \(collectionHits.value))")
        require(metadataHits.value == 1, "changed replacement snapshot notified metadata observer once (got \(metadataHits.value))")

        let lateStaleCatalogHits = Counter()
        let lateStaleMetadataHits = Counter()
        withObservationTracking {
            _ = model.unifiedGames
            _ = model.unifiedGamesByID
        } onChange: {
            lateStaleCatalogHits.increment()
        }
        withObservationTracking {
            _ = model.checksCount
            _ = model.recipesCount
            _ = model.profilesCount
        } onChange: {
            lateStaleMetadataHits.increment()
        }
        let completedBeforeSecondStale = model.completedScans
        await model.scanGate.release("superseded-drive-b")
        while model.completedScans < completedBeforeSecondStale + 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(model.discardedStaleSnapshots == 2, "second superseded out-of-order scan was discarded (got \(model.discardedStaleSnapshots))")
        require(model.unifiedGames == updatedCatalog && model.checksCount == 3, "late stale scan did not overwrite changed replacement snapshot")
        require(lateStaleCatalogHits.value == 0, "late stale scan caused 0 catalog invalidations (got \(lateStaleCatalogHits.value))")
        require(lateStaleMetadataHits.value == 0, "late stale scan caused 0 metadata invalidations (got \(lateStaleMetadataHits.value))")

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

        // Verify Epic sign-in handoff (authPrompt -> signInEpic -> epicSignedIn/epicLibrary) and GOG equality guards
        let authPromptHits = Counter()
        let epicStateHits = Counter()
        let gogNoOpHits = Counter()
        let handoffSpotlightHits = Counter()
        withObservationTracking {
            _ = model.authPrompt
        } onChange: {
            authPromptHits.increment()
        }
        withObservationTracking {
            _ = model.unifiedGames
            _ = model.hubHidden
        } onChange: {
            handoffSpotlightHits.increment()
        }
        model.authPrompt = "epic"
        require(authPromptHits.value == 1, "Epic handoff setting authPrompt notified SettingsView observer (got \(authPromptHits.value))")
        require(handoffSpotlightHits.value == 0, "Epic authPrompt handoff caused 0 unrelated Spotlight invalidations (got \(handoffSpotlightHits.value))")

        withObservationTracking {
            _ = model.authPrompt
        } onChange: {
            authPromptHits.increment()
        }
        withObservationTracking {
            _ = model.epicSignedIn
            _ = model.epicAccount
            _ = model.epicLibrary
        } onChange: {
            epicStateHits.increment()
        }
        model.completeEpicSignIn(account: "player", games: [gameA])
        require(authPromptHits.value == 2, "clearing authPrompt on Epic connect notified SettingsView observer (got \(authPromptHits.value))")
        require(epicStateHits.value >= 1, "Epic sign-in completion notified storefront observers (got \(epicStateHits.value))")
        require(handoffSpotlightHits.value == 0, "Epic sign-in state update caused 0 unrelated Spotlight invalidations (got \(handoffSpotlightHits.value))")

        withObservationTracking {
            _ = model.gogLibrary
            _ = model.gogLibraryLoading
            _ = model.gogLibraryError
        } onChange: {
            gogNoOpHits.increment()
        }
        model.refresh(games: catalog)
        require(gogNoOpHits.value == 0, "no-op refresh() emitted 0 GOG library invalidations (got \(gogNoOpHits.value))")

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
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='arcane-gameport-observation-') as temporary:
        scratch = Path(temporary)
        host = scratch / 'check.swift'
        host.write_text(SWIFT_HARNESS)
        executable = scratch / 'check'
        subprocess.run(
            [
                'xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN),
                str(host),
                str(BIN / 'NXLibraryCore.o'),
                str(BIN / 'ArcanePorting.o'),
                '-o', str(executable),
            ],
            check=True,
        )
        result = subprocess.run(
            [str(executable)],
            check=False,
            env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)),
        )
        raise SystemExit(result.returncode)


if __name__ == '__main__':
    main()
