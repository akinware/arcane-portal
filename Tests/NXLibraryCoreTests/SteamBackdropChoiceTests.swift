import XCTest
import AppKit
import os
@testable import NXLibraryCore

final class SteamBackdropChoiceTests: XCTestCase {
    private let shot = URL(string: "https://shared.akamai.steamstatic.com/shot.jpg")!
    private let hero = URL(string: "https://shared.akamai.steamstatic.com/library_hero.jpg")!

    func testScreenShapedArtOnly() {
        XCTAssertTrue(SteamBackdropChoice.suits(width: 1920, height: 1080))
        XCTAssertTrue(SteamBackdropChoice.suits(width: 1920, height: 1200))
        XCTAssertFalse(SteamBackdropChoice.suits(width: 3840, height: 1240), "Steam's library hero is a banner")
        XCTAssertFalse(SteamBackdropChoice.suits(width: 1024, height: 576), "too small for a full screen")
        XCTAssertFalse(SteamBackdropChoice.suits(width: 600, height: 900))
    }

    func testCleanStoreHeroesComeFirstThenTheExactScreenshotThenTheBanner() {
        let art = [
            ArtworkCandidate(slot: .background, source: "Xbox Store · titled", url: URL(string: "https://x/titled")!),
            ArtworkCandidate(slot: .background, source: "TheGamesDB fan art", url: URL(string: "https://t/fan")!),
            ArtworkCandidate(slot: .cover, source: "GOG", url: URL(string: "https://g/cover")!),
            ArtworkCandidate(slot: .background, source: "GOG", url: URL(string: "https://g/galaxy")!),
            ArtworkCandidate(slot: .background, source: "GOG", url: URL(string: "https://g/wide-cover")!),
            ArtworkCandidate(slot: .background, source: "Xbox Store", url: URL(string: "https://x/hero")!)
        ]
        let order = SteamBackdropChoice.ordered(storeArt: art, screenshots: [shot, URL(string: "https://s/2")!], libraryHero: hero)
        XCTAssertEqual(order.map(\.absoluteString), ["https://x/hero", "https://g/galaxy", "https://t/fan", shot.absoluteString, hero.absoluteString])
        XCTAssertEqual(SteamBackdropChoice.ordered(storeArt: [], screenshots: [], libraryHero: hero), [hero])
    }

    func testLaunchBoxComputerFanartComesAfterTheStoresAndBeforeScreenshots() {
        let fanart = { (name: String, w: Int?, h: Int?) in
            ArtworkCandidate(slot: .background, source: "LaunchBox · Fanart - Background", url: URL(string: "https://l/\(name)-preview")!,
                             full: URL(string: "https://l/\(name)"), width: w, height: h)
        }
        let art = [
            ArtworkCandidate(slot: .background, source: "LaunchBox · Screenshot - Gameplay", url: URL(string: "https://l/play")!,
                             full: URL(string: "https://l/play-full"), width: 1920, height: 1080),
            fanart("banner", 3840, 1240),
            fanart("small", 1024, 576),
            fanart("wide", 2560, 1440),
            ArtworkCandidate(slot: .background, source: "GOG", url: URL(string: "https://g/galaxy")!)
        ]
        let order = SteamBackdropChoice.ordered(storeArt: art, screenshots: [shot], libraryHero: hero)
        // The full file, not its preview; only a screen-shaped one; gameplay shots are not fan art.
        XCTAssertEqual(order.map(\.absoluteString), ["https://g/galaxy", "https://l/wide", shot.absoluteString, hero.absoluteString])
        let unsized = SteamBackdropChoice.ordered(storeArt: [fanart("unknown", nil, nil)], screenshots: [], libraryHero: nil)
        XCTAssertEqual(unsized.map(\.absoluteString), ["https://l/unknown"], "a size the page does not state is checked when chosen")
    }

    func testChoosesTheFirstScreenShapedImageAndFallsBackToTheBanner() async throws {
        let banner = try XCTUnwrap(Self.png(width: 1500, height: 484))
        let wide = try XCTUnwrap(Self.png(width: 1600, height: 900))
        var asked: [URL] = []
        let chosen = await SteamBackdropChoice.choose([URL(string: "https://x/missing")!, hero, shot], fallback: hero) { url in
            asked.append(url)
            return url == hero ? banner : url == self.shot ? wide : nil
        }
        XCTAssertEqual(chosen, shot)
        XCTAssertEqual(asked.count, 3)
        let fallback = await SteamBackdropChoice.choose([shot, hero], fallback: hero) { _ in banner }
        XCTAssertEqual(fallback, hero)
    }

