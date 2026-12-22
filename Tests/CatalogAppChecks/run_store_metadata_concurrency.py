#!/usr/bin/env python3
"""Check StoreMetadataModel bounded concurrent language fetch, focus priority, circuit breaker, generation guard, and preload interleaving.

Compiles the real StoreMetadataModel against NXLibraryCore and ArcanePorting with isolated
temporary directories and a delayed, concurrency-tracking HTTP client (no windows, network, or player data).
Also records a before-and-after 12-game uncached non-English language refresh benchmark.
"""
import os
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def check_static_invariants():
    src = (ROOT / 'Sources/NXLibrary/ViewModels/StoreMetadataModel.swift').read_text()

    match = re.search(r'static\s+let\s+languageFetchConcurrency\s*=\s*(\d+)', src)
    assert match is not None, 'StoreMetadataModel must declare static let languageFetchConcurrency'
    concurrency = int(match.group(1))
    assert 3 <= concurrency <= 4, f'languageFetchConcurrency must be bounded to 3...4 (got {concurrency})'

    queue_start = src.index('private func queueLanguageFetch(')
    queue_end = src.index('private func scheduleLanguageResume()', queue_start)
    queue_body = src[queue_start:queue_end]
    assert 'withTaskGroup(' in queue_body, 'queueLanguageFetch must use withTaskGroup for bounded concurrency'
    assert 'Self.languageFetchConcurrency' in queue_body, 'queueLanguageFetch must bound active tasks to languageFetchConcurrency'
    assert 'Self.languageFetchFailureLimit' in queue_body, 'queueLanguageFetch must enforce languageFetchFailureLimit'
    assert 'metadataLocaleGeneration == generation' in queue_body, 'queueLanguageFetch must guard state with metadataLocaleGeneration'

    refresh_start = src.index('func refreshLocalizedMetadata()')
    refresh_end = src.index('private var languageFetchQueue', refresh_start)
    refresh_body = src[refresh_start:refresh_end]
    batch_idx = refresh_body.index('self.applyStoreMetadataBatch(')
    completion_body = refresh_body[batch_idx:]
    assert 'languageFetchTask?.cancel()' not in completion_body, (
        'refreshLocalizedMetadata() disk-preload completion must keep ongoing same-generation languageFetchTask'
    )

    fetch_start = src.index('private func fetchStoreMetadata(')
    fetch_end = src.index('func refreshLocalizedMetadata()', fetch_start)
    fetch_body = src[fetch_start:fetch_end]
    assert 'CancellationError' in fetch_body, (
        'fetchStoreMetadata(for:) must not record cancellation as a visible error'
    )


