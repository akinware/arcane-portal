import XCTest
@testable import NXLibraryCore

final class GameLaunchOptionsTests: XCTestCase {
    // MARK: - Argument Tokenization

    func testTokenizeHandlesPlainAndWhitespaceTrimmedArguments() {
        XCTAssertEqual(LaunchArgumentParser.tokenize(""), [])
        XCTAssertEqual(LaunchArgumentParser.tokenize("   \t\n  "), [])
        XCTAssertEqual(LaunchArgumentParser.tokenize("  -dx11   -windowed  -novid "), ["-dx11", "-windowed", "-novid"])
    }

    func testTokenizeSupportsSingleAndDoubleQuotesAndEscapes() {
        XCTAssertEqual(
            LaunchArgumentParser.tokenize(#"-dx11 -title "My Game" -user 'Player One'"#),
            ["-dx11", "-title", "My Game", "-user", "Player One"]
        )
        XCTAssertEqual(
            LaunchArgumentParser.tokenize(#"-msg "Hello \"World\"" -path C:\Games\My\ Game"#),
            ["-msg", #"Hello "World""#, "-path", "C:GamesMy Game"]
        )
        XCTAssertEqual(
            LaunchArgumentParser.tokenize(#"-override 'a="b c"' -flag"#),
            ["-override", #"a="b c""#, "-flag"]
        )
    }

    // MARK: - Environment Variable Validation & Merging

    func testPOSIXEnvironmentKeyValidation() {
        for valid in ["WINEDLLOVERRIDES", "_CUSTOM", "DXVK_HUD", "a1_b2", "MTL_HUD_ENABLED"] {
            XCTAssertTrue(LaunchArgumentParser.isValidEnvironmentKey(valid), "Expected valid key: \(valid)")
            XCTAssertNil(LaunchArgumentParser.environmentKeyError(for: valid))
        }
        for invalid in ["", "   ", "1ABC", "FOO-BAR", "FOO BAR", "A=B", "$HOME", "FOO.BAR"] {
            XCTAssertFalse(LaunchArgumentParser.isValidEnvironmentKey(invalid), "Expected invalid key: \(invalid)")
            XCTAssertNotNil(LaunchArgumentParser.environmentKeyError(for: invalid))
        }
    }

    func testMergedEnvironmentPreservesOrderAndSkipsInvalidKeys() {
        let pairs = [
            LaunchEnvironmentVariable(key: "WINEDLLOVERRIDES", value: "d3dcompiler_47=n"),
            LaunchEnvironmentVariable(key: "1INVALID", value: "ignored"),
            LaunchEnvironmentVariable(key: "DXVK_HUD", value: "fps"),
            LaunchEnvironmentVariable(key: "WINEDLLOVERRIDES", value: "d3dcompiler_47=n,b"),
        ]
        let merged = LaunchArgumentParser.mergedEnvironment(from: pairs)
        XCTAssertEqual(merged, [
            "WINEDLLOVERRIDES": "d3dcompiler_47=n,b",
            "DXVK_HUD": "fps",
        ])
    }

    // MARK: - Steam URL Encoding

    func testSteamLaunchURLKeepsPlainFormatWhenArgumentsEmpty() {
        XCTAssertEqual(SteamPlayState.launchURL(appID: 570)?.absoluteString, "steam://run/570")
        XCTAssertEqual(SteamPlayState.launchURL(appID: 570, launchArguments: "")?.absoluteString, "steam://run/570")
        XCTAssertEqual(SteamPlayState.launchURL(appID: 570, launchArguments: "   \n ")?.absoluteString, "steam://run/570")
        XCTAssertNil(SteamPlayState.launchURL(appID: 0, launchArguments: "-novid"))
    }

    func testSteamLaunchURLPercentEncodesNonEmptyArguments() {
        let simple = SteamPlayState.launchURL(appID: 570, launchArguments: "  -windowed -novid  ")
        XCTAssertEqual(simple?.absoluteString, "steam://run/570//-windowed%20-novid/")

        let special = SteamPlayState.launchURL(appID: 620, launchArguments: #"-title "Portal 2" -path a/b?c#d 100%"#)
        XCTAssertEqual(
            special?.absoluteString,
            "steam://run/620//-title%20%22Portal%202%22%20-path%20a%2Fb%3Fc%23d%20100%25/"
        )
    }

    func testSteamPlayStateForwardsLaunchArgumentsIntoHandOffURL() {
        var state = SteamPlayState()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let request = state.requestPlay(
            target: .steam(appID: 570),
            clientAvailable: true,
            now: t0,
            launchArguments: "-novid -windowed"
        )
        XCTAssertEqual(request, .handOff(URL(string: "steam://run/570//-novid%20-windowed/")!, generation: 1))
    }

    // MARK: - Backward-Compatible Persistence

    func testWindowsGameLaunchOptionsDecodesLegacyEmptyJSON() throws {
        let decoded = try JSONDecoder().decode(WindowsGameLaunchOptions.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.launchArguments, "")
        XCTAssertEqual(decoded.environmentVariables, [])
        XCTAssertTrue(decoded.isEmpty)
    }

    func testWindowsLaunchOptionsStoreRoundTripAndFallbackHydration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Without launch-options.json, hydrates deterministically from profile.environment.
        let hydrated = WindowsLaunchOptionsStore.load(
            profileDirectory: dir,
            fallbackEnvironment: ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b", "DXVK_HUD": "fps"]
        )
        XCTAssertEqual(hydrated.launchArguments, "")
        XCTAssertEqual(hydrated.environmentVariables.map(\.key), ["DXVK_HUD", "WINEDLLOVERRIDES"])
        XCTAssertEqual(hydrated.mergedEnvironment["WINEDLLOVERRIDES"], "d3dcompiler_47=n,b")

        // Saving persists both arguments and ordered env vars.
        let saved = WindowsGameLaunchOptions(
            launchArguments: "  -dx11 -windowed  ",
            environmentVariables: [
                LaunchEnvironmentVariable(key: " WINEDLLOVERRIDES ", value: "d3dcompiler_47=n,b"),
                LaunchEnvironmentVariable(key: "DXVK_ASYNC", value: "1"),
            ]
        )
        try WindowsLaunchOptionsStore.save(saved, profileDirectory: dir)
        let reloaded = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: [:])
        XCTAssertEqual(reloaded.launchArguments, "-dx11 -windowed")
        XCTAssertEqual(reloaded.environmentVariables.map(\.key), ["WINEDLLOVERRIDES", "DXVK_ASYNC"])
        XCTAssertEqual(reloaded.environmentVariables.map(\.value), ["d3dcompiler_47=n,b", "1"])
    }

    func testSteamCatalogGameDecodesLegacyJSONWithoutLaunchArguments() throws {
        let id = UUID()
        let legacyJSON = """
        {
          "id": "\(id.uuidString)",
          "appID": 570,
          "name": "Dota 2",
          "isFavorite": true,
          "isHidden": false,
          "hasBeenRecognized": true,
          "needsInstallationReview": false,
          "installations": []
        }
        """
        let decoded = try JSONDecoder().decode(SteamCatalogGame.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, id)
        XCTAssertEqual(decoded.appID, 570)
        XCTAssertEqual(decoded.launchArguments, "")
        XCTAssertTrue(decoded.isFavorite)
    }

    func testCatalogRepositoryPersistsSteamLaunchArgumentsAcrossReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let store = CatalogStore(directory: dir, kinds: .base, legacy: nil)
        var doc = try store.loadOrMigrate()
        let steamGame = SteamCatalogGame(appID: 570, name: "Dota 2")
        doc.games = [CatalogGame(steam: steamGame)]
        _ = try store.save(doc, expectedRevision: doc.revision)

        let repo = CatalogRepository(store: store)
        let updated = try repo.setSteamLaunchArguments("  -novid -windowed  ", for: steamGame.id)
        XCTAssertEqual(updated.games.first?.steamGame?.launchArguments, "-novid -windowed")

        // Simulate app relaunch with a fresh store and repository instance.
        let relaunchedRepo = CatalogRepository(store: CatalogStore(directory: dir, kinds: .base, legacy: nil))
        let reloaded = try relaunchedRepo.load()
        XCTAssertEqual(reloaded.games.first?.steamGame?.launchArguments, "-novid -windowed")

        let cleared = try relaunchedRepo.setSteamLaunchArguments("   ", for: steamGame.id)
        XCTAssertEqual(cleared.games.first?.steamGame?.launchArguments, "")
        let afterClear = try CatalogRepository(store: CatalogStore(directory: dir, kinds: .base, legacy: nil)).load()
        XCTAssertEqual(afterClear.games.first?.steamGame?.launchArguments, "")
    }

    func testLegacyCatalogJSONWithoutLaunchArgumentsSurvivesDecodeUpdateReconcileAndRelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let steamRoot = dir.appendingPathComponent("steam-root", isDirectory: true)
        try FileManager.default.createDirectory(at: steamRoot, withIntermediateDirectories: true)
        let resolvedSteamRoot = steamRoot.resolvingSymlinksInPath().standardizedFileURL

        let gameID = UUID()
        let revision = UUID()
        let legacyCatalogJSON = """
        {
          "schemaVersion": 1,
          "revision": "\(revision.uuidString)",
          "legacyOrigin": { "kind": "absent" },
          "sources": [
            { "integration": "steam", "isEnabled": true, "rootURL": "\(resolvedSteamRoot.absoluteString)" }
          ],
          "games": [
            {
              "integration": "steam",
              "personalization": { "namespace": "steam", "key": "steam-620" },
              "data": {
                "id": "\(gameID.uuidString)",
                "appID": 620,
                "name": "Portal 2",
                "isFavorite": true,
                "isHidden": false,
                "hasBeenRecognized": true,
                "needsInstallationReview": false,
                "installations": []
              }
            }
          ]
        }
        """
        try Data(legacyCatalogJSON.utf8).write(to: dir.appendingPathComponent("catalog.json"))

        // 1. Decode legacy catalog.json (no launchArguments key).
        let store = CatalogStore(directory: dir, kinds: .base, legacy: nil)
        let repo = CatalogRepository(store: store)
        let initial = try repo.load()
        XCTAssertEqual(initial.games.count, 1)
        XCTAssertEqual(initial.games[0].steamGame?.launchArguments, "")
        XCTAssertEqual(
            SteamPlayState.launchURL(appID: 620, launchArguments: initial.games[0].steamGame?.launchArguments ?? "")?.absoluteString,
            "steam://run/620"
        )

        // 2. Persist modern launch arguments.
        _ = try repo.setSteamLaunchArguments(#"  -novid -title "Portal 2"  "#, for: gameID)

        // 3. Simulate relaunch with a brand-new CatalogStore & CatalogRepository.
        let relaunched = CatalogRepository(store: CatalogStore(directory: dir, kinds: .base, legacy: nil))
        let loaded = try relaunched.load()
        XCTAssertEqual(loaded.games[0].steamGame?.launchArguments, #"-novid -title "Portal 2""#)
        XCTAssertEqual(
            SteamPlayState.launchURL(appID: 620, launchArguments: loaded.games[0].steamGame?.launchArguments ?? "")?.absoluteString,
            "steam://run/620//-novid%20-title%20%22Portal%202%22/"
        )

        // 4. Survive a Steam catalog rescan/reconciliation and another relaunch.
        let steamSource = try XCTUnwrap(loaded.source(.steam))
        let snapshot = SteamLibrarySnapshot(
            libraries: [SteamLibraryObservation(root: resolvedSteamRoot, isReadable: true, isComplete: true)],
            games: [
                SteamGameObservation(
                    appID: 620,
                    name: "Portal 2",
                    installationURL: resolvedSteamRoot.appendingPathComponent("steamapps/common/Portal 2"),
                    libraryURL: resolvedSteamRoot,
                    reportedSizeBytes: 1_000,
                    buildID: "12345",
                    nativeApps: [],
                    state: .unavailable
                ),
            ],
            issues: []
        )
        let reconciled = try relaunched.applySteam(snapshot, expectedSource: steamSource)
        XCTAssertEqual(reconciled.games[0].steamGame?.launchArguments, #"-novid -title "Portal 2""#)

        let afterReconcileRelaunch = try CatalogRepository(store: CatalogStore(directory: dir, kinds: .base, legacy: nil)).load()
        XCTAssertEqual(afterReconcileRelaunch.games[0].steamGame?.launchArguments, #"-novid -title "Portal 2""#)
    }

    func testLegacyImportMigrationAndModernLaunchOptionsSurviveRelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let legacyID = UUID()
        let modernID = UUID()
        let legacyPayload = Data(#"{"legacy":true}"#.utf8)
        try legacyPayload.write(to: dir.appendingPathComponent("legacy-library.json"))

        let legacyImport = CatalogLegacyImport(primary: "legacy-library.json", backup: "legacy-library.json.bak") { _, origin in
            let legacyGame = SteamCatalogGame(id: legacyID, appID: 570, name: "Dota 2")
            let modernGame = SteamCatalogGame(id: modernID, appID: 730, name: "Counter-Strike 2", launchArguments: "-novid -high")
            return CatalogDocument(
                legacyOrigin: origin,
                sources: [CatalogSourceConfiguration(integration: .steam, isEnabled: false)],
                games: [CatalogGame(steam: legacyGame), CatalogGame(steam: modernGame)]
            )
        }

        // First launch runs migration from legacy-library.json into catalog.json.
        let store = CatalogStore(directory: dir, kinds: .base, legacy: legacyImport)
        let repo = CatalogRepository(store: store)
        let migrated = try repo.load()
        XCTAssertEqual(migrated.legacyOrigin.kind, .primary)
        XCTAssertEqual(migrated.games.first(where: { $0.id == legacyID })?.steamGame?.launchArguments, "")
        XCTAssertEqual(migrated.games.first(where: { $0.id == modernID })?.steamGame?.launchArguments, "-novid -high")

        // Update migrated legacy game with modern launch arguments.
        _ = try repo.setSteamLaunchArguments("-dx11 -windowed", for: legacyID)

        // Relaunch with a new CatalogStore configured with the same legacy import (verifies legacy fingerprint & persisted catalog).
        let relaunchedRepo = CatalogRepository(store: CatalogStore(directory: dir, kinds: .base, legacy: legacyImport))
        let relaunched = try relaunchedRepo.load()
        XCTAssertEqual(relaunched.legacyOrigin, migrated.legacyOrigin)
        XCTAssertEqual(relaunched.games.first(where: { $0.id == legacyID })?.steamGame?.launchArguments, "-dx11 -windowed")
        XCTAssertEqual(relaunched.games.first(where: { $0.id == modernID })?.steamGame?.launchArguments, "-novid -high")
    }

    func testWindowsLaunchOptionsLegacyAndModernSurviveDecodeMigrationAndRelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. Legacy profile without launch-options.json hydrates from profile.environment.
        let fallbackEnv = ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b", "DXVK_HUD": "fps"]
        let hydrated = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertEqual(hydrated.launchArguments, "")
        XCTAssertEqual(hydrated.environmentVariables.map(\.key), ["DXVK_HUD", "WINEDLLOVERRIDES"])

        // 2. Legacy partial launch-options.json (missing launchArguments and env-var id) decodes cleanly.
        let partialLegacyJSON = #"{"environmentVariables":[{"key":"DXVK_HUD","value":"fps"}]}"#
        try Data(partialLegacyJSON.utf8).write(to: WindowsLaunchOptionsStore.fileURL(in: dir))
        let decodedPartial = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertEqual(decodedPartial.launchArguments, "")
        XCTAssertEqual(decodedPartial.environmentVariables.map(\.key), ["DXVK_HUD"])
        XCTAssertEqual(decodedPartial.environmentVariables.map(\.value), ["fps"])

        // 3. Migrate/save modern options and verify relaunch preserves order, tokens, and precedence over stale fallback.
        var modern = decodedPartial
        modern.launchArguments = #"  -dx11 -title "My Game"  "#
        modern.environmentVariables.append(LaunchEnvironmentVariable(key: "MTL_HUD_ENABLED", value: "1"))
        try WindowsLaunchOptionsStore.save(modern, profileDirectory: dir)

        let relaunched = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: ["STALE_KEY": "stale"])
        XCTAssertEqual(relaunched.launchArguments, #"-dx11 -title "My Game""#)
        XCTAssertEqual(relaunched.tokenizedArguments, ["-dx11", "-title", "My Game"])
        XCTAssertEqual(relaunched.environmentVariables.map(\.key), ["DXVK_HUD", "MTL_HUD_ENABLED"])
        XCTAssertEqual(relaunched.mergedEnvironment, ["DXVK_HUD": "fps", "MTL_HUD_ENABLED": "1"])

        // 4. Clearing options persists explicitly so relaunch does not re-hydrate stale fallback environment.
        try WindowsLaunchOptionsStore.save(WindowsGameLaunchOptions(), profileDirectory: dir)
        let afterClear = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertTrue(afterClear.isEmpty)
        XCTAssertEqual(afterClear.launchArguments, "")
        XCTAssertEqual(afterClear.environmentVariables, [])
    }

    func testWindowsLaunchOptionsStoreLoadIsEquatableAcrossNoOpReloads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. Fallback-hydrated profile without launch-options.json produces identical values on repeated loads.
        let fallbackEnv = ["WINEDLLOVERRIDES": "d3dcompiler_47=n,b", "DXVK_HUD": "fps"]
        let fallbackFirst = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        let fallbackSecond = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertEqual(fallbackFirst, fallbackSecond)

        // 2. Partial legacy JSON without env-var `id` fields produces identical values on repeated loads.
        let partialLegacyJSON = #"{"environmentVariables":[{"key":"DXVK_HUD","value":"fps"}]}"#
        try Data(partialLegacyJSON.utf8).write(to: WindowsLaunchOptionsStore.fileURL(in: dir))
        let partialFirst = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        let partialSecond = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertEqual(partialFirst, partialSecond)

        // 3. Modern saved sidecar produces identical values on repeated loads.
        let saved = WindowsGameLaunchOptions(
            launchArguments: "-dx11 -novid",
            environmentVariables: [LaunchEnvironmentVariable(key: "MTL_HUD_ENABLED", value: "1")]
        )
        try WindowsLaunchOptionsStore.save(saved, profileDirectory: dir)
        let modernFirst = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        let modernSecond = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertEqual(modernFirst, modernSecond)
    }

    func testWindowsLaunchOptionsStoreRollsBackSidecarWhenProfileUpdateFails() throws {
        struct ProfileCommitError: Error, Equatable {}

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sidecarURL = WindowsLaunchOptionsStore.fileURL(in: dir)
        let fallbackEnv = ["DXVK_HUD": "fps"]

        // 1. No prior sidecar: failed profile commit deletes the newly written sidecar.
        let attemptedFresh = WindowsGameLaunchOptions(
            launchArguments: "-dx11 -novid",
            environmentVariables: [LaunchEnvironmentVariable(key: "MTL_HUD_ENABLED", value: "1")]
        )
        XCTAssertThrowsError(
            try WindowsLaunchOptionsStore.save(attemptedFresh, profileDirectory: dir) { _ in
                // Sidecar has been written before commitProfile runs.
                XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarURL.path))
                throw ProfileCommitError()
            }
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarURL.path))
        let afterFreshRollback = WindowsLaunchOptionsStore.load(profileDirectory: dir, fallbackEnvironment: fallbackEnv)
        XCTAssertEqual(afterFreshRollback.launchArguments, "")
        XCTAssertEqual(afterFreshRollback.mergedEnvironment, fallbackEnv)

        // 2. Existing sidecar: failed profile commit restores the exact prior sidecar bytes.
        let committedInitial = WindowsGameLaunchOptions(
            launchArguments: "-dx11",
            environmentVariables: [LaunchEnvironmentVariable(key: "DXVK_HUD", value: "fps")]
        )
        try WindowsLaunchOptionsStore.save(committedInitial, profileDirectory: dir) { _ in }
        let attemptedUpdate = WindowsGameLaunchOptions(
            launchArguments: "-vulkan -windowed",
            environmentVariables: [LaunchEnvironmentVariable(key: "API_SECRET", value: "new_secret")]
        )
        XCTAssertThrowsError(
            try WindowsLaunchOptionsStore.save(attemptedUpdate, profileDirectory: dir) { _ in
                // Sidecar holds the new payload at the moment commitProfile fails.
                let midWrite = WindowsLaunchOptionsStore.load(profileDirectory: dir)
                XCTAssertEqual(midWrite.launchArguments, "-vulkan -windowed")
                throw ProfileCommitError()
            }
        )
        let afterUpdateRollback = WindowsLaunchOptionsStore.load(profileDirectory: dir)
        XCTAssertEqual(afterUpdateRollback.launchArguments, "-dx11")
        XCTAssertEqual(afterUpdateRollback.mergedEnvironment, ["DXVK_HUD": "fps"])
    }

    // MARK: - Diagnostic Report Redaction & Summaries

    func testDiagnosticReportListsEnvironmentKeysAndRedactsValues() {
        let baseReport = """
        ### GamePort Diagnostic Report
        - **Game:** Example
        - **Engine:** wine

        #### Last 50 lines of game.log
        ```text
        cmd: game.exe -dx11 --auth-token=ARG_SENTINEL_SECRET_42 -pin x7q
        env: API_SECRET=secret_token_98765 SHORT_PIN=9k2 TINY_FLAG=7
        bare: secret_token_98765 ARG_SENTINEL_SECRET_42 9k2 x7q
        ```
        """
        let redacted = LaunchArgumentParser.redactedDiagnosticReport(
            baseReport,
            launchArguments: "-dx11 --auth-token=ARG_SENTINEL_SECRET_42 -pin x7q",
            environment: [
                "WINEDLLOVERRIDES": "d3dcompiler_47=n,b",
                "API_SECRET": "secret_token_98765",
                "SHORT_PIN": "9k2",
                "TINY_FLAG": "7",
            ]
        )
        // Exports only sanitized argument count metadata and env key names — never arbitrary values.
        XCTAssertTrue(redacted.contains("- **Custom Launch Arguments:** 4 arguments configured (values redacted)"))
        XCTAssertTrue(redacted.contains("`API_SECRET=<redacted>`"))
        XCTAssertTrue(redacted.contains("`SHORT_PIN=<redacted>`"))
        XCTAssertTrue(redacted.contains("`TINY_FLAG=<redacted>`"))
        XCTAssertTrue(redacted.contains("`WINEDLLOVERRIDES=<redacted>`"))

        // Verifies launch argument values and sentinel secrets never appear anywhere in the report.
        XCTAssertFalse(redacted.contains("-dx11"))
        XCTAssertFalse(redacted.contains("--auth-token"))
        XCTAssertFalse(redacted.contains("ARG_SENTINEL_SECRET_42"))
        XCTAssertFalse(redacted.contains("x7q"))

        // Verifies long and short environment variable values never appear in the report.
        XCTAssertFalse(redacted.contains("secret_token_98765"))
        XCTAssertFalse(redacted.contains("d3dcompiler_47=n,b"))
        XCTAssertFalse(redacted.contains("9k2"))
        XCTAssertFalse(redacted.contains("TINY_FLAG=7"))

        // Verifies single-argument count grammar and intact report header.
        XCTAssertTrue(redacted.contains("### GamePort Diagnostic Report"))
        XCTAssertTrue(redacted.contains("- **Engine:** wine"))
        let singleArgReport = LaunchArgumentParser.redactedDiagnosticReport(
            "### GamePort Diagnostic Report",
            launchArguments: "SENTINEL_SINGLE_ARG",
            environment: [:]
        )
        XCTAssertTrue(singleArgReport.contains("1 argument configured (values redacted)"))
        XCTAssertFalse(singleArgReport.contains("SENTINEL_SINGLE_ARG"))
    }

    func testSummariesAndSteamOptionsPresentationReflectActiveOverrides() {
        XCTAssertNil(LaunchArgumentParser.argumentsSummary("   "))
        XCTAssertEqual(LaunchArgumentParser.argumentsSummary("-dx11 -windowed"), "-dx11 -windowed")
        XCTAssertEqual(
            LaunchArgumentParser.environmentSummary([
                LaunchEnvironmentVariable(key: "A", value: "1"),
                LaunchEnvironmentVariable(key: "B", value: "2"),
                LaunchEnvironmentVariable(key: "C", value: "3"),
            ]),
            "A, B +1"
        )

        let presentation = SteamOptionsPresentation(canPlay: true, hasApp: true, launchArguments: "-novid -windowed")
        XCTAssertTrue(presentation.focusableRows(level: .main, origin: .spotlight).contains(.launchOptions))
        XCTAssertEqual(presentation.about(.launchOptions), "Arguments: -novid -windowed")
    }
}