    func testWithoutAScreenShapedImageOrBannerTheFirstImageThatLoadsIsShown() async throws {
        let small = try XCTUnwrap(Self.png(width: 1024, height: 576))
        let missing = URL(string: "https://x/missing")!
        let chosen = await SteamBackdropChoice.choose([missing, shot], fallback: nil) { $0 == self.shot ? small : nil }
        XCTAssertEqual(chosen, shot, "never the last URL just for being last: one that loads")
        let none = await SteamBackdropChoice.choose([missing], fallback: nil) { _ in nil }
        XCTAssertNil(none)
    }

    func testSelectPreservesStrictPriorityWhenLowerPriorityFinishesFaster() async throws {
        let first = URL(string: "https://cdn.example.com/first.png")!
        let second = URL(string: "https://cdn.example.com/second.png")!
        let third = URL(string: "https://cdn.example.com/third.png")!
        let firstImage = try XCTUnwrap(Self.png(width: 1920, height: 1080))
        let secondImage = try XCTUnwrap(Self.png(width: 1600, height: 900))

        let selection = await SteamBackdropChoice.select([first, second, third], fallback: hero) { url in
            switch url {
            case first:
                try? await Task.sleep(nanoseconds: 120_000_000)
                return firstImage
            case second:
                try? await Task.sleep(nanoseconds: 10_000_000)
                return secondImage
            default:
                return nil
            }
        }

        XCTAssertEqual(selection, SteamBackdropChoice.Selection(url: first, data: firstImage))
    }

    func testSelectCancelsInFlightProbesWhenEarlierWinnerConfirms() async throws {
        let winner = URL(string: "https://cdn.example.com/0-winner.png")!
        let slow1 = URL(string: "https://cdn.example.com/1-slow.png")!
        let slow2 = URL(string: "https://cdn.example.com/2-slow.png")!
        let never1 = URL(string: "https://cdn.example.com/3-never.png")!
        let never2 = URL(string: "https://cdn.example.com/4-never.png")!
        let wide = try XCTUnwrap(Self.png(width: 1600, height: 900))

        struct ProbeState: Sendable {
            var started: Set<URL> = []
            var cancelled: Set<URL> = []
        }
        let state = OSAllocatedUnfairLock(initialState: ProbeState())
        let clock = ContinuousClock()
        let start = clock.now

        let selection = await SteamBackdropChoice.select([winner, slow1, slow2, never1, never2], fallback: hero) { url in
            state.withLock { _ = $0.started.insert(url) }
            if url == winner {
                try? await Task.sleep(nanoseconds: 30_000_000)
                return wide
            }
            if Task.isCancelled {
                state.withLock { _ = $0.cancelled.insert(url) }
                return nil
            }
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return nil
            } catch {
                state.withLock { _ = $0.cancelled.insert(url) }
                return nil
            }
        }

        let elapsed = start.duration(to: clock.now)
        let snapshot = state.withLock { $0 }