def main():
    check_static_invariants()
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='arcane-store-metadata-concurrency-') as temporary:
        scratch = Path(temporary)

        model_src = (
            (ROOT / 'Sources/NXLibrary/ViewModels/StoreMetadataModel.swift').read_text()
            .replace('MetadataPicks.shared', 'Fixture.metadataPicks')
            .replace('WikipediaDescriptionService.shared', 'Fixture.wiki')
        )
        (scratch / 'StoreMetadataModel.swift').write_text(model_src)

        host = scratch / 'check.swift'
        host.write_text(r'''
import AppKit
import Combine
import Foundation
@testable import NXLibraryCore
@testable import ArcanePorting

enum Fixture {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1])
    static let metadataPicks = MetadataPicks(directory: root.appendingPathComponent("picks"))
    struct StubWiki {
        func cacheSize() -> Int64 { 0 }
        func clearCache() {}
    }
    static let wiki = StubWiki()
}

final class AppViewModel {
    var libraryGames: [PortedGame] = []
    var currentFocusedGame: PortedGame?
    func personalizationKey(for game: PortedGame) -> String {
        game.titleId ?? game.uniqueKey
    }
}

final class DelayingFileManager: FileManager, @unchecked Sendable {
    private let lock = NSLock()
    var delayMicroseconds: useconds_t = 0
    private(set) var localizedEnumerationCount = 0

    func snapshotLocalizedEnumerationCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return localizedEnumerationCount
    }

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        let delay: useconds_t
        if url.lastPathComponent == "localized" {
            lock.lock()
            localizedEnumerationCount += 1
            delay = delayMicroseconds
            lock.unlock()
            if delay > 0 { usleep(delay) }
        }
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

final class DelayedStoreHTTPClient: NintendoStoreHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    var delayNanoseconds: UInt64 = 0
    var failAll = false
    var responses: [String: Data] = [:]
    var perLanguageDelay: [String: UInt64] = [:]

    private(set) var requested: [String] = []
    private(set) var titleDBOrder: [String] = []
    private var inFlightTitleIDs: Set<String> = []
    private(set) var maxConcurrentGames = 0
    private var inFlightRequests = 0
    private(set) var maxInFlightRequests = 0

    func resetMetrics() {
        lock.lock()
        requested.removeAll()
        titleDBOrder.removeAll()
        inFlightTitleIDs.removeAll()
        maxConcurrentGames = 0
        inFlightRequests = 0
        maxInFlightRequests = 0
        lock.unlock()
    }

    func snapshotMetrics() -> (requests: Int, order: [String], maxGames: Int, maxRequests: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (requested.count, titleDBOrder, maxConcurrentGames, maxInFlightRequests)
    }

    private static func extractTitleID(from url: String) -> String? {
        guard let range = url.range(of: "api.nlib.cc/nx/") else { return nil }
        let suffix = url[range.upperBound...]
        let tid = suffix.prefix(16)
        return tid.count == 16 ? String(tid) : nil
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url?.absoluteString ?? ""
        let tid = Self.extractTitleID(from: url)

        lock.lock()
        requested.append(url)
        inFlightRequests += 1
        if inFlightRequests > maxInFlightRequests { maxInFlightRequests = inFlightRequests }
        if let tid {
            titleDBOrder.append(tid)
            inFlightTitleIDs.insert(tid)
            if inFlightTitleIDs.count > maxConcurrentGames {
                maxConcurrentGames = inFlightTitleIDs.count
            }
        }
        var delay = delayNanoseconds
        for (langKey, langDelay) in perLanguageDelay where url.contains(langKey) {
            delay = langDelay
        }
        let shouldFail = failAll
        let payload = responses.first(where: { url.contains($0.key) })?.value
        lock.unlock()

        defer {
            lock.lock()
            inFlightRequests -= 1
            if let tid { inFlightTitleIDs.remove(tid) }
            lock.unlock()
        }

        if delay > 0 {
            try await Task.sleep(nanoseconds: delay)
        }
        if shouldFail {
            throw URLError(.notConnectedToInternet)
        }
        guard let payload else {
            throw URLError(.badServerResponse)
        }
        return (payload, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

func makeGame(_ index: Int, titleId: String) -> PortedGame {
    PortedGame(
        name: "Game \(index)",
        url: URL(fileURLWithPath: "/tmp/Game-\(index).app"),
        platform: .macApp,
        sizeBytes: 1,
        modificationDate: Date(),
        titleId: titleId
    )
}

func makeCachedMetadata(titleId: String, name: String, description: String,
                        localeKey: String = "en_US", descriptionLanguage: String = "en",
                        fetchedAt: Date = Date()) -> NintendoStoreMetadata {
    var meta = NintendoStoreMetadata(
        titleId: titleId,
        name: name,
        description: description,
        developers: ["Nintendo"],
        publishers: ["Nintendo"],
        genres: ["Action"],
        releaseDate: "2024-01-01",
        storeURL: NintendoStoreMetadata.defaultStoreURL,
        imageURL: nil,
        headerImageURL: nil,
        nsuid: nil,
        fetchedAt: fetchedAt,
        screenshotURLs: [URL(string: "https://api.nlib.cc/nx/\(titleId)/screen/1")!]
    )
    meta.localeKey = localeKey
    meta.descriptionLanguage = descriptionLanguage
    return meta
}

func makeModernProductPageHTML(name: String) -> Data {
    let html = """
    <html><script id="__NEXT_DATA__" type="application/json">
    {"props":{"pageProps":{
      "initialApolloState":{
        "Product:{\\"sku\\":\\"7100068688\\"}":{
          "name":"\(name)",
          "description":"English store description.",
          "tags":{"genres":[{"label":"Action"}]},
          "productImage":{"url":"https://assets.nintendo.com/game.jpg"},
          "releaseDate":"2025-07-17"
        }
      },
      "linkedData":[{"publisher":{"name":"Nintendo"}}]
    }}}
    </script></html>
    """
    return Data(html.utf8)
}

@MainActor
func waitUntil(timeoutSeconds: Double = 5.0, condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

@main struct Check {
    @MainActor static func main() async throws {
        var failures = 0
        func require(_ condition: Bool, _ message: String) {
            if condition { print("PASS: " + message) }
            else { failures += 1; print("FAIL: " + message) }
        }

        let root = Fixture.root
        let fallbackDir = root.appendingPathComponent("launchbox-screenshots")
        try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        let fallbackStore = ScreenshotFallbackStore(directory: fallbackDir)

        // 1. Bounded concurrency + focused-game priority + 12-game uncached non-English benchmark
        let rttMs: Double = 35
        let delayNs: UInt64 = UInt64(rttMs * 1_000_000)
        let games = (0..<12).map { i in
            makeGame(i, titleId: String(format: "0400%012X", i + 1))
        }
        let focusedGame = games[7]

        let benchClient = DelayedStoreHTTPClient()
        benchClient.delayNanoseconds = delayNs
        benchClient.responses["ncom_game_en_us/query"] = Data(#"{"hits":[]}"#.utf8)
        benchClient.responses["store_all_products_en_us/query"] = Data("""
        {"hits":[{"title":"Game","nsuid":"70010000096809",
          "platform":"Nintendo Switch 2","topLevelCategory":"Games",
          "url":"/us/store/products/game-switch-2/"}]}
        """.utf8)
        benchClient.responses["nintendo.com/us/store/products/game-switch-2"] = makeModernProductPageHTML(name: "Game")
        benchClient.responses["lang=it"] = Data(#"{"name":"Game","description":"Descrizione italiana.","screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/0400000000000001/screen/1"]}}"#.utf8)

        let app = AppViewModel()
        app.libraryGames = games
        app.currentFocusedGame = focusedGame
        let benchCache = root.appendingPathComponent("bench-cache")
        let benchService = NintendoStoreMetadataService(client: benchClient, cacheDirectory: benchCache)
        let model = StoreMetadataModel(app: app, storeMetadataService: benchService, screenshotFallback: fallbackStore)

        L10n.setContext(AppLocale(language: .italian, region: "IT"))
        let benchStart = CFAbsoluteTimeGetCurrent()
        model.refreshLocalizedMetadata()
        let allLoaded = await waitUntil(timeoutSeconds: 5.0) {
            model.storeMetadata.count == games.count && model.storeMetadataLoading.isEmpty
        }
        let benchElapsedMs = (CFAbsoluteTimeGetCurrent() - benchStart) * 1000.0
        let benchMetrics = benchClient.snapshotMetrics()

        require(allLoaded, "all 12 uncached games loaded in Italian via refreshLocalizedMetadata()")
        require(benchMetrics.maxGames == StoreMetadataModel.languageFetchConcurrency,
                "peak concurrent games equals languageFetchConcurrency (expected \(StoreMetadataModel.languageFetchConcurrency), got \(benchMetrics.maxGames))")
        require(benchMetrics.maxGames <= 4, "concurrent games never exceed 4 (got \(benchMetrics.maxGames))")
        let firstWave = Array(benchMetrics.order.prefix(StoreMetadataModel.languageFetchConcurrency))
        require(firstWave.contains(focusedGame.titleId ?? ""),
                "focused game (index 7 of 12) was prioritized in the first concurrent wave (expected \(focusedGame.titleId ?? "") in \(firstWave))")
        require(benchMetrics.requests == games.count * 4,
                "12 uncached modern non-English games sent 48 total HTTP requests (got \(benchMetrics.requests))")
        let baselineRequests = games.count * 6
        let baselineEstimatedMs = Double(baselineRequests) * rttMs
        require(benchElapsedMs < baselineEstimatedMs * 0.4,
                String(format: "12-game concurrent refresh (%.1f ms) is far faster than serial 6-hop baseline (~%.0f ms)", benchElapsedMs, baselineEstimatedMs))
        print(String(
            format: "BENCHMARK (StoreMetadataModel 12-game uncached non-English refresh, %.0fms RTT): baseline serial = %d requests / ~%.0f ms | post-fix (C=%d) = %d requests / %.1f ms (peak concurrent games = %d)",
            rttMs, baselineRequests, baselineEstimatedMs, StoreMetadataModel.languageFetchConcurrency, benchMetrics.requests, benchElapsedMs, benchMetrics.maxGames
        ))

        // 2. Skip games already present in storeMetadataLoading
        let skipClient = DelayedStoreHTTPClient()
        skipClient.delayNanoseconds = 40_000_000
        skipClient.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"Game 0","nsuid":"1","platform":"Nintendo Switch",
          "description":"English description.","url":"/games/detail/game-0-switch/"}]}
        """.utf8)
        skipClient.responses["lang=it"] = Data(#"{"name":"Game 0","description":"Descrizione italiana.","screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/01000000000000AA/screen/1"]}}"#.utf8)
        let skipApp = AppViewModel()
        let skipGame = makeGame(0, titleId: "01000000000000AA")
        skipApp.libraryGames = [skipGame]
        let skipService = NintendoStoreMetadataService(client: skipClient, cacheDirectory: root.appendingPathComponent("skip-cache"))
        let skipModel = StoreMetadataModel(app: skipApp, storeMetadataService: skipService, screenshotFallback: fallbackStore)
        skipModel.loadStoreMetadata(for: skipGame)
        let startedLoading = await waitUntil(timeoutSeconds: 1.0) { skipModel.storeMetadataLoading.contains(skipGame.id) }
        // Call loadStoreMetadata again while in flight; storeMetadataLoading must prevent duplicate requests.
        skipModel.loadStoreMetadata(for: skipGame)
        let skipFinished = await waitUntil(timeoutSeconds: 2.0) {
            skipModel.storeMetadata[skipGame.id]?.description == "Descrizione italiana." && skipModel.storeMetadataLoading.isEmpty
        }
        let skipMetrics = skipClient.snapshotMetrics()
        require(startedLoading && skipFinished, "in-flight loadStoreMetadata completed cleanly")
        require(skipMetrics.order.count == 1, "game already in storeMetadataLoading was not fetched twice (TitleDB calls = \(skipMetrics.order.count))")

        // 3. Circuit breaker: stops dispatching after 3 consecutive outages (languageFetchFailureLimit = 3)
        let outageClient = DelayedStoreHTTPClient()
        outageClient.delayNanoseconds = 25_000_000
        outageClient.failAll = true
        let outageGames = (0..<12).map { i in
            makeGame(i, titleId: String(format: "0100%012X", 2000 + i))
        }
        let outageApp = AppViewModel()
        outageApp.libraryGames = outageGames
        let outageService = NintendoStoreMetadataService(client: outageClient, cacheDirectory: root.appendingPathComponent("outage-cache"))
        let outageModel = StoreMetadataModel(app: outageApp, storeMetadataService: outageService, screenshotFallback: fallbackStore)

        outageModel.refreshLocalizedMetadata()
        let outageSettled = await waitUntil(timeoutSeconds: 3.0) {
            !outageModel.storeMetadataErrors.isEmpty && outageModel.storeMetadataLoading.isEmpty
        }
        // Give any straggling dispatch a moment to confirm no further games are dispatched.
        try? await Task.sleep(nanoseconds: 150_000_000)
        let outageMetrics = outageClient.snapshotMetrics()
        let attemptedTitleIDs = Set(outageMetrics.order)
        let maxExpectedAttempts = StoreMetadataModel.languageFetchConcurrency + StoreMetadataModel.languageFetchFailureLimit - 1
        require(outageSettled, "outage pass settled cleanly")
        require(attemptedTitleIDs.count >= StoreMetadataModel.languageFetchFailureLimit
                && attemptedTitleIDs.count <= maxExpectedAttempts
                && attemptedTitleIDs.count < outageGames.count,
                "circuit breaker stopped dispatching after 3 consecutive outages (attempted \(attemptedTitleIDs.count) of \(outageGames.count) games)")

        // 4. Generation guard: changing metadataLocaleGeneration mid-flight discards stale locale results
        let genClient = DelayedStoreHTTPClient()
        genClient.perLanguageDelay["lang=de"] = 140_000_000
        genClient.perLanguageDelay["lang=it"] = 15_000_000
        genClient.delayNanoseconds = 15_000_000
        genClient.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"Gen Game","nsuid":"1","platform":"Nintendo Switch",
          "description":"English description.","url":"/games/detail/gen-game-switch/"}]}
        """.utf8)
        genClient.responses["lang=de"] = Data(#"{"name":"Gen Game","description":"Deutsche Beschreibung.","screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/0100000000000001/screen/1"]}}"#.utf8)
        genClient.responses["lang=it"] = Data(#"{"name":"Gen Game","description":"Descrizione italiana fresca.","screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/0100000000000001/screen/1"]}}"#.utf8)

        let genGames = (0..<8).map { i in
            makeGame(i, titleId: String(format: "0100%012X", 3000 + i))
        }
        let genApp = AppViewModel()
        genApp.libraryGames = genGames
        let genService = NintendoStoreMetadataService(client: genClient, cacheDirectory: root.appendingPathComponent("gen-cache"))
        let genModel = StoreMetadataModel(app: genApp, storeMetadataService: genService, screenshotFallback: fallbackStore)

        // Start German refresh (slow)
        L10n.setContext(AppLocale(language: .german, region: "DE"))
        genModel.refreshLocalizedMetadata()
        let germanInFlight = await waitUntil(timeoutSeconds: 1.0) { !genModel.storeMetadataLoading.isEmpty }

        // Switch to Italian while German fetches are still in flight
        L10n.setContext(AppLocale(language: .italian, region: "IT"))
        genModel.refreshLocalizedMetadata()

        let italianSettled = await waitUntil(timeoutSeconds: 3.0) {
            genModel.storeMetadata.count == genGames.count
                && genGames.allSatisfy { genModel.storeMetadata[$0.id]?.descriptionLanguage == "it" }
                && genModel.storeMetadataLoading.isEmpty
        }
        // Wait past the slow German delay to confirm stale German results never overwrite Italian
        try? await Task.sleep(nanoseconds: 220_000_000)
        let stillAllItalian = genGames.allSatisfy {
            genModel.storeMetadata[$0.id]?.descriptionLanguage == "it"
                && genModel.storeMetadata[$0.id]?.description == "Descrizione italiana fresca."
        }
        require(germanInFlight && italianSettled && stillAllItalian,
                "changing metadataLocaleGeneration mid-flight discards stale German results and keeps Italian metadata")

        // 5. App-level delayed-provider interleaving: same-generation language fetch starts while
        // refreshLocalizedMetadata() disk preload is still in flight; disk-preload completion must
        // keep ongoing same-generation work cleanly without cancellation errors or dropped games.
        let interleaveCache = root.appendingPathComponent("interleave-cache")
        let interleaveLocalized = interleaveCache.appendingPathComponent("localized")
        let delayFM = DelayingFileManager()
        try delayFM.createDirectory(at: interleaveLocalized.appendingPathComponent("de_DE"), withIntermediateDirectories: true)

        let interleaveGames = (0..<6).map { i in
            makeGame(i, titleId: String(format: "0100%012X", 4000 + i))
        }
        let inFlightGame = interleaveGames[0]
        let cachedEnglish = makeCachedMetadata(
            titleId: inFlightGame.titleId!,
            name: inFlightGame.name,
            description: "English cached description.",
            localeKey: "en_US",
            descriptionLanguage: "en",
            fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600)
        )
        try JSONEncoder().encode(cachedEnglish).write(
            to: interleaveCache.appendingPathComponent("\(inFlightGame.titleId!).json")
        )

        let interleaveClient = DelayedStoreHTTPClient()
        interleaveClient.delayNanoseconds = 200_000_000 // 200ms delayed provider
        interleaveClient.responses["ncom_game_en_us/query"] = Data("""
        {"hits":[{"title":"Game","nsuid":"1","platform":"Nintendo Switch",
          "description":"English description.","url":"/games/detail/game-switch/"}]}
        """.utf8)
        interleaveClient.responses["lang=it"] = Data(#"{"name":"Game","description":"Descrizione italiana interleaving.","screens":{"count":1,"screenshots":["https://api.nlib.cc/nx/0100000000000FA0/screen/1"]}}"#.utf8)

        let interleaveApp = AppViewModel()
        interleaveApp.libraryGames = interleaveGames
        let interleaveService = NintendoStoreMetadataService(
            client: interleaveClient,
            cacheDirectory: interleaveCache,
            fileManager: delayFM
        )
        let interleaveModel = StoreMetadataModel(
            app: interleaveApp,
            storeMetadataService: interleaveService,
            screenshotFallback: fallbackStore
        )

        // Slow down localized/ directory scans so refreshLocalizedMetadata()'s disk preload stays
        // in flight (~125ms across 5 uncached games) while a same-generation language fetch starts.
        delayFM.delayMicroseconds = 25_000
        L10n.setContext(AppLocale(language: .italian, region: "IT"))
        interleaveModel.refreshLocalizedMetadata()
        try? await Task.sleep(nanoseconds: 15_000_000)

        // Trigger same-generation preloadCachedStoreMetadata() for the cached English game while
        // refreshLocalizedMetadata() disk preload is still scanning the other 5 uncached games.
        interleaveApp.libraryGames = [inFlightGame]
        interleaveModel.preloadCachedStoreMetadata()
        interleaveApp.libraryGames = interleaveGames

        let startedWhilePreloadInFlight = await waitUntil(timeoutSeconds: 1.0) {
            interleaveModel.storeMetadataLoading.contains(inFlightGame.id)
        }
        let enumsWhenStarted = delayFM.snapshotLocalizedEnumerationCount()

        // Let disk preload finish while inFlightGame is still awaiting the 200ms delayed provider,
        // then verify every game resolves in Italian with zero cancellation errors.
        let interleaveSettled = await waitUntil(timeoutSeconds: 5.0) {
            interleaveModel.storeMetadata.count == interleaveGames.count
                && interleaveGames.allSatisfy {
                    interleaveModel.storeMetadata[$0.id]?.descriptionLanguage == "it"
                        && interleaveModel.storeMetadata[$0.id]?.description == "Descrizione italiana interleaving."
                }
                && interleaveModel.storeMetadataLoading.isEmpty
        }
        let interleaveMetrics = interleaveClient.snapshotMetrics()
        let inFlightTitleDBCalls = interleaveMetrics.order.filter { $0 == inFlightGame.titleId }.count

        require(startedWhilePreloadInFlight && enumsWhenStarted < interleaveGames.count - 1,
                "same-generation language fetch entered storeMetadataLoading while refreshLocalizedMetadata() disk preload was still in flight (enums=\(enumsWhenStarted))")
        require(interleaveSettled,
                "all 6 games (including the in-flight game) settled in Italian after disk-preload completion")
        require(interleaveModel.storeMetadataErrors.isEmpty,
                "same-generation disk-preload completion recorded 0 visible errors (got \(interleaveModel.storeMetadataErrors))")
        require(inFlightTitleDBCalls == 1,
                "in-flight game was fetched exactly once without cancellation or duplicate dispatch (calls=\(inFlightTitleDBCalls))")

        exit(failures == 0 ? 0 : 1)
    }
}
''')

        executable = scratch / 'check'
        subprocess.run(
            [
                'xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN),
                str(host),
                str(scratch / 'StoreMetadataModel.swift'),
                str(BIN / 'NXLibraryCore.o'),
                str(BIN / 'ArcanePorting.o'),
                '-o', str(executable),
            ],
            check=True,
        )
        result = subprocess.run(
            [str(executable), str(scratch)],
            env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)),
            check=False,
        )
        raise SystemExit(result.returncode)


if __name__ == '__main__':
    main()
