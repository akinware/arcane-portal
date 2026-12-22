import XCTest
@testable import NXLibraryCore

final class GamePortCopyAndStorefrontTests: XCTestCase {
    func testPerformanceToggleTitlesMatchPlainLanguageVocabulary() {
        XCTAssertEqual(GamePortCopy.performanceCoresTitle, "Performance cores")
        XCTAssertEqual(GamePortCopy.metalFXTitle, "MetalFX upscaling")
        XCTAssertEqual(GamePortCopy.x87AccelerationTitle, "x87 acceleration")
        XCTAssertEqual(GamePortCopy.metalHUDTitle, "Metal HUD")
    }

    func testRendererNamesMapAllKnownRenderers() {
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "dxmt"), "DXMT")
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "dxvk"), "DXVK")
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "d3dmetal"), "D3DMetal")
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "wined3d"), "WineD3D")
    }

    func testExecutionRunnerNamesAvoidRawValuesAndBinaryNames() {
        let english = AppLocale(language: .english, region: "US")
        let rosetta = GamePortCopy.executionRunnerName(forRawValue: "rosetta", context: english)
        let aarchx = GamePortCopy.executionRunnerName(forRawValue: "aarchx", context: english)
        let aarchxFEX = GamePortCopy.executionRunnerName(forRawValue: "aarchx-fex", context: english)

        XCTAssertEqual(rosetta, "Rosetta 2")
        XCTAssertEqual(aarchx, "Experimental translator")
        XCTAssertEqual(aarchxFEX, "Experimental translator (Alternate)")
        for name in [rosetta, aarchx, aarchxFEX] {
            XCTAssertFalse(name.localizedCaseInsensitiveContains("aarchx"))
            XCTAssertFalse(name.localizedCaseInsensitiveContains("fex"))
        }
    }

    func testHumanizedEngineIDHandlesSlugsAndEmptyInput() {
        let english = AppLocale(language: .english, region: "US")
        XCTAssertEqual(GamePortCopy.humanizedEngineID("wine-11.21-crossover", context: english), "Wine 11.21 CrossOver")
        XCTAssertEqual(GamePortCopy.humanizedEngineID("crossover-system", context: english), "CrossOver")
        XCTAssertEqual(GamePortCopy.humanizedEngineID("   ", context: english), "Windows Engine")
    }

    func testGamePortSettingsSectionSubtitleContainsNoInternalBinaryNames() {
        let subtitle = SettingsSection.gamePort.subtitle
        for forbidden in ["x87sidecar", "AArchX", "External APFS SSD", "legendary", "gogdl", "DepotDownloader"] {
            XCTAssertFalse(
                subtitle.localizedCaseInsensitiveContains(forbidden),
                "SettingsSection.gamePort subtitle should not expose \(forbidden)"
            )
        }
    }

    func testStoreAuthParserExtractsGOGCodeFromFullRedirectURL() {
        let url = "https://embed.gog.com/on_login_success?origin=client&code=gog_code_987654"
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: url, store: .gog),
            "gog_code_987654"
        )
    }

    func testStoreAuthParserExtractsEpicAuthorizationCodeFromJSON() {
        let payload = """
        {"redirectUrl":null,"authorizationCode":"epic_auth_12345","exchangeCode":null,"sid":null}
        """
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: payload, store: .epic),
            "epic_auth_12345"
        )
    }

    func testStoreAuthParserExtractsCodeFromFragmentAndQueryString() {
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: "https://example.com/cb#code=frag_42", store: .gog),
            "frag_42"
        )
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: "origin=client&code=query_99", store: .gog),
            "query_99"
        )
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: "plain_token_abc", store: .epic),
            "plain_token_abc"
        )
    }

    func testStoreAuthParserRejectsURLWithoutCodeAndNullJSON() {
        XCTAssertNil(
            GamePortStoreAuthParser.extractCode(from: "https://embed.gog.com/on_login_success?origin=client", store: .gog)
        )
        XCTAssertNil(
            GamePortStoreAuthParser.extractCode(from: #"{"authorizationCode":null}"#, store: .epic)
        )
        XCTAssertNil(
            GamePortStoreAuthParser.extractCode(from: "   ", store: .epic)
        )
    }

    func testGOGAuthTokenReaderReadsNestedAndTopLevelTokens() {
        let nestedJSON = Data(#"{"46899977096215655":{"access_token":"tok_nested_123","refresh_token":"ref"}}"#.utf8)
        XCTAssertEqual(GOGAuthTokenReader.accessToken(from: nestedJSON), "tok_nested_123")

        let topLevelJSON = Data(#"{"access_token":"tok_top_456"}"#.utf8)
        XCTAssertEqual(GOGAuthTokenReader.accessToken(from: topLevelJSON), "tok_top_456")

        let emptyJSON = Data("{}".utf8)
        XCTAssertNil(GOGAuthTokenReader.accessToken(from: emptyJSON))
    }

    func testGOGLibraryParserParsesProductsAndFiltersByTitle() throws {
        let json = Data("""
        {
          "totalPages": 2,
          "products": [
            {
              "id": 1207658924,
              "title": "The Witcher 3: Wild Hunt",
              "image": "//images-1.gog.com/witcher3",
              "worksOn": { "Windows": true, "Mac": false, "Linux": false }
            },
            {
              "id": "1441974651",
              "title": "Cyberpunk 2077",
              "image": "https://images-2.gog.com/cp2077.jpg",
              "worksOn": { "Windows": true, "Mac": false }
            },
            {
              "id": 99999,
              "title": "Mac Only Title",
              "image": "",
              "worksOn": { "Windows": false, "Mac": true }
            }
          ]
        }
        """.utf8)

        let page = try XCTUnwrap(GOGLibraryParser.parseFilteredProducts(json))
        XCTAssertEqual(page.totalPages, 2)
        XCTAssertEqual(page.entries.count, 3)

        let windowsOnly = page.entries.filter(\.supportsWindows)
        XCTAssertEqual(windowsOnly.map(\.id), ["1207658924", "1441974651"])
        XCTAssertEqual(windowsOnly[0].artworkURL?.absoluteString, "https://images-1.gog.com/witcher3_product_tile_256.jpg")
        XCTAssertEqual(windowsOnly[1].artworkURL?.absoluteString, "https://images-2.gog.com/cp2077.jpg")

        let filtered = GOGLibraryParser.filter(windowsOnly, query: "witcher")
        XCTAssertEqual(filtered.map(\.title), ["The Witcher 3: Wild Hunt"])

        let byID = GOGLibraryParser.filter(windowsOnly, query: "1441974651")
        XCTAssertEqual(byID.map(\.title), ["Cyberpunk 2077"])
    }

    func testGOGAuthSessionAndAccountParserVerifyIdentity() throws {
        let accountAJSON = Data(#"{"46899977096215655":{"access_token":"tok_a","user_id":"1001"}}"#.utf8)
        let accountBJSON = Data(#"{"46899977096215655":{"access_token":"tok_b","user_id":"2002"}}"#.utf8)
        let sessionA = try XCTUnwrap(GOGAuthTokenReader.session(from: accountAJSON))
        let sessionB = try XCTUnwrap(GOGAuthTokenReader.session(from: accountBJSON))

        XCTAssertEqual(sessionA.userID, "1001")
        XCTAssertEqual(sessionB.userID, "2002")
        XCTAssertNotEqual(sessionA.sessionKey, sessionB.sessionKey)
        XCTAssertFalse(sessionA.sessionKey.contains("tok_a"))

        let verifiedJSON = Data(#"{"isLoggedIn":true,"userId":"1001","username":"PlayerA"}"#.utf8)
        let verified = try XCTUnwrap(GOGAccountParser.parseUserData(verifiedJSON))
        XCTAssertEqual(verified, GOGVerifiedAccount(userID: "1001", username: "PlayerA"))

        let loggedOutJSON = Data(#"{"isLoggedIn":false,"userId":"1001","username":"PlayerA"}"#.utf8)
        XCTAssertNil(GOGAccountParser.parseUserData(loggedOutJSON))

        let missingUserJSON = Data(#"{"isLoggedIn":true,"username":"PlayerA"}"#.utf8)
        XCTAssertNil(GOGAccountParser.parseUserData(missingUserJSON))
    }

    func testGOGLibraryClientRejectsUnverifiedAndMismatchedAccountWithFakeResponses() async {
        let sessionA = GOGAuthSession(accessToken: "token-A", userID: "user-A")

        let unverifiedOutcome = await GOGLibraryClient.fetchOwnedLibrary(session: sessionA) { request in
            XCTAssertEqual(request.url?.path, "/userData.json")
            return GOGHTTPResponse(statusCode: 200, data: Data(#"{"isLoggedIn":false}"#.utf8))
        }
        if case .unverifiedAccount = unverifiedOutcome {
            // expected
        } else {
            XCTFail("Expected .unverifiedAccount for isLoggedIn=false, got \(unverifiedOutcome)")
        }

        let mismatchedOutcome = await GOGLibraryClient.fetchOwnedLibrary(session: sessionA) { request in
            XCTAssertEqual(request.url?.path, "/userData.json")
            return GOGHTTPResponse(
                statusCode: 200,
                data: Data(#"{"isLoggedIn":true,"userId":"user-B","username":"PlayerB"}"#.utf8)
            )
        }
        if case .unverifiedAccount = mismatchedOutcome {
            // expected
        } else {
            XCTFail("Expected .unverifiedAccount when userData userId mismatches auth.json user_id, got \(mismatchedOutcome)")
        }

        let expiredOutcome = await GOGLibraryClient.fetchOwnedLibrary(session: sessionA) { _ in
            GOGHTTPResponse(statusCode: 401, data: Data())
        }
        if case .sessionExpired = expiredOutcome {
            // expected
        } else {
            XCTFail("Expected .sessionExpired for HTTP 401, got \(expiredOutcome)")
        }
    }

    private actor FakeResponseGate {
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
            await withCheckedContinuation { continuation in
                releaseWaiters[key] = continuation
            }
        }

        func waitForEnter(_ key: String) async {
            if entered.contains(key) { return }
            await withCheckedContinuation { continuation in
                if entered.contains(key) {
                    continuation.resume()
                } else {
                    enterWaiters[key, default: []].append(continuation)
                }
            }
        }

        func release(_ key: String) {
            if let waiter = releaseWaiters.removeValue(forKey: key) {
                waiter.resume()
            } else {
                preReleased.insert(key)
            }
        }
    }

    private static func fakeUserData(userID: String, username: String) -> Data {
        Data(#"{"isLoggedIn":true,"userId":"\#(userID)","username":"\#(username)"}"#.utf8)
    }

    private static func fakeProductsData(id: String, title: String) -> Data {
        Data("""
        {"totalPages":1,"products":[{"id":"\(id)","title":"\(title)","image":"","worksOn":{"Windows":true}}]}
        """.utf8)
    }

    @MainActor
    func testGOGLibraryRefreshDiscardsDelayedResponseAfterSignOutWithFakeResponses() async {
        let sharedRoot = "/Volumes/Shared/GamePort"
        let sessionA = GOGAuthSession(accessToken: "token-A", userID: "user-A")
        let gate = FakeResponseGate()

        var signedIn = true
        var activeSession: GOGAuthSession? = sessionA
        var publishedAccount: GOGVerifiedAccount?
        var publishedGames: [GOGCatalogEntry] = []
        var isLoading = false

        let coordinator = GOGLibraryRefreshCoordinator<GOGCatalogEntry>(
            priority: .userInitiated,
            fetch: { pass in
                let outcome = await GOGLibraryClient.fetchOwnedLibrary(session: pass.session) { request in
                    if request.url?.path == "/userData.json" {
                        return GOGHTTPResponse(
                            statusCode: 200,
                            data: Self.fakeUserData(userID: "user-A", username: "PlayerA")
                        )
                    }
                    await gate.enter("account-A-products")
                    return GOGHTTPResponse(
                        statusCode: 200,
                        data: Self.fakeProductsData(id: "100", title: "Account A Game")
                    )
                }
                switch outcome {
                case .success(let account, let entries):
                    return .success(account: account, games: entries)
                case .sessionExpired(let msg), .unverifiedAccount(let msg), .failure(let msg):
                    return .failure(message: msg, fallbackGames: [])
                case .cancelled:
                    return .cancelled
                }
            },
            isStillActive: { scope, _ in
                signedIn && activeSession?.sessionKey == scope.sessionKey
            },
            onLoadingChanged: { loading in isLoading = loading },
            onPublish: { account, games in
                publishedAccount = account
                publishedGames = games
            },
            onFailure: { _, fallback in
                publishedGames = fallback
            },
            onClear: {
                publishedAccount = nil
                publishedGames = []
                isLoading = false
            }
        )

        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: false)
        await gate.waitForEnter("account-A-products")
        XCTAssertTrue(isLoading)

        // Sign out while Account A's HTTP response is still in flight.
        signedIn = false
        activeSession = nil
        coordinator.invalidateAndClear()
        XCTAssertFalse(isLoading)
        XCTAssertTrue(publishedGames.isEmpty)
        XCTAssertNil(publishedAccount)

        // Release Account A's delayed response and wait for completion.
        await gate.release("account-A-products")
        while coordinator.completedRefreshes < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(coordinator.publishedRefreshes, 0)
        XCTAssertEqual(coordinator.discardedStaleRefreshes, 1)
        XCTAssertTrue(publishedGames.isEmpty)
        XCTAssertNil(publishedAccount)
        XCTAssertFalse(isLoading)
    }

    @MainActor
    func testGOGLibraryRefreshDiscardsAccountADelayedResponseAfterSameRootSwitchToAccountB() async {
        let sharedRoot = "/Volumes/Shared/GamePort"
        let sessionA = GOGAuthSession(accessToken: "token-A", userID: "user-A")
        let sessionB = GOGAuthSession(accessToken: "token-B", userID: "user-B")
        let gate = FakeResponseGate()

        var signedIn = true
        var activeSession: GOGAuthSession? = sessionA
        var publishedAccount: GOGVerifiedAccount?
        var publishedGames: [GOGCatalogEntry] = []
        var isLoading = false

        let coordinator = GOGLibraryRefreshCoordinator<GOGCatalogEntry>(
            priority: .userInitiated,
            fetch: { pass in
                let isAccountA = pass.session.accessToken == "token-A"
                let outcome = await GOGLibraryClient.fetchOwnedLibrary(session: pass.session) { request in
                    if request.url?.path == "/userData.json" {
                        return GOGHTTPResponse(
                            statusCode: 200,
                            data: isAccountA
                                ? Self.fakeUserData(userID: "user-A", username: "PlayerA")
                                : Self.fakeUserData(userID: "user-B", username: "PlayerB")
                        )
                    }
                    return GOGHTTPResponse(
                        statusCode: 200,
                        data: isAccountA
                            ? Self.fakeProductsData(id: "100", title: "Account A Game")
                            : Self.fakeProductsData(id: "200", title: "Account B Game")
                    )
                }
                if isAccountA {
                    // Simulate Account A's decoded response arriving late after Account B has already published.
                    await gate.enter("account-A-delayed")
                }
                switch outcome {
                case .success(let account, let entries):
                    return .success(account: account, games: entries)
                case .sessionExpired(let msg), .unverifiedAccount(let msg), .failure(let msg):
                    return .failure(message: msg, fallbackGames: [])
                case .cancelled:
                    return .cancelled
                }
            },
            isStillActive: { scope, verifiedAccount in
                guard signedIn, let current = activeSession, current.sessionKey == scope.sessionKey else {
                    return false
                }
                if let verifiedAccount, let expected = current.userID {
                    return verifiedAccount.userID == expected
                }
                return true
            },
            onLoadingChanged: { loading in isLoading = loading },
            onPublish: { account, games in
                publishedAccount = account
                publishedGames = games
            },
            onFailure: { _, fallback in
                publishedGames = fallback
            },
            onClear: {
                publishedAccount = nil
                publishedGames = []
                isLoading = false
            }
        )

        // 1. Account A starts refreshing on sharedRoot.
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: false)
        await gate.waitForEnter("account-A-delayed")

        // 2. Sign out of A and sign in as Account B on the EXACT SAME sharedRoot.
        signedIn = false
        activeSession = nil
        coordinator.invalidateAndClear()

        signedIn = true
        activeSession = sessionB
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionB, force: false)

        // Wait for Account B's refresh to complete and publish.
        while coordinator.publishedRefreshes < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(publishedAccount, GOGVerifiedAccount(userID: "user-B", username: "PlayerB"))
        XCTAssertEqual(publishedGames.map(\.title), ["Account B Game"])
        XCTAssertFalse(isLoading)

        // 3. Now release Account A's delayed response. It must be discarded and never overwrite Account B.
        await gate.release("account-A-delayed")
        while coordinator.completedRefreshes < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(coordinator.publishedRefreshes, 1)
        XCTAssertEqual(coordinator.discardedStaleRefreshes, 1)
        XCTAssertEqual(publishedAccount, GOGVerifiedAccount(userID: "user-B", username: "PlayerB"))
        XCTAssertEqual(publishedGames.map(\.title), ["Account B Game"])
        XCTAssertFalse(isLoading)
    }

    @MainActor
    func testGOGLibraryRefreshCoalescesNormalRefreshesAndDiscardsOlderSupersededRefresh() async {
        let sharedRoot = "/Volumes/Shared/GamePort"
        let sessionA = GOGAuthSession(accessToken: "token-A", userID: "user-A")
        let gate = FakeResponseGate()

        var publishedGames: [GOGCatalogEntry] = []

        let coordinator = GOGLibraryRefreshCoordinator<GOGCatalogEntry>(
            priority: .userInitiated,
            fetch: { pass in
                if pass.generation == 1 {
                    await gate.enter("gen-1")
                }
                let outcome = await GOGLibraryClient.fetchOwnedLibrary(session: pass.session) { request in
                    if request.url?.path == "/userData.json" {
                        return GOGHTTPResponse(
                            statusCode: 200,
                            data: Self.fakeUserData(userID: "user-A", username: "PlayerA")
                        )
                    }
                    let title = pass.generation == 1 ? "Stale Gen 1 Game" : "Fresh Gen 2 Game"
                    return GOGHTTPResponse(
                        statusCode: 200,
                        data: Self.fakeProductsData(id: String(pass.generation), title: title)
                    )
                }
                switch outcome {
                case .success(let account, let entries):
                    return .success(account: account, games: entries)
                case .sessionExpired(let msg), .unverifiedAccount(let msg), .failure(let msg):
                    return .failure(message: msg, fallbackGames: [])
                case .cancelled:
                    return .cancelled
                }
            },
            isStillActive: { scope, _ in
                scope.rootKey == sharedRoot && scope.sessionKey == sessionA.sessionKey
            },
            onLoadingChanged: { _ in },
            onPublish: { _, games in publishedGames = games },
            onFailure: { _, _ in },
            onClear: { publishedGames = [] }
        )

        // Repeated non-forced requests for the same active scope coalesce into 1 in-flight task.
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: false)
        await gate.waitForEnter("gen-1")
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: false)
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: false)
        XCTAssertEqual(coordinator.startedRefreshes, 1)

        // An explicit forced refresh starts generation 2 and publishes first.
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: true)
        XCTAssertEqual(coordinator.startedRefreshes, 2)
        while coordinator.publishedRefreshes < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(publishedGames.map(\.title), ["Fresh Gen 2 Game"])

        // Releasing the superseded generation 1 must not overwrite generation 2.
        await gate.release("gen-1")
        while coordinator.completedRefreshes < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(coordinator.publishedRefreshes, 1)
        XCTAssertEqual(coordinator.discardedStaleRefreshes, 1)
        XCTAssertEqual(publishedGames.map(\.title), ["Fresh Gen 2 Game"])

        // A subsequent normal non-forced model refresh for the already-published scope does not spawn a new task.
        coordinator.request(rootKey: sharedRoot, isSignedIn: true, session: sessionA, force: false)
        XCTAssertEqual(coordinator.startedRefreshes, 2)
    }
}
