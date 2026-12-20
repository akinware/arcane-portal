import XCTest
@testable import NXLibraryCore
@testable import ArcanePorting

final class NintendoStoreMetadataTests: XCTestCase {
    private final class FakeClient: NintendoStoreHTTPClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _responses: [String: Data] = [:]
        private var _requested: [String] = []
        private var _notFound: [String] = []
        private var _inFlight = 0
        private var _maxInFlight = 0
        private var _delayNanoseconds: UInt64 = 0

        var responses: [String: Data] {
            get { lock.lock(); defer { lock.unlock() }; return _responses }
            set { lock.lock(); _responses = newValue; lock.unlock() }
        }

        var requested: [String] {
            get { lock.lock(); defer { lock.unlock() }; return _requested }
            set { lock.lock(); _requested = newValue; lock.unlock() }
        }

        /// URL fragments answered with 404, as Nlib answers a game it does not have.
        var notFound: [String] {
            get { lock.lock(); defer { lock.unlock() }; return _notFound }
            set { lock.lock(); _notFound = newValue; lock.unlock() }
        }

        var delayNanoseconds: UInt64 {
            get { lock.lock(); defer { lock.unlock() }; return _delayNanoseconds }
            set { lock.lock(); _delayNanoseconds = newValue; lock.unlock() }
        }

        var maxInFlight: Int {
            lock.lock(); defer { lock.unlock() }; return _maxInFlight
        }

