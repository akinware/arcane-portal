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
        let store = CatalogStore(directory: dir, kinds: .init([SteamCatalogGame.self]))
        let steamGame = SteamCatalogGame(appID: 570, name: "Dota 2")
        var doc = CatalogDocument()
        doc.games = [CatalogGame(steam: steamGame)]
        _ = try store.save(doc, expectedRevision: doc.revision)

        let repo = CatalogRepository(store: store)
        let updated = try repo.setSteamLaunchArguments("  -novid -windowed  ", for: steamGame.id)
        XCTAssertEqual(updated.games.first?.steamGame?.launchArguments, "-novid -windowed")

        let reloaded = try repo.load()
        XCTAssertEqual(reloaded.games.first?.steamGame?.launchArguments, "-novid -windowed")

        let cleared = try repo.setSteamLaunchArguments("   ", for: steamGame.id)
        XCTAssertEqual(cleared.games.first?.steamGame?.launchArguments, "")
    }

    // MARK: - Diagnostic Report Redaction & Summaries

    func testDiagnosticReportListsEnvironmentKeysAndRedactsValues() {
        let baseReport = """
        ### GamePort Diagnostic Report
        - **Game:** Example
        - **Engine:** wine

        #### Last 50 lines of game.log
        ```text
        booting with secret_token_98765
        ```
        """
        let redacted = LaunchArgumentParser.redactedDiagnosticReport(
            baseReport,
            launchArguments: "-dx11 -novid",
            environment: [
                "WINEDLLOVERRIDES": "d3dcompiler_47=n,b",
                "API_SECRET": "secret_token_98765",
            ]
        )
        XCTAssertTrue(redacted.contains("Custom Launch Arguments"))
        XCTAssertTrue(redacted.contains("-dx11 -novid"))
        XCTAssertTrue(redacted.contains("`API_SECRET=<redacted>`"))
        XCTAssertTrue(redacted.contains("`WINEDLLOVERRIDES=<redacted>`"))
        XCTAssertFalse(redacted.contains("secret_token_98765"))
        XCTAssertFalse(redacted.contains("d3dcompiler_47=n,b"))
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
