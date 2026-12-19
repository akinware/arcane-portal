#!/usr/bin/env python3
"""Exercise the actual launch-options app route (Steam + Windows) without opening the app.

Compiles the real `setCatalogSteamLaunchArguments` method from `AppViewModel+Sources.swift`
against `NXLibraryCore` and `ArcanePorting`, and verifies legacy decode, migration,
presentation/URL hand-off, Steam reconciliation, Windows sidecar persistence, and relaunch.
Run after `swift test --build-system swiftbuild`, like `run_startup_recovery.py`.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
from products import BIN


def extract_method(path: str, signature: str) -> str:
    source = (ROOT / path).read_text()
    start = source.index(signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


set_steam_launch_args = extract_method(
    'Sources/NXLibrary/ViewModels/AppViewModel+Sources.swift',
    '@discardableResult\n    func setCatalogSteamLaunchArguments(',
)

HOST = r'''
import Foundation
import Observation
@testable import NXLibraryCore
@testable import ArcanePorting

func require(_ ok: @autoclosure () -> Bool, _ message: String) throws {
    if !ok() {
        throw NSError(domain: "LaunchOptionsAppCheck", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: message])
    }
}

final class LaunchOptionsRouteHost {
    let catalogRepository: CatalogRepository
    var catalogGames: [CatalogGame] = []
    var lastError: Error?

    init(repository: CatalogRepository) throws {
        self.catalogRepository = repository
        self.catalogGames = try repository.load().games
    }

    func applyCatalog(_ document: CatalogDocument) {
        catalogGames = document.games
    }

    func reportCatalogFailure(_ error: Error) {
        lastError = error
    }

    // ACTUAL_SET_STEAM_LAUNCH_ARGUMENTS
}

final class ObservationCounter: @unchecked Sendable {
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

@Observable
final class LaunchOptionsObservationHost {
    var launchOptionsByProfile: [String: WindowsGameLaunchOptions] = [:]
    var unrelatedCatalogCount: Int = 0

    private func assignIfChanged<T: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<LaunchOptionsObservationHost, T>,
        to value: T
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    func refresh(
        profiles: [(id: String, directory: URL, fallbackEnvironment: [String: String])],
        catalogCount: Int
    ) {
        let next = profiles.reduce(into: [String: WindowsGameLaunchOptions]()) { map, profile in
            map[profile.id] = WindowsLaunchOptionsStore.load(
                profileDirectory: profile.directory,
                fallbackEnvironment: profile.fallbackEnvironment
            )
        }
        assignIfChanged(\.launchOptionsByProfile, to: next)
        assignIfChanged(\.unrelatedCatalogCount, to: catalogCount)
    }

    func setLaunchArguments(_ rawArguments: String, for profileID: String, directory: URL, fallbackEnvironment: [String: String]) throws {
        var options = launchOptionsByProfile[profileID] ?? WindowsLaunchOptionsStore.load(
            profileDirectory: directory,
            fallbackEnvironment: fallbackEnvironment
        )
        options.launchArguments = LaunchArgumentParser.normalize(rawArguments)
        try WindowsLaunchOptionsStore.save(options, profileDirectory: directory)
        if launchOptionsByProfile[profileID] != options {
            launchOptionsByProfile[profileID] = options
        }
    }
}

@main struct LaunchOptionsAppCheck {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL

        // 1. Legacy library.json migration through ArcanePorting's real CatalogStore(directory:).
        let migratedDir = root.appendingPathComponent("migrated-profile", isDirectory: true)
        try fm.createDirectory(at: migratedDir, withIntermediateDirectories: true)
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        let legacyBytes = try legacyEncoder.encode(LibraryFile(schemaVersion: 1, games: []))
        try legacyBytes.write(to: migratedDir.appendingPathComponent("library.json"))

        let migratedStore = CatalogStore(directory: migratedDir)
        var migratedDoc = try migratedStore.loadOrMigrate()
        try require(migratedDoc.legacyOrigin.kind == .primary, "Expected legacy library.json migration")

        let steamRoot = root.appendingPathComponent("steam-library", isDirectory: true)
        try fm.createDirectory(at: steamRoot, withIntermediateDirectories: true)
        let migratedRepo = CatalogRepository(store: migratedStore)
        migratedDoc = try migratedRepo.configureSource(.steam, enabled: true, root: steamRoot)
        let migratedGame = SteamCatalogGame(appID: 570, name: "Dota 2")
        migratedDoc.games.append(CatalogGame(steam: migratedGame))
        _ = try migratedStore.save(migratedDoc, expectedRevision: migratedDoc.revision)

        let host1 = try LaunchOptionsRouteHost(repository: migratedRepo)
        let initialGame = try requireGame(host1.catalogGames, id: migratedGame.id)
        let initialPresentation = SteamOptionsPresentation(
            canPlay: true,
            hasApp: true,
            launchArguments: initialGame.steamGame?.launchArguments ?? ""
        )
        try require(initialPresentation.focusableRows(level: .main, origin: .spotlight).contains(.launchOptions),
                    "SteamOptionsPresentation missing .launchOptions row")
        try require(host1.setCatalogSteamLaunchArguments("  -novid -windowed  ", game: initialGame),
                    "setCatalogSteamLaunchArguments failed on migrated catalog")
        try require(host1.lastError == nil, "Unexpected catalog error: \(String(describing: host1.lastError))")

        let updatedGame = try requireGame(host1.catalogGames, id: migratedGame.id)
        try require(updatedGame.steamGame?.launchArguments == "-novid -windowed",
                    "Expected normalized launch arguments after route update")

        // Relaunch with a fresh CatalogStore(directory:) and verify persistence + Steam URL hand-off.
        let relaunchedStore1 = CatalogStore(directory: migratedDir)
        let relaunchedRepo1 = CatalogRepository(store: relaunchedStore1)
        let relaunchedHost1 = try LaunchOptionsRouteHost(repository: relaunchedRepo1)
        let relaunchedGame1 = try requireGame(relaunchedHost1.catalogGames, id: migratedGame.id)
        try require(relaunchedGame1.steamGame?.launchArguments == "-novid -windowed",
                    "Migrated Steam launch arguments did not survive relaunch")

        var playState = SteamPlayState()
        let handOff = playState.requestPlay(
            target: .steam(appID: 570),
            clientAvailable: true,
            now: Date(timeIntervalSince1970: 1_000_000),
            launchArguments: relaunchedGame1.steamGame?.launchArguments ?? ""
        )
        try require(handOff == .handOff(URL(string: "steam://run/570//-novid%20-windowed/")!, generation: 1),
                    "SteamPlayState hand-off URL mismatch: \(handOff)")

        // Survive Steam catalog rescan/reconciliation and a second relaunch.
        let currentDoc1 = try relaunchedRepo1.load()
        let steamSource = currentDoc1.source(.steam)!
        let snapshot = SteamLibrarySnapshot(
            libraries: [SteamLibraryObservation(root: steamRoot, isReadable: true, isComplete: true)],
            games: [
                SteamGameObservation(
                    appID: 570,
                    name: "Dota 2",
                    installationURL: steamRoot.appendingPathComponent("steamapps/common/dota 2 beta"),
                    libraryURL: steamRoot,
                    reportedSizeBytes: 2_048,
                    buildID: "99",
                    nativeApps: [],
                    state: .unavailable
                ),
            ],
            issues: []
        )
        _ = try relaunchedRepo1.applySteam(snapshot, expectedSource: steamSource)
        let postScanDoc = try CatalogStore(directory: migratedDir).loadOrMigrate()
        try require(postScanDoc.games.first(where: { $0.id == migratedGame.id })?.steamGame?.launchArguments == "-novid -windowed",
                    "Steam launch arguments lost during SteamCatalogReconciler rescan")

        // 2. Legacy catalog.json (without launchArguments) decode -> route update -> relaunch -> clear.
        let legacyCatalogDir = root.appendingPathComponent("legacy-catalog", isDirectory: true)
        try fm.createDirectory(at: legacyCatalogDir, withIntermediateDirectories: true)
        let legacyGameID = UUID()
        let legacyCatalogJSON = """
        {
          "schemaVersion": 1,
          "revision": "\(UUID().uuidString)",
          "legacyOrigin": { "kind": "absent" },
          "sources": [
            { "integration": "steam", "isEnabled": true, "rootURL": "\(steamRoot.absoluteString)" }
          ],
          "games": [
            {
              "integration": "steam",
              "personalization": { "namespace": "steam", "key": "steam-620" },
              "data": {
                "id": "\(legacyGameID.uuidString)",
                "appID": 620,
                "name": "Portal 2",
                "isFavorite": false,
                "isHidden": false,
                "hasBeenRecognized": true,
                "needsInstallationReview": false,
                "installations": []
              }
            }
          ]
        }
        """
        try Data(legacyCatalogJSON.utf8).write(to: legacyCatalogDir.appendingPathComponent("catalog.json"))

        let legacyHost = try LaunchOptionsRouteHost(repository: CatalogRepository(store: CatalogStore(directory: legacyCatalogDir)))
        let decodedLegacy = try requireGame(legacyHost.catalogGames, id: legacyGameID)
        try require(decodedLegacy.steamGame?.launchArguments == "", "Legacy catalog.json should default launchArguments to empty")
        try require(legacyHost.setCatalogSteamLaunchArguments(#"-title "Portal 2" -novid"#, game: decodedLegacy),
                    "Failed to update legacy catalog game launch arguments")

        let relaunchedLegacyHost = try LaunchOptionsRouteHost(repository: CatalogRepository(store: CatalogStore(directory: legacyCatalogDir)))
        let relaunchedLegacyGame = try requireGame(relaunchedLegacyHost.catalogGames, id: legacyGameID)
        try require(relaunchedLegacyGame.steamGame?.launchArguments == #"-title "Portal 2" -novid"#,
                    "Legacy catalog launch arguments did not survive relaunch")
        let activePresentation = SteamOptionsPresentation(
            canPlay: true,
            hasApp: true,
            launchArguments: relaunchedLegacyGame.steamGame?.launchArguments ?? ""
        )
        try require(activePresentation.about(.launchOptions)?.contains("Portal 2") == true,
                    "SteamOptionsPresentation about text did not reflect active launch arguments")

        try require(relaunchedLegacyHost.setCatalogSteamLaunchArguments("   ", game: relaunchedLegacyGame),
                    "Failed to clear launch arguments")
        let clearedReload = try CatalogStore(directory: legacyCatalogDir).loadOrMigrate()
        try require(clearedReload.games.first(where: { $0.id == legacyGameID })?.steamGame?.launchArguments == "",
                    "Cleared Steam launch arguments did not persist across relaunch")

        // 3. Windows launch-options store: legacy fallback -> partial JSON decode -> modern save -> relaunch -> redaction -> clear.
        let windowsProfileDir = root.appendingPathComponent("windows-profile", isDirectory: true)
        try fm.createDirectory(at: windowsProfileDir, withIntermediateDirectories: true)
        let fallbackEnv = ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b", "DXVK_HUD": "fps"]
        let hydrated = WindowsLaunchOptionsStore.load(profileDirectory: windowsProfileDir, fallbackEnvironment: fallbackEnv)
        try require(hydrated.environmentVariables.map(\.key) == ["DXVK_HUD", "WINEDLLOVERRIDES"],
                    "Windows legacy fallback hydration mismatch")

        try Data(#"{"environmentVariables":[{"key":"DXVK_HUD","value":"fps"}]}"#.utf8)
            .write(to: WindowsLaunchOptionsStore.fileURL(in: windowsProfileDir))
        let partial = WindowsLaunchOptionsStore.load(profileDirectory: windowsProfileDir, fallbackEnvironment: fallbackEnv)
        try require(partial.launchArguments == "" && partial.environmentVariables.map(\.key) == ["DXVK_HUD"],
                    "Windows legacy partial JSON decode failed")

        let modernWindows = WindowsGameLaunchOptions(
            launchArguments: #"  -dx11 -title "My Game"  "#,
            environmentVariables: [
                LaunchEnvironmentVariable(key: "DXVK_HUD", value: "fps"),
                LaunchEnvironmentVariable(key: "API_SECRET", value: "secret_token_98765"),
            ]
        )
        try WindowsLaunchOptionsStore.save(modernWindows, profileDirectory: windowsProfileDir)
        let relaunchedWindows = WindowsLaunchOptionsStore.load(profileDirectory: windowsProfileDir, fallbackEnvironment: ["STALE": "1"])
        try require(relaunchedWindows.tokenizedArguments == ["-dx11", "-title", "My Game"],
                    "Windows tokenized launch arguments did not survive relaunch")
        try require(relaunchedWindows.mergedEnvironment == ["DXVK_HUD": "fps", "API_SECRET": "secret_token_98765"],
                    "Windows environment variables did not survive relaunch")

        let report = LaunchArgumentParser.redactedDiagnosticReport(
            """
            ### GamePort Diagnostic Report

            #### Last 50 lines of game.log
            cmd: game.exe -dx11 --token=ARG_SENTINEL_99 -pin x7q
            env: API_SECRET=secret_token_98765 SHORT_PIN=9k2 TINY_FLAG=7
            bare: secret_token_98765 ARG_SENTINEL_99 9k2 x7q
            """,
            launchArguments: "-dx11 --token=ARG_SENTINEL_99 -pin x7q",
            environment: [
                "DXVK_HUD": "fps",
                "API_SECRET": "secret_token_98765",
                "SHORT_PIN": "9k2",
                "TINY_FLAG": "7",
            ]
        )
        try require(report.contains("4 arguments configured (values redacted)"),
                    "Diagnostic report did not export sanitized argument count metadata")
        try require(!report.contains("-dx11") && !report.contains("ARG_SENTINEL_99") && !report.contains("x7q"),
                    "Diagnostic report leaked launch argument values or sentinel secret")
        try require(report.contains("`API_SECRET=<redacted>`") && report.contains("`SHORT_PIN=<redacted>`") && report.contains("`TINY_FLAG=<redacted>`"),
                    "Diagnostic report missing redacted custom environment keys")
        try require(!report.contains("secret_token_98765") && !report.contains("9k2") && !report.contains("TINY_FLAG=7"),
                    "Diagnostic report leaked long or short custom environment values")

        // 4. Sidecar rollback when profile update fails after launch-options.json has written.
        struct SimulatedProfileError: Error {}
        let rollbackDir = root.appendingPathComponent("windows-rollback", isDirectory: true)
        try fm.createDirectory(at: rollbackDir, withIntermediateDirectories: true)
        let rollbackSidecar = WindowsLaunchOptionsStore.fileURL(in: rollbackDir)
        var freshThrew = false
        do {
            try WindowsLaunchOptionsStore.save(modernWindows, profileDirectory: rollbackDir) { _ in
                try require(fm.fileExists(atPath: rollbackSidecar.path), "Sidecar should exist before profile commit")
                throw SimulatedProfileError()
            }
        } catch is SimulatedProfileError {
            freshThrew = true
        }
        try require(freshThrew && !fm.fileExists(atPath: rollbackSidecar.path),
                    "Failed profile commit did not remove newly written sidecar")

        let baselineWindows = WindowsGameLaunchOptions(
            launchArguments: "-dx11",
            environmentVariables: [LaunchEnvironmentVariable(key: "DXVK_HUD", value: "fps")]
        )
        try WindowsLaunchOptionsStore.save(baselineWindows, profileDirectory: rollbackDir) { _ in }
        var updateThrew = false
        do {
            try WindowsLaunchOptionsStore.save(modernWindows, profileDirectory: rollbackDir) { _ in
                throw SimulatedProfileError()
            }
        } catch is SimulatedProfileError {
            updateThrew = true
        }
        let restored = WindowsLaunchOptionsStore.load(profileDirectory: rollbackDir)
        try require(updateThrew && restored.launchArguments == "-dx11" && restored.mergedEnvironment == ["DXVK_HUD": "fps"],
                    "Failed profile commit did not roll back existing sidecar to prior state")

        try WindowsLaunchOptionsStore.save(WindowsGameLaunchOptions(), profileDirectory: windowsProfileDir)
        let clearedWindows = WindowsLaunchOptionsStore.load(profileDirectory: windowsProfileDir, fallbackEnvironment: fallbackEnv)
        try require(clearedWindows.isEmpty, "Cleared Windows launch options re-hydrated stale fallback on relaunch")

        // 5. Per-title overrides + @Observable no-op refresh() together (saved, fallback-only, and partial legacy).
        let titleADir = root.appendingPathComponent("obs-title-a", isDirectory: true)
        let titleBDir = root.appendingPathComponent("obs-title-b", isDirectory: true)
        let titleCDir = root.appendingPathComponent("obs-title-c", isDirectory: true)
        for dir in [titleADir, titleBDir, titleCDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try WindowsLaunchOptionsStore.save(
            WindowsGameLaunchOptions(
                launchArguments: "-dx11 -novid",
                environmentVariables: [LaunchEnvironmentVariable(key: "DXVK_HUD", value: "fps")]
            ),
            profileDirectory: titleADir
        )
        try Data(#"{"environmentVariables":[{"key":"MTL_HUD_ENABLED","value":"1"}]}"#.utf8)
            .write(to: WindowsLaunchOptionsStore.fileURL(in: titleCDir))

        let observedProfiles: [(id: String, directory: URL, fallbackEnvironment: [String: String])] = [
            (id: "title-a", directory: titleADir, fallbackEnvironment: [:]),
            (id: "title-b", directory: titleBDir, fallbackEnvironment: ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b"]),
            (id: "title-c", directory: titleCDir, fallbackEnvironment: [:]),
        ]
        let obsHost = LaunchOptionsObservationHost()
        obsHost.refresh(profiles: observedProfiles, catalogCount: 3)
        try require(obsHost.launchOptionsByProfile["title-a"]?.launchArguments == "-dx11 -novid",
                    "Title A launch arguments missing after initial refresh")
        try require(obsHost.launchOptionsByProfile["title-b"]?.mergedEnvironment == ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b"],
                    "Title B fallback environment missing after initial refresh")
        try require(obsHost.launchOptionsByProfile["title-c"]?.mergedEnvironment == ["MTL_HUD_ENABLED": "1"],
                    "Title C partial legacy environment missing after initial refresh")

        let launchOptionsInvalidations = ObservationCounter()
        let unrelatedInvalidations = ObservationCounter()
        withObservationTracking {
            _ = obsHost.launchOptionsByProfile
        } onChange: {
            launchOptionsInvalidations.increment()
        }
        withObservationTracking {
            _ = obsHost.unrelatedCatalogCount
        } onChange: {
            unrelatedInvalidations.increment()
        }
        try obsHost.setLaunchArguments("-vulkan -windowed", for: "title-a", directory: titleADir, fallbackEnvironment: [:])
        try require(launchOptionsInvalidations.value == 1,
                    "Updating Title A launch arguments should invalidate launchOptionsByProfile once (got \(launchOptionsInvalidations.value))")
        try require(unrelatedInvalidations.value == 0,
                    "Updating Title A launch arguments must not invalidate unrelated tracked properties (got \(unrelatedInvalidations.value))")
        try require(obsHost.launchOptionsByProfile["title-b"]?.mergedEnvironment == ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b"],
                    "Updating Title A must not disturb Title B overrides")

        // No-op duplicate write + no-op refresh() reloading all 3 profiles from disk must emit 0 invalidations.
        let noOpInvalidations = ObservationCounter()
        withObservationTracking {
            _ = obsHost.launchOptionsByProfile
        } onChange: {
            noOpInvalidations.increment()
        }
        try obsHost.setLaunchArguments("-vulkan -windowed", for: "title-a", directory: titleADir, fallbackEnvironment: [:])
        obsHost.refresh(profiles: observedProfiles, catalogCount: 3)
        try require(noOpInvalidations.value == 0,
                    "No-op refresh() with saved, fallback-hydrated, and partial legacy per-title overrides emitted \(noOpInvalidations.value) invalidations")
        try require(unrelatedInvalidations.value == 0,
                    "No-op refresh() must not invalidate unrelated tracked properties (got \(unrelatedInvalidations.value))")

        print("Actual launch-options app route checks passed: legacy migration, decode, Steam route/reconcile/relaunch, Windows persistence/redaction/rollback/relaunch, and @Observable per-title overrides + no-op refresh.")
    }

    static func requireGame(_ games: [CatalogGame], id: UUID) throws -> CatalogGame {
        guard let game = games.first(where: { $0.id == id }) else {
            throw NSError(domain: "LaunchOptionsAppCheck", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Missing game \(id)"])
        }
        return game
    }
}
'''.replace('// ACTUAL_SET_STEAM_LAUNCH_ARGUMENTS', set_steam_launch_args)

with tempfile.TemporaryDirectory(prefix='catalog-launch-options-') as folder:
    scratch = Path(folder)
    swift = scratch / 'check.swift'
    swift.write_text(HOST)
    executable = scratch / 'check'
    subprocess.run(
        ['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(swift),
         str(BIN / 'NXLibraryCore.o'), str(BIN / 'ArcanePorting.o'), '-o', str(executable)],
        cwd=ROOT,
        check=True,
    )
    subprocess.run(
        [str(executable), str(scratch / 'fixtures')],
        check=True,
        env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)),
    )