        func resetMetrics() {
            lock.lock()
            _requested.removeAll()
            _inFlight = 0
            _maxInFlight = 0
            lock.unlock()
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url?.absoluteString ?? ""
            lock.lock()
            _requested.append(url)
            _inFlight += 1
            if _inFlight > _maxInFlight { _maxInFlight = _inFlight }
            let delay = _delayNanoseconds
            let isNotFound = _notFound.contains(where: { url.contains($0) })
            let data = _responses.first(where: { url.contains($0.key) })?.value
            lock.unlock()

            defer {
                lock.lock()
                _inFlight -= 1
                lock.unlock()
            }

            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            if isNotFound {
                return (Data(#"{"success":false,"error":"Game not found"}"#.utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            guard let data else {
                throw URLError(.badServerResponse)
            }
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200,
                                          httpVersion: nil, headerFields: nil)!)
        }
    }

    private func game(name: String, titleId: String) -> PortedGame {
        PortedGame(name: name, url: URL(fileURLWithPath: "/tmp/\(name).app"),
                   platform: .macApp, sizeBytes: 1, modificationDate: Date(),
                   titleId: titleId)
    }

    private func cacheDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NXStore-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testWarmLanguageSwitchUsesOneLocalizedRequestInsteadOfEnglishSearches() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"English description.","url":"/games/detail/game-switch/"}]}"#.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let game = game(name: "Game", titleId: "0100000000010000")
        _ = try await service.metadata(for: game)
        client.requested = []
        client.responses["lang=it"] = Data(#"{"description":"Descrizione italiana."}"#.utf8)
        let result = try await service.metadata(for: game, locale: AppLocale(language: .italian, region: "IT"))
        XCTAssertEqual(result.description, "Descrizione italiana.")
        XCTAssertEqual(client.requested.count, 1)
        XCTAssertTrue(client.requested.first?.contains("lang=it") == true)
        client.requested = []
        let otherRegion = try await service.metadata(for: game, locale: AppLocale(language: .italian, region: "CH"))
        XCTAssertEqual(otherRegion.description, result.description)
        XCTAssertTrue(client.requested.isEmpty, "Formatting region must not trigger another metadata request")
    }

    /// A player who opens the app in a new language sees the last text read, with its language, never an empty page.
    func testAnotherLanguageIsShownUntilTheNewOneArrives() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"English description.","url":"/games/detail/game-switch/"}]}"#.utf8)
        client.responses["lang=it"] = Data(#"{"description":"Descrizione italiana."}"#.utf8)
        let cache = cacheDirectory()
        let italian = AppLocale(language: .italian, region: "IT")
        _ = try await NintendoStoreMetadataService(client: client, cacheDirectory: cache)
            .metadata(for: game(name: "Game", titleId: "0100000000010000"), locale: italian)
        let service = NintendoStoreMetadataService(client: FakeClient(), cacheDirectory: cache)
        let spanish = AppLocale(language: .spanish, region: "IT")
        XCTAssertNil(service.cached(for: "0100000000010000", locale: spanish))
        let shown = try XCTUnwrap(service.cachedForDisplay(for: "0100000000010000", locale: spanish))
        XCTAssertEqual(shown.description, "Descrizione italiana.")
        XCTAssertEqual(shown.descriptionLanguage, "it")
        XCTAssertFalse(service.isFresh(shown, locale: spanish), "the Spanish text is still asked for")
        XCTAssertFalse(service.isInLanguage(shown, locale: spanish), "it is queued for Spanish at launch")
        XCTAssertTrue(service.isInLanguage(shown, locale: AppLocale(language: .italian, region: "CH")))
        XCTAssertNil(service.cachedForDisplay(for: "0100000000020000", locale: spanish))
    }

    /// Nlib's 404 ("Game not found") is an answer: English with the notice, settled for a day. A network error is not.
    func testMissingGameIsSettledButAnOutageIsNot() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"English description.","url":"/games/detail/game-switch/"}]}"#.utf8)
        let cache = cacheDirectory()
        let spanish = AppLocale(language: .spanish, region: "IT")
        let game = game(name: "Game", titleId: "0100000000010000")
        _ = try await NintendoStoreMetadataService(client: client, cacheDirectory: cache).metadata(for: game)

        let offline = NintendoStoreMetadataService(client: FakeClient(), cacheDirectory: cache)
        let failed = try await offline.metadata(for: game, locale: spanish)
        XCTAssertEqual(failed.description, "English description.")
        XCTAssertNil(failed.descriptionCheckedAt)
        XCTAssertFalse(offline.languageResolved(failed, locale: spanish), "an outage is asked again")

        let missing = FakeClient()
        missing.notFound = ["lang=es"]
        let answered = try await NintendoStoreMetadataService(client: missing, cacheDirectory: cache).metadata(for: game, locale: spanish)
        XCTAssertEqual(answered.description, "English description.")
        XCTAssertNotNil(answered.descriptionCheckedAt)
        XCTAssertTrue(offline.languageResolved(answered, locale: spanish), "a game Nlib does not have is settled")
    }

    func testSwitch2RequestsTheSelectedDescriptionLanguage() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch 2","description":"English description.","url":"/games/detail/game-switch-2/"}]}"#.utf8)
        client.responses["lang=it"] = Data(#"{"description":"Descrizione italiana per Switch 2."}"#.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let result = try await service.metadata(for: game(name: "Game", titleId: "0400000000010000"), locale: AppLocale(language: .italian, region: "IT"))
        XCTAssertEqual(result.descriptionLanguage, "it")
        XCTAssertEqual(result.description, "Descrizione italiana per Switch 2.")
    }

    func testOldEnglishFallbackIsRetriedButAnUnavailableTranslationDoesNotLoop() async throws {
        let client = FakeClient()
        let cache = cacheDirectory()
        let game = game(name: "Game", titleId: "0400000000010000")
        var metadata = NintendoStoreMetadata(titleId: game.titleId!, name: "Game", description: "English description.", developers: [], publishers: [], genres: ["Action"], releaseDate: nil, storeURL: URL(string: "https://example.com")!, imageURL: nil, headerImageURL: nil, nsuid: nil, fetchedAt: Date())
        metadata.localeKey = "it_IT"
        let file = cache.appendingPathComponent("localized/it_IT/0400000000010000.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(metadata).write(to: file)
        client.responses["lang=it"] = Data(#"{"description":""}"#.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cache)
        let locale = AppLocale(language: .italian, region: "IT")
        let result = try await service.metadata(for: game, locale: locale)
        XCTAssertEqual(result.descriptionLanguage, "en")
        XCTAssertEqual(result.description, metadata.description)
        XCTAssertEqual(client.requested.count, 1)
        _ = try await service.metadata(for: game, locale: locale)
        XCTAssertEqual(client.requested.count, 1)
    }

    func testLocalizedDescriptionWinsOverEnglishStoreAndCachesByLocale() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"An English description.","url":"/games/detail/game-switch/"}]}"#.utf8)
        client.responses["lang=it"] = Data(#"{"id":"0100000000010000","description":"Una descrizione italiana."}"#.utf8)
        client.responses["lang=de"] = Data(#"{"id":"0100000000010000","description":"Eine deutsche Beschreibung."}"#.utf8)
        let cache = cacheDirectory()
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cache)
        let game = game(name: "Game", titleId: "0100000000010000")
        let it = AppLocale(language: .italian, region: "CH")
        let de = AppLocale(language: .german, region: "CH")
        let italian = try await service.metadata(for: game, locale: it)
        XCTAssertEqual(italian.description, "Una descrizione italiana.")
        XCTAssertEqual(italian.descriptionLanguage, "it")
        XCTAssertEqual(italian.name, "Game")
        let german = try await service.metadata(for: game, locale: de)
        XCTAssertEqual(german.description, "Eine deutsche Beschreibung.")
        XCTAssertEqual(service.cached(for: game.titleId!, locale: it)?.description, "Una descrizione italiana.")
        let offline = NintendoStoreMetadataService(client: FakeClient(), cacheDirectory: cache)
        let restored = try await offline.metadata(for: game, locale: it)
        XCTAssertEqual(restored.description, italian.description)
        XCTAssertFalse(client.requested.contains { $0.contains("region=") })
    }

    func testMissingTranslationKeepsEnglishAndPortugueseUsesSupportedLanguageCode() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"English is still useful.","url":"/games/detail/game-switch/"}]}"#.utf8)
        client.responses["lang=pt"] = Data(#"{"description":""}"#.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let metadata = try await service.metadata(for: game(name: "Game", titleId: "0100000000010000"), locale: AppLocale(language: .portugueseBrazil, region: "BR"))
        XCTAssertEqual(metadata.description, "English is still useful.")
        XCTAssertEqual(metadata.descriptionLanguage, "en")
        XCTAssertTrue(client.requested.contains { $0.contains("lang=pt") })
        XCTAssertFalse(client.requested.contains { $0.contains("lang=pt-BR") })
    }

    func testOfflineEnglishCacheCanServeAnotherRegionWithoutClaimingTranslation() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"English cached text.","url":"/games/detail/game-switch/"}]}"#.utf8)
        let cache = cacheDirectory()
        let game = game(name: "Game", titleId: "0100000000010000")
        _ = try await NintendoStoreMetadataService(client: client, cacheDirectory: cache).metadata(for: game)
        let offline = NintendoStoreMetadataService(client: FakeClient(), cacheDirectory: cache)
        for language in [AppLanguage.english, .italian] {
            let result = try await offline.metadata(for: game, locale: AppLocale(language: language, region: "CH"))
            XCTAssertEqual(result.description, "English cached text.")
            XCTAssertEqual(result.descriptionLanguage, "en")
        }
    }

    func testExpiredTranslationSurvivesPartialProviderFailure() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"English description.","url":"/games/detail/game-switch/"}]}"#.utf8)
        client.responses["lang=it"] = Data(#"{"name":"Game","description":"Descrizione italiana conservata."}"#.utf8)
        let cache = cacheDirectory()
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cache)
        let game = game(name: "Game", titleId: "0100000000010000")
        let locale = AppLocale(language: .italian, region: "CH")
        var first = try await service.metadata(for: game, locale: locale)
        first.fetchedAt = Date().addingTimeInterval(-9 * 24 * 3600)
        let file = cache.appendingPathComponent("localized/it_CH/0100000000010000.json")
        try JSONEncoder().encode(first).write(to: file)
        client.responses.removeValue(forKey: "lang=it")
        let refreshed = try await service.metadata(for: game, locale: locale)
        XCTAssertEqual(refreshed.description, "Descrizione italiana conservata.")
        XCTAssertEqual(refreshed.descriptionLanguage, "it")
        XCTAssertEqual(service.cached(for: game.titleId!, locale: locale)?.description, first.description)
    }

    func testEmptyLocalizedResponseDoesNotHideEnglishCache() async throws {
        let english = FakeClient()
        english.responses["ncom_game_en_us/query"] = Data(#"{"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch","description":"Cached English description.","url":"/games/detail/game-switch/"}]}"#.utf8)
        let cache = cacheDirectory()
        let game = game(name: "Game", titleId: "0100000000010000")
        _ = try await NintendoStoreMetadataService(client: english, cacheDirectory: cache).metadata(for: game)
        let partial = FakeClient()
        partial.responses["lang=it"] = Data(#"{"name":"Game","description":""}"#.utf8)
        let service = NintendoStoreMetadataService(client: partial, cacheDirectory: cache)
        let locale = AppLocale(language: .italian, region: "CH")
        let result = try await service.metadata(for: game, locale: locale)
        XCTAssertEqual(result.description, "Cached English description.")
        XCTAssertEqual(result.descriptionLanguage, "en")
        XCTAssertFalse(service.cached(for: game.titleId!, locale: locale)?.description.isEmpty ?? false)
    }

    func testUsesTheLegacyCatalogWithoutFetchingTheProductPage() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"The Legend of Zelda™: Breath of the Wild",
          "nsuid":"70010000000025",
          "description":"Forget everything you know about The Legend of Zelda games. Step into a world of discovery.",
          "developers":["Nintendo"],"publishers":["Nintendo"],
          "genres":["Adventure","Action"],
          "releaseDateDisplay":"2017-03-03T08:00:00.000Z",
          "url":"/games/detail/the-legend-of-zelda-breath-of-the-wild-switch/",
          "boxart":"https://assets.nintendo.com/boxart.jpg",
          "horizontalHeaderImage":"https://assets.nintendo.com/hero.jpg",
          "platform":"Nintendo Switch"}]}
        """.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let metadata = try await service.metadata(for: game(name: "The Legend of Zelda: Breath of the Wild",
                                                           titleId: "01007EF00011E000"))
        XCTAssertEqual(metadata.name, "The Legend of Zelda™: Breath of the Wild")
        XCTAssertTrue(metadata.description.contains("Forget everything"))
        XCTAssertEqual(metadata.genres, ["Adventure", "Action"])
        XCTAssertEqual(metadata.publishers, ["Nintendo"])
        XCTAssertEqual(metadata.releaseYear, "2017")
        XCTAssertEqual(metadata.storeURL.absoluteString,
                       "https://www.nintendo.com/games/detail/the-legend-of-zelda-breath-of-the-wild-switch/")
        XCTAssertFalse(client.requested.contains { $0.contains("nintendo.com/us/store/products") })
    }

    func testFallsBackToTheProductPageForNewerGames() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        client.responses["store_all_products_en_us/query"] = Data("""
        {"hits":[{"title":"Super Mario Bros.™ Wonder","nsuid":"70010000068688",
          "platform":"Nintendo Switch","topLevelCategory":"Games",
          "url":"/us/store/products/super-mario-bros-wonder-switch/"}]}
        """.utf8)
        let page = """
        <html><script id="__NEXT_DATA__" type="application/json">
        {"props":{"pageProps":{
          "initialApolloState":{
            "Product:{\\"sku\\":\\"7100068688\\"}":{
              "name":"Super Mario Bros.™ Wonder",
              "description":"Classic Mario side-scrolling gameplay is turned on its head with Wonder Flowers.",
              "tags":{"genres":[{"label":"Action"}]},
              "productImage":{"url":"https://assets.nintendo.com/wonder.jpg"},
              "releaseDate":"2023-10-20T00:00:00.000Z"
            }
          },
          "linkedData":[{"publisher":{"name":"Nintendo"}}]
        }}}
        </script></html>
        """
        client.responses["nintendo.com/us/store/products/super-mario-bros-wonder-switch"] = Data(page.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let metadata = try await service.metadata(for: game(name: "Super Mario Bros. Wonder",
                                                           titleId: "010015100B514000"))
        XCTAssertEqual(metadata.name, "Super Mario Bros.™ Wonder")
        XCTAssertTrue(metadata.description.contains("Wonder Flowers"))
        XCTAssertEqual(metadata.genres, ["Action"])
        XCTAssertEqual(metadata.publishers, ["Nintendo"])
        XCTAssertEqual(metadata.releaseYear, "2023")
        XCTAssertEqual(metadata.storeURL.absoluteString,
                       "https://www.nintendo.com/us/store/products/super-mario-bros-wonder-switch/")
        XCTAssertEqual(metadata.headerImageURL?.absoluteString, "https://assets.nintendo.com/wonder.jpg")
        XCTAssertNil(metadata.imageURL)
    }

    func testSwitch2GameFindsItsSwitch2ProductPage() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        client.responses["store_all_products_en_us/query"] = Data("""
        {"hits":[{"title":"Donkey Kong™ Bananza","nsuid":"70010000096809",
          "platform":"Nintendo Switch 2","topLevelCategory":"Games",
          "url":"/us/store/products/donkey-kong-bananza-switch-2/"},
          {"title":"amiibo™ - Donkey Kong™ Bananza Series","platform":"Nintendo Switch",
          "topLevelCategory":"Hardware","url":"/us/store/products/amiibo-dk/"}]}
        """.utf8)
        let page = """
        <html><script id="__NEXT_DATA__" type="application/json">
        {"props":{"pageProps":{
          "initialApolloState":{
            "Product:{\\"sku\\":\\"7500062442\\"}":{"name":"Donkey Kong™ Bananza: DK Island & Emerald Rush","description":""},
            "Product:{\\"sku\\":\\"7100096809\\"}":{
              "name":"Donkey Kong™ Bananza",
              "description":"Smash and bash your way through a vast underground world.",
              "tags":{"genres":[{"label":"Action"},{"label":"Adventure"}]},
              "productImage":{"url":"https://assets.nintendo.com/bananza.jpg"},
              "releaseDate":"2025-07-17"
            }
          },
          "linkedData":[{"publisher":{"name":"Nintendo"}}]
        }}}
        </script></html>
        """
        client.responses["nintendo.com/us/store/products/donkey-kong-bananza-switch-2"] = Data(page.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let metadata = try await service.metadata(for: game(name: "Donkey Kong Bananza", titleId: "040074A01BF12000"))
        XCTAssertEqual(metadata.name, "Donkey Kong™ Bananza")
        XCTAssertTrue(metadata.description.contains("underground world"))
        XCTAssertEqual(metadata.genres, ["Action", "Adventure"])
        XCTAssertEqual(metadata.headerImageURL?.absoluteString, "https://assets.nintendo.com/bananza.jpg")
    }

    func testStorePlatformsPutTheTitleIdsOwnFirst() {
        XCTAssertEqual(NintendoStoreMetadataService.platforms(forTitleId: "040074A01BF12000"),
                       ["Nintendo Switch 2", "Nintendo Switch"])
        XCTAssertEqual(NintendoStoreMetadataService.platforms(forTitleId: "010015100B514000"),
                       ["Nintendo Switch", "Nintendo Switch 2"])
        let hits = ["Nintendo Switch", "Wii U", "Nintendo Switch 2"]
        XCTAssertEqual(NintendoStoreMetadataService.ordered(hits, platform: { $0 }, titleId: "0400C3F00006E000"),
                       ["Nintendo Switch 2", "Nintendo Switch"])
    }

    func testCachesTheResult() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"Super Mario Odyssey™","nsuid":"70010000001130",
          "description":"Explore incredible places far from the Mushroom Kingdom.",
          "developers":["Nintendo"],"publishers":["Nintendo"],"genres":["Platformer"],
          "releaseDateDisplay":"2017-10-27T07:00:00.000Z",
          "url":"/games/detail/super-mario-odyssey-switch/",
          "platform":"Nintendo Switch"}]}
        """.utf8)
        let cache = cacheDirectory()
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cache)
        _ = try await service.metadata(for: game(name: "Super Mario Odyssey", titleId: "0100000000010000"))
        XCTAssertNotNil(service.cached(for: "0100000000010000"))
        let second = NintendoStoreMetadataService(client: FakeClient(), cacheDirectory: cache)
        let cached = try await second.metadata(for: game(name: "Super Mario Odyssey", titleId: "0100000000010000"))
        XCTAssertTrue(cached.description.contains("Mushroom Kingdom"))
    }

    func testCacheSizeAndClear() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NXMeta-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("a.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("b.json"))
        let service = NintendoStoreMetadataService(client: URLSessionNintendoStoreClient(),
                                                   cacheDirectory: dir)
        XCTAssertGreaterThan(service.cacheSize(), 0)
        service.clearCache()
        XCTAssertEqual(service.cacheSize(), 0)
    }

    func testNoResultThrows() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        client.responses["store_all_products_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        do {
            _ = try await service.metadata(for: game(name: "Unknown Game", titleId: "0100000000000000"))
            XCTFail("expected notFound")
        } catch let error as NintendoStoreError {
            XCTAssertEqual(error, .notFound)
        }
    }

    // MARK: - titledb details

    private let tid = "01007EF00011E000"

    private var titleDBJSON: Data {
        let shots = (1...6).map { "\"http://api.nlib.cc/nx/01007EF00011E000/screen/\($0)\"" }.joined(separator: ",")
        return Data("""
        {"id":"01007EF00011E000","name":"Zelda","screens":{"count":6,"screenshots":[\(shots)]},"releaseDate":"2017-03-03","developer":null,"category":["Adventure","Action","RPG","Other"]}
        """.utf8)
    }

    private func titleDBOnlyClient(_ json: Data) -> FakeClient {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        client.responses["store_all_products_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        client.responses["api.nlib.cc/nx/\(tid)"] = json
        return client
    }

    func testParsesSixScreenshotsAsHTTPS() async throws {
        let service = NintendoStoreMetadataService(client: titleDBOnlyClient(titleDBJSON), cacheDirectory: cacheDirectory())
        let meta = try await service.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(meta.screenshotURLs.count, 6)
        XCTAssertTrue(meta.screenshotURLs.allSatisfy { $0.scheme == "https" && $0.host == "api.nlib.cc" })
        XCTAssertEqual(meta.releaseDate, "2017-03-03")
    }

    func testCategoryBecomesGenresWithoutOther() async throws {
        let service = NintendoStoreMetadataService(client: titleDBOnlyClient(titleDBJSON), cacheDirectory: cacheDirectory())
        let meta = try await service.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(meta.genres, ["Adventure", "Action", "RPG"])
        XCTAssertEqual(meta.developers, [])
    }

    func testStorePathWinsAndTitleDBOnlyFillsScreenshots() async throws {
        let client = FakeClient()
        client.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"Zelda","description":"A long enough description.","developers":["Nintendo"],
          "genres":["Adventure"],"releaseDateDisplay":"2017-03-03T08:00:00.000Z",
          "url":"/games/detail/z/","platform":"Nintendo Switch"}]}
        """.utf8)
        client.responses["api.nlib.cc/nx/\(tid)"] = titleDBJSON
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let meta = try await service.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(meta.genres, ["Adventure"])
        XCTAssertEqual(meta.developers, ["Nintendo"])
        XCTAssertEqual(meta.screenshotURLs.count, 6)
        XCTAssertEqual(client.requested.filter { $0.contains("api.nlib.cc") }.count, 1)
    }

    func testMissingScreensGivesEmptyArray() async throws {
        let json = Data(#"{"id":"01007EF00011E000","name":"Zelda","releaseDate":20170303}"#.utf8)
        let service = NintendoStoreMetadataService(client: titleDBOnlyClient(json), cacheDirectory: cacheDirectory())
        let meta = try await service.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(meta.screenshotURLs, [])
        XCTAssertEqual(meta.releaseDate, "2017-03-03")
    }

    func testYoungCacheWithoutScreenshotsRefetchesOncePerSession() async throws {
        let cache = cacheDirectory()
        let noScreens = Data(#"{"id":"01007EF00011E000","name":"Zelda","releaseDate":20170303}"#.utf8)
        let first = NintendoStoreMetadataService(client: titleDBOnlyClient(noScreens), cacheDirectory: cache)
        let old = try await first.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(old.screenshotURLs, [])

        // A new session: the young entry without screenshots is re-fetched once.
        let client = titleDBOnlyClient(titleDBJSON)
        let second = NintendoStoreMetadataService(client: client, cacheDirectory: cache)
        XCTAssertFalse(second.isFresh(old))
        let refreshed = try await second.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(refreshed.screenshotURLs.count, 6)

        // Offline in another session: one failed attempt, then the cache is used without asking again.
        let offlineCache = cacheDirectory()
        _ = try await NintendoStoreMetadataService(client: titleDBOnlyClient(noScreens),
                                                   cacheDirectory: offlineCache)
            .metadata(for: game(name: "Zelda", titleId: tid))
        let offline = FakeClient()
        let third = NintendoStoreMetadataService(client: offline, cacheDirectory: offlineCache)
        _ = try await third.metadata(for: game(name: "Zelda", titleId: tid))
        let afterFirst = offline.requested.count
        XCTAssertGreaterThan(afterFirst, 0)
        let cached = try await third.metadata(for: game(name: "Zelda", titleId: tid))
        XCTAssertEqual(offline.requested.count, afterFirst)
        XCTAssertTrue(third.isFresh(cached))
    }

    func testOldCacheWithoutScreenshotsDecodes() throws {
        let json = Data("""
        {"titleId":"A","name":"N","description":"D","developers":[],"publishers":[],"genres":[],
         "storeURL":"https://www.nintendo.com","fetchedAt":0}
        """.utf8)
        let meta = try JSONDecoder().decode(NintendoStoreMetadata.self, from: json)
        XCTAssertEqual(meta.screenshotURLs, [])
    }

    func testOfflineWithoutCacheThrowsAndNoTitleIdSkipsTitledb() async throws {
        let client = FakeClient() // every request throws
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        do {
            _ = try await service.metadata(for: game(name: "Zelda", titleId: tid))
            XCTFail("expected throw")
        } catch {}

        let client2 = FakeClient()
        client2.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        client2.responses["store_all_products_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        let service2 = NintendoStoreMetadataService(client: client2, cacheDirectory: cacheDirectory())
        let noID = PortedGame(name: "Zelda", url: URL(fileURLWithPath: "/tmp/z.app"), platform: .macApp,
                              sizeBytes: 1, modificationDate: Date(), titleId: nil)
        do {
            _ = try await service2.metadata(for: noID)
            XCTFail("expected throw")
        } catch {}
        XCTAssertFalse(client2.requested.contains { $0.contains("api.nlib.cc") })
    }

    // MARK: - Store URL validation, bounded client, and openURL guard

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StoreClientStub.self]
        return URLSession(configuration: config)
    }

    func testValidatedStoreURLAcceptsNintendoPathsAndHTTPS() {
        XCTAssertEqual(
            NintendoStoreMetadata.validatedStoreURL(from: "/games/detail/zelda-switch/")?.absoluteString,
            "https://www.nintendo.com/games/detail/zelda-switch/"
        )
        XCTAssertEqual(
            NintendoStoreMetadata.validatedStoreURL(from: "/us/store/products/super-mario-bros-wonder-switch/")?.absoluteString,
            "https://www.nintendo.com/us/store/products/super-mario-bros-wonder-switch/"
        )
        XCTAssertEqual(
            NintendoStoreMetadata.validatedStoreURL(from: "https://www.nintendo.com/us/store/products/wonder/")?.absoluteString,
            "https://www.nintendo.com/us/store/products/wonder/"
        )
        XCTAssertNotNil(
            NintendoStoreMetadata.validatedStoreURL(from: "https://www.nintendo.com:443/us/store/products/wonder/")
        )
    }

    func testValidatedStoreURLRejectsUntrustedURLs() {
        let rejected = [
            "http://www.nintendo.com/us/store/products/wonder/",
            "https://evil.example/us/store/products/wonder/",
            "https://nintendo.com/us/store/products/wonder/",
            "https://www.nintendo.com:8443/us/store/products/wonder/",
            "https://www.nintendo.com@evil.example/us/store/products/wonder/",
            "https://user@www.nintendo.com/us/store/products/wonder/",
            "https://user:pass@www.nintendo.com/us/store/products/wonder/",
            "@evil.example/us/store/products/wonder/",
            "//evil.example/us/store/products/wonder/",
            "httpcustom://www.nintendo.com/us/store/products/wonder/",
            "file:///System/Applications/Calculator.app",
            "javascript:alert(1)",
            "",
        ]
        for raw in rejected {
            XCTAssertNil(NintendoStoreMetadata.validatedStoreURL(from: raw), "Expected rejection for \(raw)")
        }
    }

    func testFetchStoreRejectsMaliciousNewHitURLsWithoutFetching() async throws {
        let maliciousURLs = [
            "http://www.nintendo.com/us/store/products/bad/",
            "https://evil.example/us/store/products/bad/",
            "https://www.nintendo.com@evil.example/bad/",
            "@evil.example/bad/",
            "//evil.example/bad/",
            "httpcustom://www.nintendo.com/bad/",
        ]
        for bad in maliciousURLs {
            let client = FakeClient()
            client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
            client.responses["store_all_products_en_us/query"] = Data("""
            {"hits":[{"title":"Wonder","nsuid":"70010000068688",
              "platform":"Nintendo Switch","topLevelCategory":"Games",
              "url":"\(bad)"}]}
            """.utf8)
            let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
            do {
                _ = try await service.metadata(for: game(name: "Wonder", titleId: "0100000000000000"))
                XCTFail("Expected notFound for malicious URL \(bad)")
            } catch let error as NintendoStoreError {
                XCTAssertEqual(error, .notFound)
            }
            XCTAssertFalse(client.requested.contains { $0.contains("evil.example") || $0.contains("/bad/") },
                           "Must not fetch untrusted URL \(bad)")
        }
    }

    func testLegacyHitWithMaliciousURLFallsBackToNintendoHome() async throws {
        let maliciousURLs = [
            "http://www.nintendo.com/games/detail/bad/",
            "https://evil.example/phish",
            "https://www.nintendo.com@evil.example/phish",
            "@evil.example/phish",
            "//evil.example/phish",
            "httpcustom://evil.example/phish",
            "file:///System/Applications/Calculator.app",
        ]
        for bad in maliciousURLs {
            let client = FakeClient()
            client.responses["ncom_game_en_us/query"] = Data("""
            {"hits":[{"title":"Zelda","nsuid":"1","platform":"Nintendo Switch",
              "description":"English description.","url":"\(bad)"}]}
            """.utf8)
            let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
            let meta = try await service.metadata(for: game(name: "Zelda", titleId: "0100000000010000"))
            XCTAssertEqual(meta.storeURL, NintendoStoreMetadata.defaultStoreURL,
                           "Expected fallback to defaultStoreURL for \(bad)")
        }
    }

    func testDecodedCacheSanitizesInvalidStoreURL() throws {
        let badURLs = [
            "file:///System/Applications/Calculator.app",
            "https://evil.example/phish",
            "http://www.nintendo.com/games/detail/zelda/",
            "https://www.nintendo.com@evil.example/games/detail/zelda/",
            "httpcustom://www.nintendo.com/games/detail/zelda/",
        ]
        for bad in badURLs {
            let json = Data("""
            {"titleId":"A","name":"N","description":"D","developers":[],"publishers":[],"genres":[],
             "storeURL":"\(bad)","fetchedAt":0}
            """.utf8)
            let meta = try JSONDecoder().decode(NintendoStoreMetadata.self, from: json)
            XCTAssertEqual(meta.storeURL, NintendoStoreMetadata.defaultStoreURL,
                           "Expected cached storeURL \(bad) to sanitize to defaultStoreURL")
        }

        let validJSON = Data("""
        {"titleId":"A","name":"N","description":"D","developers":[],"publishers":[],"genres":[],
         "storeURL":"https://www.nintendo.com/us/store/products/wonder/","fetchedAt":0}
        """.utf8)
        let validMeta = try JSONDecoder().decode(NintendoStoreMetadata.self, from: validJSON)
        XCTAssertEqual(validMeta.storeURL.absoluteString, "https://www.nintendo.com/us/store/products/wonder/")
    }

    func testURLSessionClientRejectsDisallowedHostsAndSchemes() async throws {
        StoreClientStub.reset()
        StoreClientStub.body = Data("ok".utf8)
        let client = URLSessionNintendoStoreClient(session: stubbedSession(), limit: 1024)

        let disallowed = [
            "http://www.nintendo.com/us/store/products/wonder/",
            "https://evil.example/us/store/products/wonder/",
            "https://www.nintendo.com@evil.example/us/store/products/wonder/",
            "https://www.nintendo.com:8443/us/store/products/wonder/",
            "httpcustom://www.nintendo.com/us/store/products/wonder/",
        ]
        for raw in disallowed {
            let url = try XCTUnwrap(URL(string: raw))
            do {
                _ = try await client.data(for: URLRequest(url: url))
                XCTFail("Expected URLError(.badURL) for \(raw)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .badURL, "Unexpected error for \(raw): \(error)")
            }
        }
        XCTAssertTrue(StoreClientStub.snapshotRequested().isEmpty, "Disallowed URLs must not reach the network")

        let allowed = [
            "https://www.nintendo.com/us/store/products/wonder/",
            "https://U3B6GR4UA3-dsn.algolia.net/1/indexes/ncom_game_en_us/query",
            "https://api.nlib.cc/nx/01007EF00011E000",
        ]
        for raw in allowed {
            let url = try XCTUnwrap(URL(string: raw))
            let (data, response) = try await client.data(for: URLRequest(url: url))
            XCTAssertEqual(response.statusCode, 200)
            XCTAssertEqual(data, Data("ok".utf8))
        }
    }

    func testURLSessionClientRejectsOversizedResponse() async throws {
        StoreClientStub.reset()
        let client = URLSessionNintendoStoreClient(session: stubbedSession(), limit: 32)
        let url = URL(string: "https://www.nintendo.com/us/store/products/wonder/")!

        StoreClientStub.declaredLength = 64
        StoreClientStub.chunks = [Data(repeating: 0x41, count: 8)]
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected URLError(.dataLengthExceedsMaximum) for oversized Content-Length")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        StoreClientStub.reset()
        StoreClientStub.chunks = [Data(repeating: 0x41, count: 20), Data(repeating: 0x42, count: 20)]
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected URLError(.dataLengthExceedsMaximum) for oversized streamed body")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        StoreClientStub.reset()
        StoreClientStub.chunks = [Data(repeating: 0x43, count: 12), Data(repeating: 0x44, count: 12)]
        do {
            _ = try await client.data(for: URLRequest(url: url), maxBytes: 16)
            XCTFail("Expected URLError(.dataLengthExceedsMaximum) for per-call maxBytes cap")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        StoreClientStub.reset()
        StoreClientStub.body = Data(repeating: 0x45, count: 16)
        let (cappedData, cappedResponse) = try await client.data(for: URLRequest(url: url), maxBytes: 16)
        XCTAssertEqual(cappedResponse.statusCode, 200)
        XCTAssertEqual(cappedData, Data(repeating: 0x45, count: 16))
    }

    func testURLSessionClientBlocksRedirects() async throws {
        let original = URL(string: "https://www.nintendo.com/us/store/products/wonder/")!
        let client = URLSessionNintendoStoreClient(session: stubbedSession(), limit: 1024)

        let redirectTargets = [
            "https://evil.example/redirected",
            "https://www.nintendo.com/us/store/products/other/",
            "https://api.nlib.cc/nx/01007EF00011E000",
        ]
        for rawTarget in redirectTargets {
            StoreClientStub.reset()
            let target = try XCTUnwrap(URL(string: rawTarget))
            StoreClientStub.redirect = target
            let (_, response) = try await client.data(for: URLRequest(url: original))
            XCTAssertEqual(response.statusCode, 302, "Store client must return raw 302 for \(rawTarget)")
            XCTAssertEqual(response.url, original)
            XCTAssertFalse(StoreClientStub.snapshotRequested().contains(target.absoluteString),
                           "Redirect target \(rawTarget) must never be requested")
        }

        StoreClientStub.reset()
        StoreClientStub.body = Data("ok".utf8)
        StoreClientStub.responseURLOverride = URL(string: "https://www.nintendo.com/us/store/products/other/")!
        do {
            _ = try await client.data(for: URLRequest(url: original))
            XCTFail("Expected URLError(.badServerResponse) when response URL differs from request URL")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badServerResponse)
        }
    }

    func testOpenURLValidatorRejectsNonHTTPSSchemes() throws {
        let disallowed = [
            "http://www.nintendo.com/us/store/products/wonder/",
            "file:///System/Applications/Calculator.app",
            "javascript:alert(1)",
            "httpcustom://www.nintendo.com/us/store/products/wonder/",
            "mailto:player@example.com",
            "https:///missing-host",
        ]
        for raw in disallowed {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(BackgroundSourceID.isHTTPS(url), "Expected openURL guard to reject \(raw)")
        }

        let allowed = [
            "https://www.nintendo.com/us/store/products/wonder/",
            "https://store.steampowered.com/app/620/",
            "https://howlongtobeat.com/game/123",
            "https://gamebanana.com/mods/123",
            "HTTPS://www.nintendo.com/",
        ]
        for raw in allowed {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(BackgroundSourceID.isHTTPS(url), "Expected openURL guard to allow \(raw)")
        }
    }

    /// Counting FileManager subclass for verifying localized directory enumeration counts.
    private final class CountingFileManager: FileManager, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var localizedEnumerationCount = 0

        func resetCounts() {
            lock.lock()
            localizedEnumerationCount = 0
            lock.unlock()
        }

        override func contentsOfDirectory(
            at url: URL,
            includingPropertiesForKeys keys: [URLResourceKey]?,
            options mask: FileManager.DirectoryEnumerationOptions = []
        ) throws -> [URL] {
            if url.lastPathComponent == "localized" {
                lock.lock()
                localizedEnumerationCount += 1
                lock.unlock()
            }
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }
    }

    func testCachedForDisplayEnumeratesLocalizedDirectoryAtMostOnceOnMissAndFallback() throws {
        let cache = cacheDirectory()
        let fm = CountingFileManager()
        let localizedRoot = cache.appendingPathComponent("localized")
        for folder in ["it_IT", "de_DE", "es_ES"] {
            try fm.createDirectory(at: localizedRoot.appendingPathComponent(folder), withIntermediateDirectories: true)
        }

        let now = Date()
        let exactID = "0100000000001001"
        let exactMeta = NintendoStoreMetadata(
            titleId: exactID, name: "Exact", description: "English exact.",
            developers: [], publishers: [], genres: [], releaseDate: nil,
            storeURL: NintendoStoreMetadata.defaultStoreURL, imageURL: nil, headerImageURL: nil,
            nsuid: nil, fetchedAt: now
        )
        try JSONEncoder().encode(exactMeta).write(to: cache.appendingPathComponent("\(exactID).json"))

        let fallbackID = "0100000000001002"
        var olderIT = NintendoStoreMetadata(
            titleId: fallbackID, name: "Fallback", description: "Vecchia descrizione.",
            developers: [], publishers: [], genres: [], releaseDate: nil,
            storeURL: NintendoStoreMetadata.defaultStoreURL, imageURL: nil, headerImageURL: nil,
            nsuid: nil, fetchedAt: now.addingTimeInterval(-3600)
        )
        olderIT.descriptionLanguage = "it"
        olderIT.localeKey = "it_IT"
        var newerDE = NintendoStoreMetadata(
            titleId: fallbackID, name: "Fallback", description: "Neuere Beschreibung.",
            developers: [], publishers: [], genres: [], releaseDate: nil,
            storeURL: NintendoStoreMetadata.defaultStoreURL, imageURL: nil, headerImageURL: nil,
            nsuid: nil, fetchedAt: now
        )
        newerDE.descriptionLanguage = "de"
        newerDE.localeKey = "de_DE"
        try JSONEncoder().encode(olderIT).write(to: localizedRoot.appendingPathComponent("it_IT/\(fallbackID).json"))
        try JSONEncoder().encode(newerDE).write(to: localizedRoot.appendingPathComponent("de_DE/\(fallbackID).json"))

        let service = NintendoStoreMetadataService(client: FakeClient(), cacheDirectory: cache, fileManager: fm)
        let enUS = AppLocale(language: .english, region: "US")
        let frFR = AppLocale(language: .french, region: "FR")

        // 1. Exact cache hit enumerates `localized` 0 times.
        fm.resetCounts()
        let hit = try XCTUnwrap(service.cachedForDisplay(for: exactID, locale: enUS))
        XCTAssertEqual(hit.name, "Exact")
        XCTAssertEqual(fm.localizedEnumerationCount, 0)

        // 2. Cross-language fallback enumerates `localized` at most once and picks the newest entry.
        fm.resetCounts()
        let fallback = try XCTUnwrap(service.cachedForDisplay(for: fallbackID, locale: frFR))
        XCTAssertEqual(fallback.description, "Neuere Beschreibung.")
        XCTAssertEqual(fm.localizedEnumerationCount, 1)

        // 3. Complete cache miss enumerates `localized` at most once (never twice).
        fm.resetCounts()
        XCTAssertNil(service.cachedForDisplay(for: "0100000000009999", locale: frFR))
        XCTAssertEqual(fm.localizedEnumerationCount, 1)

        // 4. Same-language region fallback enumerates `localized` at most once.
        fm.resetCounts()
        let swissGerman = try XCTUnwrap(service.cachedForDisplay(for: fallbackID, locale: AppLocale(language: .german, region: "CH")))
        XCTAssertEqual(swissGerman.description, "Neuere Beschreibung.")
        XCTAssertEqual(fm.localizedEnumerationCount, 1)
    }

    // MARK: - Parallel per-game fetches and benchmarks

    private func modernProductPageHTML(name: String, description: String, imageURL: String) -> Data {
        let html = """
        <html><script id="__NEXT_DATA__" type="application/json">
        {"props":{"pageProps":{
          "initialApolloState":{
            "Product:{\\"sku\\":\\"7100068688\\"}":{
              "name":"\(name)",
              "description":"\(description)",
              "tags":{"genres":[{"label":"Action"}]},
              "productImage":{"url":"\(imageURL)"},
              "releaseDate":"2025-07-17"
            }
          },
          "linkedData":[{"publisher":{"name":"Nintendo"}}]
        }}}
        </script></html>
        """
        return Data(html.utf8)
    }

    func testUncachedModernNonEnglishGameSendsAtMostOneRequestPerEndpoint() async throws {
        let cases: [(name: String, titleId: String, platform: String, slug: String)] = [
            ("Super Mario Bros. Wonder", "010015100B514000", "Nintendo Switch", "super-mario-bros-wonder-switch"),
            ("Donkey Kong Bananza", "040074A01BF12000", "Nintendo Switch 2", "donkey-kong-bananza-switch-2"),
        ]
        let italian = AppLocale(language: .italian, region: "IT")

        for item in cases {
            let client = FakeClient()
            client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
            client.responses["store_all_products_en_us/query"] = Data("""
            {"hits":[{"title":"\(item.name)","nsuid":"70010000068688",
              "platform":"\(item.platform)","topLevelCategory":"Games",
              "url":"/us/store/products/\(item.slug)/"}]}
            """.utf8)
            client.responses["nintendo.com/us/store/products/\(item.slug)"] = modernProductPageHTML(
                name: item.name,
                description: "English store description.",
                imageURL: "https://assets.nintendo.com/\(item.slug).jpg"
            )
            client.responses["api.nlib.cc/nx/\(item.titleId)"] = Data("""
            {"id":"\(item.titleId)","name":"\(item.name)","description":"Descrizione italiana per \(item.name).",
             "screens":{"count":2,"screenshots":["https://api.nlib.cc/nx/\(item.titleId)/screen/1","https://api.nlib.cc/nx/\(item.titleId)/screen/2"]}}
            """.utf8)

            let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
            let meta = try await service.metadata(for: game(name: item.name, titleId: item.titleId), locale: italian)

            XCTAssertEqual(meta.description, "Descrizione italiana per \(item.name).")
            XCTAssertEqual(meta.descriptionLanguage, "it")
            XCTAssertEqual(meta.screenshotURLs.count, 2)
            XCTAssertEqual(client.requested.filter { $0.contains("ncom_game_en_us/query") }.count, 1,
                           "Expected at most 1 legacy Algolia query for \(item.name)")
            XCTAssertEqual(client.requested.filter { $0.contains("store_all_products_en_us/query") }.count, 1,
                           "Expected at most 1 new Algolia query for \(item.name)")
            XCTAssertEqual(client.requested.filter { $0.contains("nintendo.com/us/store/products/\(item.slug)") }.count, 1,
                           "Expected at most 1 product page fetch for \(item.name)")
            let titleDBCalls = client.requested.filter { $0.contains("api.nlib.cc/nx/\(item.titleId)") }
            XCTAssertEqual(titleDBCalls.count, 1, "Expected at most 1 TitleDB request for \(item.name)")
            XCTAssertTrue(titleDBCalls.first?.contains("lang=it") == true, "TitleDB must request locale.metadataLanguage directly")
            XCTAssertFalse(client.requested.contains { $0.contains("lang=en") }, "Must not send a separate lang=en TitleDB request")
        }
    }

    func testPerGameLookupsOverlapInFlightAndFinishInTwoSimulatedRTTs() async throws {
        let rttMs: Double = 60
        let delayNs: UInt64 = UInt64(rttMs * 1_000_000)
        let italian = AppLocale(language: .italian, region: "IT")

        // 1. Modern uncached Switch 2 game in non-English locale: ~2 RTTs instead of 6 RTTs.
        let modernClient = FakeClient()
        modernClient.delayNanoseconds = delayNs
        let modernTID = "040074A01BF12000"
        modernClient.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        modernClient.responses["store_all_products_en_us/query"] = Data("""
        {"hits":[{"title":"Donkey Kong Bananza","nsuid":"70010000096809",
          "platform":"Nintendo Switch 2","topLevelCategory":"Games",
          "url":"/us/store/products/donkey-kong-bananza-switch-2/"}]}
        """.utf8)
        modernClient.responses["nintendo.com/us/store/products/donkey-kong-bananza-switch-2"] = modernProductPageHTML(
            name: "Donkey Kong Bananza",
            description: "English store description.",
            imageURL: "https://assets.nintendo.com/bananza.jpg"
        )
        modernClient.responses["api.nlib.cc/nx/\(modernTID)"] = Data("""
        {"id":"\(modernTID)","name":"Donkey Kong Bananza","description":"Descrizione italiana.",
         "screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/\(modernTID)/screen/1"]}}
        """.utf8)

        let modernService = NintendoStoreMetadataService(client: modernClient, cacheDirectory: cacheDirectory())
        let modernStart = CFAbsoluteTimeGetCurrent()
        let modernMeta = try await modernService.metadata(
            for: game(name: "Donkey Kong Bananza", titleId: modernTID),
            locale: italian
        )
        let modernElapsedMs = (CFAbsoluteTimeGetCurrent() - modernStart) * 1000.0

        XCTAssertEqual(modernMeta.description, "Descrizione italiana.")
        XCTAssertEqual(modernMeta.descriptionLanguage, "it")
        XCTAssertEqual(modernMeta.screenshotURLs.count, 1)
        XCTAssertGreaterThanOrEqual(modernClient.maxInFlight, 3,
                                    "searchOld, searchNew, and api.nlib.cc must overlap in flight")
        XCTAssertEqual(modernClient.requested.count, 4)
        XCTAssertLessThan(modernElapsedMs, rttMs * 4.0,
                          "Modern uncached non-English fetch should complete in ~2 RTTs (got \(modernElapsedMs) ms vs 6-RTT baseline \(rttMs * 6) ms)")

        // 2. Legacy uncached Switch game in non-English locale: ~1 RTT instead of 3 RTTs, no product page fetch.
        let legacyClient = FakeClient()
        legacyClient.delayNanoseconds = delayNs
        let legacyTID = "01007EF00011E000"
        legacyClient.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"Zelda","nsuid":"1","platform":"Nintendo Switch",
          "description":"English legacy description.","url":"/games/detail/zelda-switch/"}]}
        """.utf8)
        legacyClient.responses["store_all_products_en_us/query"] = Data("""
        {"hits":[{"title":"Zelda","nsuid":"1","platform":"Nintendo Switch","topLevelCategory":"Games",
          "url":"/us/store/products/zelda-switch/"}]}
        """.utf8)
        legacyClient.responses["api.nlib.cc/nx/\(legacyTID)"] = Data("""
        {"id":"\(legacyTID)","name":"Zelda","description":"Descrizione legacy italiana.",
         "screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/\(legacyTID)/screen/1"]}}
        """.utf8)

        let legacyService = NintendoStoreMetadataService(client: legacyClient, cacheDirectory: cacheDirectory())
        let legacyStart = CFAbsoluteTimeGetCurrent()
        let legacyMeta = try await legacyService.metadata(for: game(name: "Zelda", titleId: legacyTID), locale: italian)
        let legacyElapsedMs = (CFAbsoluteTimeGetCurrent() - legacyStart) * 1000.0

        XCTAssertEqual(legacyMeta.description, "Descrizione legacy italiana.")
        XCTAssertEqual(legacyMeta.descriptionLanguage, "it")
        XCTAssertFalse(legacyClient.requested.contains { $0.contains("nintendo.com/us/store/products") },
                       "Legacy hit must win without fetching the product page HTML")
        XCTAssertLessThan(legacyElapsedMs, rttMs * 2.5,
                          "Legacy uncached non-English fetch should complete in ~1 RTT (got \(legacyElapsedMs) ms vs 3-RTT baseline \(rttMs * 3) ms)")

        print(String(
            format: "BENCHMARK (single uncached non-English modern game, %.0fms RTT): baseline = 6 requests / ~%.0f ms | post-fix = %d requests / %.1f ms (peak in-flight = %d)",
            rttMs, rttMs * 6.0, modernClient.requested.count, modernElapsedMs, modernClient.maxInFlight
        ))
    }

    func testTwelveGameUncachedRefreshBenchmark() async throws {
        let rttMs: Double = 25
        let delayNs: UInt64 = UInt64(rttMs * 1_000_000)
        let italian = AppLocale(language: .italian, region: "IT")
        let gameCount = 12
        let games = (0..<gameCount).map { i in
            game(name: "Modern Game \(i)", titleId: String(format: "0400%012X", i + 1))
        }

        func makeModernClient() -> FakeClient {
            let client = FakeClient()
            client.delayNanoseconds = delayNs
            client.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
            client.responses["store_all_products_en_us/query"] = Data("""
            {"hits":[{"title":"Modern Game","nsuid":"70010000096809",
              "platform":"Nintendo Switch 2","topLevelCategory":"Games",
              "url":"/us/store/products/modern-game-switch-2/"}]}
            """.utf8)
            client.responses["nintendo.com/us/store/products/modern-game-switch-2"] = modernProductPageHTML(
                name: "Modern Game",
                description: "English store description.",
                imageURL: "https://assets.nintendo.com/modern.jpg"
            )
            client.responses["api.nlib.cc/nx/0400"] = Data("""
            {"name":"Modern Game","description":"Descrizione italiana."}
            """.utf8)
            return client
        }

        // Post-fix: bounded concurrency = 4 across 12 uncached modern non-English games (3 waves * 2 RTTs = 6 RTTs).
        let client = makeModernClient()
        let service = NintendoStoreMetadataService(client: client, cacheDirectory: cacheDirectory())
        let start = CFAbsoluteTimeGetCurrent()
        var pending = games
        await withTaskGroup(of: Void.self) { group in
            var active = 0
            while active < 4, !pending.isEmpty {
                let g = pending.removeFirst()
                active += 1
                group.addTask { _ = try? await service.metadata(for: g, locale: italian) }
            }
            while await group.next() != nil {
                active -= 1
                if !pending.isEmpty {
                    let g = pending.removeFirst()
                    active += 1
                    group.addTask { _ = try? await service.metadata(for: g, locale: italian) }
                }
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let baselineRequests = gameCount * 6
        let baselineEstimatedMs = Double(baselineRequests) * rttMs

        XCTAssertEqual(client.requested.count, gameCount * 4)
        XCTAssertLessThan(elapsedMs, baselineEstimatedMs * 0.4,
                          "12-game concurrent refresh should be far faster than the serial 6-hop baseline")
        print(String(
            format: "BENCHMARK (12 uncached non-English modern games, %.0fms RTT): baseline serial = %d requests / ~%.0f ms | post-fix (C=4) = %d requests / %.1f ms (peak in-flight = %d)",
            rttMs, baselineRequests, baselineEstimatedMs, client.requested.count, elapsedMs, client.maxInFlight
        ))
    }
}

private final class StoreClientStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var chunks: [Data] = []
    nonisolated(unsafe) static var declaredLength: Int?
    nonisolated(unsafe) static var redirect: URL?
    nonisolated(unsafe) static var responseURLOverride: URL?
    nonisolated(unsafe) private static var requested: [String] = []

    static func reset() {
        lock.lock()
        body = Data()
        chunks = []
        declaredLength = nil
        redirect = nil
        responseURLOverride = nil
        requested = []
        lock.unlock()
    }

    static func snapshotRequested() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.lock.lock()
        Self.requested.append(url.absoluteString)
        let redirectTarget = Self.redirect
        let declared = Self.declaredLength
        let payloadChunks = Self.chunks
        let payload = Self.body
        let overrideURL = Self.responseURLOverride
        Self.lock.unlock()

        if let target = redirectTarget, url != target {
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": target.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        var headers: [String: String] = [:]
        if let declared { headers["Content-Length"] = String(declared) }
        let response = HTTPURLResponse(url: overrideURL ?? url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !payloadChunks.isEmpty {
            for chunk in payloadChunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
        } else if !payload.isEmpty {
            client?.urlProtocol(self, didLoad: payload)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