        XCTAssertEqual(selection, SteamBackdropChoice.Selection(url: winner, data: wide))
        XCTAssertLessThan(elapsed, .seconds(2), "confirmed winner must cancel remaining slow probes promptly")
        XCTAssertFalse(snapshot.started.contains(never1), "candidates beyond the initial window should not start after index 0 wins")
        XCTAssertFalse(snapshot.started.contains(never2))
        let startedSlow = snapshot.started.intersection([slow1, slow2])
        XCTAssertFalse(startedSlow.isEmpty, "in-flight probes should start concurrently with the winner")
        XCTAssertTrue(snapshot.cancelled.isSuperset(of: startedSlow), "every started slower probe must be cancelled")
    }

    func testSelectBoundsConcurrencyToMaxLimit() async throws {
        let urls = (0..<6).map { URL(string: "https://cdn.example.com/candidate-\($0).png")! }
        let wide = try XCTUnwrap(Self.png(width: 1600, height: 900))

        struct ConcurrencyState: Sendable {
            var active = 0
            var peak = 0
        }
        let state = OSAllocatedUnfairLock(initialState: ConcurrencyState())

        let selection = await SteamBackdropChoice.select(urls, fallback: nil, maxConcurrency: 3) { url in
            state.withLock { s in
                s.active += 1
                if s.active > s.peak { s.peak = s.active }
            }
            defer {
                state.withLock { $0.active -= 1 }
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
            return url == urls.last ? wide : nil
        }

        let peak = state.withLock { $0.peak }
        XCTAssertEqual(selection, SteamBackdropChoice.Selection(url: urls[5], data: wide))
        XCTAssertLessThanOrEqual(peak, 3, "concurrent probes must stay within the configured bound")
        XCTAssertGreaterThanOrEqual(peak, 2, "probes should execute concurrently")
    }

    func testSelectPropagatesParentTaskCancellation() async throws {
        let urls = (0..<3).map { URL(string: "https://cdn.example.com/cancel-\($0).png")! }
        let heroURL = self.hero

        struct CancelState: Sendable {
            var started = 0
            var cancelled = 0
        }
        let state = OSAllocatedUnfairLock(initialState: CancelState())

        let task = Task {
            await SteamBackdropChoice.select(urls, fallback: heroURL) { _ in
                state.withLock { $0.started += 1 }
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    return nil
                } catch {
                    state.withLock { $0.cancelled += 1 }
                    return nil
                }
            }
        }

        try? await Task.sleep(nanoseconds: 40_000_000)
        task.cancel()
        let selection = await task.value
        let snapshot = state.withLock { $0 }

        XCTAssertNil(selection)
        XCTAssertGreaterThan(snapshot.started, 0)
        XCTAssertEqual(snapshot.cancelled, snapshot.started)
    }

    func testSingleCandidateHitDownloadsOnceAndPersistsViaArtworkStore() async throws {
        let wide = try XCTUnwrap(Self.png(width: 1600, height: 900))
        let client = StubArtworkClient(payloads: [shot: wide])
        let store = ArtworkStore(cacheDirectory: tempCacheDirectory(), client: client)

        let rawSelection = await SteamBackdropChoice.select([shot], fallback: hero) { url in
            await SteamBackdropChoice.download(url, client: client)
        }
        let selection = try XCTUnwrap(rawSelection)
        XCTAssertEqual(selection, SteamBackdropChoice.Selection(url: shot, data: wide))

        let saved = await SteamBackdropChoice.persist(selection, titleID: "steam-single-hit", in: store, kind: .hero)
        XCTAssertNotNil(saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(saved).path))
        XCTAssertEqual(client.calls, [shot], "winning candidate must be downloaded once and stored directly without re-fetching")
    }

    func testFallbackAndFirstLoadedReuseRetainedBytesAndFetchOnlyWhenAbsent() async throws {
        let banner = try XCTUnwrap(Self.png(width: 1500, height: 484))
        let small1 = try XCTUnwrap(Self.png(width: 1024, height: 576))
        let small2 = try XCTUnwrap(Self.png(width: 1100, height: 618))
        let missing = URL(string: "https://cdn.example.com/missing.png")!
        let second = URL(string: "https://cdn.example.com/second-small.png")!

        let heroURL = self.hero
        let shotURL = self.shot

        // 1. Probed fallback retains downloaded bytes and persists without calling ArtworkStore.fetch.
        let probedFallbackClient = StubArtworkClient(payloads: [heroURL: banner])
        let probedFallbackStore = ArtworkStore(cacheDirectory: tempCacheDirectory(), client: probedFallbackClient)
        let probedFallbackResult = await SteamBackdropChoice.select([shotURL, heroURL], fallback: heroURL) { url in
            url == heroURL ? banner : small1
        }
        let probedFallback = try XCTUnwrap(probedFallbackResult)
        XCTAssertEqual(probedFallback, SteamBackdropChoice.Selection(url: heroURL, data: banner))
        let probedURL = await SteamBackdropChoice.persist(probedFallback, titleID: "steam-probed-fallback", in: probedFallbackStore, kind: .hero)
        XCTAssertNotNil(probedURL)
        XCTAssertTrue(probedFallbackClient.calls.isEmpty, "probed fallback bytes should be written via ArtworkStore.store without fetching")

        // 2. Unprobed fallback returns nil data and falls back to ArtworkStore.fetch.
        let unprobedFallbackClient = StubArtworkClient(payloads: [heroURL: banner])
        let unprobedFallbackStore = ArtworkStore(cacheDirectory: tempCacheDirectory(), client: unprobedFallbackClient)
        let unprobedFallbackResult = await SteamBackdropChoice.select([missing], fallback: heroURL) { _ in nil }
        let unprobedFallback = try XCTUnwrap(unprobedFallbackResult)
        XCTAssertEqual(unprobedFallback, SteamBackdropChoice.Selection(url: heroURL, data: nil))
        let fetchedURL = await SteamBackdropChoice.persist(unprobedFallback, titleID: "steam-unprobed-fallback", in: unprobedFallbackStore, kind: .hero)
        XCTAssertNotNil(fetchedURL)
        XCTAssertEqual(unprobedFallbackClient.calls, [heroURL], "missing bytes must fall back to ArtworkStore.fetch")

        // 3. When fallback is nil, the lowest-index loaded candidate wins even if a later candidate finishes first.
        let firstLoadedClient = StubArtworkClient()
        let firstLoadedStore = ArtworkStore(cacheDirectory: tempCacheDirectory(), client: firstLoadedClient)
        let firstLoadedResult = await SteamBackdropChoice.select([missing, shotURL, second], fallback: nil) { url in
            if url == shotURL {
                try? await Task.sleep(nanoseconds: 60_000_000)
                return small1
            }
            if url == second {
                try? await Task.sleep(nanoseconds: 5_000_000)
                return small2
            }
            return nil
        }
        let firstLoaded = try XCTUnwrap(firstLoadedResult)
        XCTAssertEqual(firstLoaded, SteamBackdropChoice.Selection(url: shotURL, data: small1))
        let firstLoadedURL = await SteamBackdropChoice.persist(firstLoaded, titleID: "steam-first-loaded", in: firstLoadedStore, kind: .hero)
        XCTAssertNotNil(firstLoadedURL)
        XCTAssertTrue(firstLoadedClient.calls.isEmpty, "first-loaded fallback bytes should be stored directly without fetching")
    }

    func testParallelSelectAndStoreBenchmarkOutperformsSequentialBaseline() async throws {
        let urls = (0..<6).map { URL(string: "https://cdn.example.com/bench-\($0).png")! }
        let winner = urls[5]
        let wide = try XCTUnwrap(Self.png(width: 1600, height: 900))
        let delayNanoseconds: UInt64 = 60_000_000
        let clock = ContinuousClock()

        // Baseline: sequential SteamBackdropChoice.choose + ArtworkStore.fetch re-download.
        let baselineClient = StubArtworkClient(payloads: [winner: wide], delayNanoseconds: delayNanoseconds)
        let baselineStore = ArtworkStore(cacheDirectory: tempCacheDirectory(), client: baselineClient)
        let baselineStart = clock.now
        let baselineChosenResult = await SteamBackdropChoice.choose(urls, fallback: nil) { url in
            await SteamBackdropChoice.download(url, client: baselineClient)
        }
        let baselineChosen = try XCTUnwrap(baselineChosenResult)
        let baselineCached = await baselineStore.fetch(titleID: "bench-baseline", remoteURL: baselineChosen, kind: .hero)
        let baselineElapsed = baselineStart.duration(to: clock.now)

        // Optimized: bounded parallel SteamBackdropChoice.select + direct ArtworkStore.store via persist.
        let parallelClient = StubArtworkClient(payloads: [winner: wide], delayNanoseconds: delayNanoseconds)
        let parallelStore = ArtworkStore(cacheDirectory: tempCacheDirectory(), client: parallelClient)
        let parallelStart = clock.now
        let parallelSelectionResult = await SteamBackdropChoice.select(urls, fallback: nil) { url in
            await SteamBackdropChoice.download(url, client: parallelClient)
        }
        let parallelSelection = try XCTUnwrap(parallelSelectionResult)
        let parallelCached = await SteamBackdropChoice.persist(parallelSelection, titleID: "bench-parallel", in: parallelStore, kind: .hero)
        let parallelElapsed = parallelStart.duration(to: clock.now)

        XCTAssertEqual(baselineChosen, winner)
        XCTAssertEqual(parallelSelection.url, winner)
        XCTAssertNotNil(baselineCached)
        XCTAssertNotNil(parallelCached)
        XCTAssertEqual(baselineClient.calls.count, 7, "baseline runs 6 probes plus 1 redundant fetch")
        XCTAssertEqual(parallelClient.calls.count, 6, "parallel path eliminates the redundant winning fetch")
        XCTAssertEqual(parallelClient.calls.count, baselineClient.calls.count - 1)
        XCTAssertLessThan(parallelElapsed, baselineElapsed, "bounded parallel probing and direct store must beat sequential baseline")
    }

    private func tempCacheDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SteamBackdropChoice-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private final class StubArtworkClient: ArtworkHTTPClient, @unchecked Sendable {
        private struct State {
            var calls: [URL] = []
            var payloads: [URL: Data]
            var delayNanoseconds: UInt64
        }

        private let state: OSAllocatedUnfairLock<State>

        init(payloads: [URL: Data] = [:], delayNanoseconds: UInt64 = 0) {
            self.state = OSAllocatedUnfairLock(initialState: State(payloads: payloads, delayNanoseconds: delayNanoseconds))
        }

        var calls: [URL] {
            state.withLock { $0.calls }
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url else { throw URLError(.badURL) }
            let (payload, delay) = state.withLock { s -> (Data?, UInt64) in
                s.calls.append(url)
                return (s.payloads[url], s.delayNanoseconds)
            }
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            guard let payload else {
                return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            return (payload, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static func png(width: Int, height: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
