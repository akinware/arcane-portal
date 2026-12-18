#!/usr/bin/env python3
"""Check off-thread batched metadata preload, miss memoization, and locale cancellation.

Compiles the real StoreMetadataModel against NXLibraryCore and ArcanePorting with isolated
temporary directories and a counting FileManager (no windows, network, or player data).
Also runs a 200-game fixture benchmark (100 cached + 100 uncached across 3 localized folders)
recording baseline synchronous vs post-fix main-thread latency, objectWillChange count, and
localized directory-enumeration count.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def check_static_invariants():
    src = (ROOT / 'Sources/NXLibrary/ViewModels/StoreMetadataModel.swift').read_text()

    preload_start = src.index('func preloadCachedStoreMetadata()')
    preload_end = src.index('private func cancelMetadataPreload()', preload_start)
    preload_body = src[preload_start:preload_end]
    assert 'Task.detached(priority: .userInitiated)' in preload_body, (
        'preloadCachedStoreMetadata() must offload disk reads in Task.detached(priority: .userInitiated)'
    )
    assert 'setStoreMetadata(' not in preload_body, (
        'preloadCachedStoreMetadata() must batch writes instead of calling setStoreMetadata per game'
    )
    assert 'fallback.filled(' in preload_body, (
        'preloadCachedStoreMetadata() must call screenshotFallback.filled off-thread'
    )

    refresh_start = src.index('func refreshLocalizedMetadata()')
    refresh_end = src.index('private var languageFetchQueue', refresh_start)
    refresh_body = src[refresh_start:refresh_end]
    assert 'Task.detached(priority: .userInitiated)' in refresh_body, (
        'refreshLocalizedMetadata() must offload disk reads in Task.detached(priority: .userInitiated)'
    )
    assert 'setStoreMetadata(' not in refresh_body, (
        'refreshLocalizedMetadata() must batch writes instead of calling setStoreMetadata per game'
    )
    assert 'fallback.filled(' in refresh_body, (
        'refreshLocalizedMetadata() must call screenshotFallback.filled off-thread'
    )


def main():
    check_static_invariants()
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='arcane-store-metadata-preload-') as temporary:
        scratch = Path(temporary)

        # Compile the real StoreMetadataModel with isolated MetadataPicks and WikipediaDescriptionService.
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

final class CountingFileManager: FileManager, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var localizedEnumerationCount = 0
    private(set) var mainThreadEnumerationCount = 0
    private(set) var backgroundThreadEnumerationCount = 0
    var delayMicroseconds: useconds_t = 0

    func resetCounts() {
        lock.lock()
        localizedEnumerationCount = 0
        mainThreadEnumerationCount = 0
        backgroundThreadEnumerationCount = 0
        lock.unlock()
    }

    override func contentsOfDirectory(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = []
    ) throws -> [URL] {
        let delay: useconds_t
        if url.lastPathComponent == "localized" {
            let isMain = Thread.isMainThread
            lock.lock()
            localizedEnumerationCount += 1
            if isMain { mainThreadEnumerationCount += 1 }
            else { backgroundThreadEnumerationCount += 1 }
            delay = delayMicroseconds
            lock.unlock()
            if delay > 0 { usleep(delay) }
        }
        return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
    }
}

final class FakeStoreHTTPClient: NintendoStoreHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    var responses: [String: Data] = [:]
    private(set) var requested: [String] = []

    func snapshotRequested() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    func resetRequested() {
        lock.lock()
        requested.removeAll()
        lock.unlock()
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url?.absoluteString ?? ""
        lock.lock()
        requested.append(url)
        let payload = responses.first(where: { url.contains($0.key) })?.value
        lock.unlock()
        guard let payload else { throw URLError(.badServerResponse) }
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

func makeMetadata(titleId: String, name: String, description: String, localeKey: String = "en_US",
                  descriptionLanguage: String = "en", screenshots: [URL] = [], fetchedAt: Date = Date()) -> NintendoStoreMetadata {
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
        screenshotURLs: screenshots
    )
    meta.localeKey = localeKey
    meta.descriptionLanguage = descriptionLanguage
    return meta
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
        let cacheDir = root.appendingPathComponent("metadata")
        let fallbackDir = root.appendingPathComponent("launchbox-screenshots")
        let localizedDir = cacheDir.appendingPathComponent("localized")
        let fm = CountingFileManager()
        for folder in ["it_IT", "de_DE", "es_ES"] {
            try fm.createDirectory(at: localizedDir.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: fallbackDir, withIntermediateDirectories: true)

        // Build 200-game fixture: 100 cached (en_US) + 100 uncached
        var cachedGames: [PortedGame] = []
        var uncachedGames: [PortedGame] = []
        let fallbackStore = ScreenshotFallbackStore(directory: fallbackDir)
        let fallbackShot = URL(string: "https://images.launchbox-app.com/fixture-shot.png")!

        for i in 0..<100 {
            let tid = String(format: "0100%012X", i + 1)
            let g = makeGame(i, titleId: tid)
            cachedGames.append(g)
            let enMeta = makeMetadata(
                titleId: tid, name: "Cached \(i)", description: "English description \(i).",
                localeKey: "en_US", descriptionLanguage: "en"
            )
            try JSONEncoder().encode(enMeta).write(to: cacheDir.appendingPathComponent("\(tid).json"))
            if i == 0 {
                // Add a LaunchBox screenshot fallback and a personal MetadataPick for game 0
                try fallbackStore.save(.init(urls: [fallbackShot], fetchedAt: Date()), for: tid)
                Fixture.metadataPicks.set("Custom picked description", titleID: tid, field: .description)
            }
        }
        for i in 0..<100 {
            let tid = String(format: "0100%012X", 1000 + i)
            uncachedGames.append(makeGame(1000 + i, titleId: tid))
        }

        let allGames = cachedGames + uncachedGames
        L10n.setContext(AppLocale(language: .english, region: "US"))

        // --- Baseline measurement (simulating pre-fix synchronous loop & double scan) ---
        let baselineFM = CountingFileManager()
        let baselineService = NintendoStoreMetadataService(client: FakeStoreHTTPClient(), cacheDirectory: cacheDir, fileManager: baselineFM)
        let baselineLocale = L10n.context
        let baselineStart = CFAbsoluteTimeGetCurrent()
        var baselinePublished = 0
        var baselineDict: [UUID: NintendoStoreMetadata] = [:]
        for g in allGames {
            if let tid = g.titleId, let meta = baselineService.cachedForDisplay(for: tid, locale: baselineLocale) {
                let shown = Fixture.metadataPicks.applied(to: meta, titleID: tid)
                baselineDict[g.id] = fallbackStore.filled(shown)
                baselinePublished += 1
            }
        }
        let baselineMs = (CFAbsoluteTimeGetCurrent() - baselineStart) * 1000.0
        let baselineEnums = baselineFM.localizedEnumerationCount

        // --- Post-fix test & benchmark on real StoreMetadataModel ---
        let app = AppViewModel()
        app.libraryGames = allGames
        let httpClient = FakeStoreHTTPClient()
        let service = NintendoStoreMetadataService(client: httpClient, cacheDirectory: cacheDir, fileManager: fm)
        let model = StoreMetadataModel(app: app, storeMetadataService: service, screenshotFallback: fallbackStore)

        // Observe objectWillChange from 8 subscribers (matching the 8 observing SwiftUI views)
        var observerTotals = Array(repeating: 0, count: 8)
        var cancellables: [AnyCancellable] = []
        for idx in 0..<8 {
            model.objectWillChange.sink { _ in
                observerTotals[idx] += 1
            }.store(in: &cancellables)
        }

        fm.resetCounts()
        let dispatchStart = CFAbsoluteTimeGetCurrent()
        model.preloadCachedStoreMetadata()
        let dispatchMs = (CFAbsoluteTimeGetCurrent() - dispatchStart) * 1000.0

        // Immediately after returning on main thread: zero main-thread directory enumerations!
        require(fm.mainThreadEnumerationCount == 0, "preloadCachedStoreMetadata() performs 0 main-thread directory enumerations before returning")

        // Coalescing: calling preloadCachedStoreMetadata() again while in-flight for the same catalog does not duplicate work
        model.preloadCachedStoreMetadata()

        let finished = await waitUntil(timeoutSeconds: 5.0) {
            model.storeMetadata.count == 100
        }
        require(finished, "all 100 cached games populated in storeMetadata off-thread")
        let firstPassEnums = fm.localizedEnumerationCount
        require(fm.mainThreadEnumerationCount == 0, "0 directory enumerations occurred on the main thread during preload")
        require(fm.backgroundThreadEnumerationCount == 100, "directory enumerations occurred on a background thread (expected 100, got \(fm.backgroundThreadEnumerationCount))")
        require(firstPassEnums == 100, "single-pass cachedForDisplay enumerated localized once per miss (expected 100, got \(firstPassEnums))")

        // 100 cached games -> exactly 1 objectWillChange emission per observer (not 100!)
        require(observerTotals.allSatisfy { $0 == 1 }, "preloading 100 cached games emitted exactly 1 objectWillChange per observer (got \(observerTotals))")

        // Verify MetadataPicks overlay, LaunchBox fallback screenshots, and storeMetadataAsFetched preservation
        let game0 = cachedGames[0]
        require(model.storeMetadata[game0.id]?.description == "Custom picked description", "MetadataPicks overlay applied on @MainActor")
        require(model.storeMetadata[game0.id]?.screenshotURLs == [fallbackShot], "ScreenshotFallbackStore.filled applied off-thread")
        require(model.storeMetadata[game0.id]?.screenshotSource == ScreenshotFallbackStore.source, "ScreenshotFallbackStore source preserved")
        require(model.storeMetadataAsFetched(for: game0)?.description == "English description 0.", "storeMetadataAsFetched preserves original description")
        require(model.storeMetadataAsFetched(for: game0)?.screenshotURLs.isEmpty == true, "storeMetadataAsFetched preserves original screenshots")

        // Wait briefly for preload task completion bookkeeping to settle, then verify miss memoization
        try? await Task.sleep(nanoseconds: 50_000_000)
        fm.resetCounts()
        let beforeSecondWillChange = observerTotals[0]
        model.preloadCachedStoreMetadata()
        try? await Task.sleep(nanoseconds: 100_000_000)
        require(fm.localizedEnumerationCount == 0, "second preloadCachedStoreMetadata() performs 0 disk probes for 100 memoized misses")
        require(observerTotals[0] == beforeSecondWillChange, "second preloadCachedStoreMetadata() with only misses emits 0 objectWillChange")

        // Verify cross-language cached entry is displayed AND queued for language fetch
        let italianTitleID = "0100000000007777"
        let italianGame = makeGame(7777, titleId: italianTitleID)
        let itMeta = makeMetadata(
            titleId: italianTitleID, name: "Italian Only", description: "Descrizione italiana.",
            localeKey: "it_IT", descriptionLanguage: "it"
        )
        try JSONEncoder().encode(itMeta).write(to: localizedDir.appendingPathComponent("it_IT/\(italianTitleID).json"))
        let langApp = AppViewModel()
        langApp.libraryGames = [italianGame]
        let langHTTP = FakeStoreHTTPClient()
        let langService = NintendoStoreMetadataService(client: langHTTP, cacheDirectory: cacheDir, fileManager: fm)
        let langModel = StoreMetadataModel(app: langApp, storeMetadataService: langService, screenshotFallback: fallbackStore)
        langModel.preloadCachedStoreMetadata()
        let italianLoaded = await waitUntil(timeoutSeconds: 2.0) {
            langModel.storeMetadata[italianGame.id]?.descriptionLanguage == "it"
        }
        let langQueued = await waitUntil(timeoutSeconds: 2.0) {
            !langHTTP.snapshotRequested().isEmpty
        }
        require(italianLoaded, "cross-language cached entry displayed")
        require(langQueued, "non-matching language entry queued for language fetch")

        // Verify clearMetadataCache() clears miss records so subsequent preload probes disk again
        model.clearMetadataCache()
        require(model.storeMetadata.isEmpty, "clearMetadataCache() clears storeMetadata")
        fm.resetCounts()
        model.preloadCachedStoreMetadata()
        try? await Task.sleep(nanoseconds: 150_000_000)
        require(fm.localizedEnumerationCount > 0, "clearMetadataCache() clears miss memoization so preload probes disk again")

        // Verify fetchStoreMetadata(for:) success clears a game's miss record
        let targetMiss = uncachedGames[0]
        let missModel = StoreMetadataModel(app: app, storeMetadataService: service, screenshotFallback: fallbackStore)
        app.libraryGames = [targetMiss]
        fm.resetCounts()
        missModel.preloadCachedStoreMetadata()
        let firstMissDone = await waitUntil(timeoutSeconds: 2.0) { fm.localizedEnumerationCount == 1 }
        require(firstMissDone, "initial preload probed uncached game once")
        try? await Task.sleep(nanoseconds: 50_000_000)

        // Confirm memoized miss skips disk probe
        fm.resetCounts()
        missModel.preloadCachedStoreMetadata()
        try? await Task.sleep(nanoseconds: 80_000_000)
        require(fm.localizedEnumerationCount == 0, "memoized miss skipped on repeated preload")

        // Now succeed in fetchStoreMetadata(for:)
        httpClient.responses["ncom_game_en_us/query"] = Data(
            #"{"hits":[{"title":"Game 1000","nsuid":"1","platform":"Nintendo Switch","description":"Fetched description.","url":"/games/detail/game-1000-switch/"}]}"#.utf8
        )
        missModel.loadStoreMetadata(for: targetMiss)
        let fetched = await waitUntil(timeoutSeconds: 2.0) {
            missModel.storeMetadata[targetMiss.id]?.description == "Fetched description."
        }
        require(fetched, "fetchStoreMetadata(for:) populated previously missed game")

        // Verify language change during an in-flight preload discards stale results
        let raceCache = root.appendingPathComponent("race-metadata")
        let raceLocalized = raceCache.appendingPathComponent("localized")
        try fm.createDirectory(at: raceLocalized.appendingPathComponent("it_IT"), withIntermediateDirectories: true)
        try fm.createDirectory(at: raceLocalized.appendingPathComponent("de_DE"), withIntermediateDirectories: true)

        var raceGames: [PortedGame] = []
        for i in 0..<25 {
            let tid = String(format: "0100%012X", 5000 + i)
            raceGames.append(makeGame(5000 + i, titleId: tid))
            let deMeta = makeMetadata(
                titleId: tid, name: "Race \(i)", description: "Deutsch \(i)",
                localeKey: "de_DE", descriptionLanguage: "de"
            )
            try JSONEncoder().encode(deMeta).write(to: raceLocalized.appendingPathComponent("de_DE/\(tid).json"))
        }
        let raceApp = AppViewModel()
        raceApp.libraryGames = raceGames
        let slowFM = CountingFileManager()
        slowFM.delayMicroseconds = 4_000 // 4ms per localized scan -> ~100ms preload window
        let raceService = NintendoStoreMetadataService(client: FakeStoreHTTPClient(), cacheDirectory: raceCache, fileManager: slowFM)
        let raceModel = StoreMetadataModel(app: raceApp, storeMetadataService: raceService, screenshotFallback: fallbackStore)

        // Start preload in English (will scan localized/ for every game because en_US is missing)
        L10n.setContext(AppLocale(language: .english, region: "US"))
        raceModel.preloadCachedStoreMetadata()

        // Immediately switch app language to Italian and call refreshLocalizedMetadata() while preload is in flight
        try? await Task.sleep(nanoseconds: 10_000_000)
        // Write Italian cache right before language refresh so refresh loads Italian while old preload was scanning for English/German
        let italianShot = URL(string: "https://api.nlib.cc/nx/fixture-shot.png")!
        for i in 0..<25 {
            let tid = String(format: "0100%012X", 5000 + i)
            let itMeta = makeMetadata(
                titleId: tid, name: "Race \(i)", description: "Italiano \(i)",
                localeKey: "it_IT", descriptionLanguage: "it",
                screenshots: [italianShot]
            )
            try JSONEncoder().encode(itMeta).write(to: raceLocalized.appendingPathComponent("it_IT/\(tid).json"))
        }
        slowFM.delayMicroseconds = 0
        L10n.setContext(AppLocale(language: .italian, region: "IT"))
        var raceStoreMetadataWrites = 0
        var raceWillChangeCount = 0
        let raceStoreSub = raceModel.$storeMetadata.dropFirst().sink { _ in raceStoreMetadataWrites += 1 }
        let raceWillChangeSub = raceModel.objectWillChange.sink { _ in raceWillChangeCount += 1 }
        raceModel.refreshLocalizedMetadata()
        let raceSettled = await waitUntil(timeoutSeconds: 3.0) {
            raceModel.storeMetadata.count == 25
        }
        // Wait extra time to confirm the canceled English preload never overwrites Italian metadata
        try? await Task.sleep(nanoseconds: 200_000_000)
        let allItalian = raceGames.allSatisfy { raceModel.storeMetadata[$0.id]?.descriptionLanguage == "it" }
        require(raceSettled && allItalian, "language change during in-flight preload discards stale results and keeps Italian metadata")
        require(raceStoreMetadataWrites == 1, "refreshLocalizedMetadata() batches storeMetadata updates into a single assignment (writes = \(raceStoreMetadataWrites))")
        require(raceWillChangeCount == 1, "refreshLocalizedMetadata() emits a single objectWillChange for the batch when caches are fresh (objectWillChange count = \(raceWillChangeCount))")
        _ = (raceStoreSub, raceWillChangeSub)

        print(String(
            format: "BENCHMARK: 200-game fixture (100 cached + 100 uncached, 3 localized folders) | baseline sync main-thread = %.2f ms (objectWillChange = %d, localized enums = %d) | post-fix dispatch main-thread = %.3f ms (objectWillChange = %d, first-pass enums = %d, second-pass enums = 0)",
            baselineMs, baselinePublished, baselineEnums, dispatchMs, observerTotals[0], firstPassEnums
        ))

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
