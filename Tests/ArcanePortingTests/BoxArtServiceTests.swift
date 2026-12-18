import AppKit
@testable import ArcanePorting
@testable import NXLibraryCore
import os
import XCTest

/// Serves fixed chunks and optional Content-Length without the network, for testing URLSessionArtworkClient.
private final class StubHTTPProtocol: URLProtocol {
    nonisolated(unsafe) static var chunks: [Data] = []
    nonisolated(unsafe) static var declaredLength: Int?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        var headers: [String: String] = [:]
        if let length = Self.declaredLength { headers["Content-Length"] = String(length) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in Self.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class BoxArtServiceTests: XCTestCase {
    /// Answers by URL; anything unknown is a 404.
    private final class RoutedClient: ArtworkHTTPClient {
        private struct State {
            var routes: [String: Data] = [:]
            var requested: [String] = []
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        var routes: [String: Data] {
            get { state.withLock { $0.routes } }
            set { state.withLock { $0.routes = newValue } }
        }
        var requested: [String] {
            get { state.withLock { $0.requested } }
            set { state.withLock { $0.requested = newValue } }
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!.absoluteString
            let body: Data? = state.withLock { s in
                s.requested.append(url)
                return s.routes[url]
            }
            return (body ?? Data(), HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200,
                                                    httpVersion: nil, headerFields: nil)!)
        }
    }

    /// Thread-safe routed client with configurable per-URL latency and concurrency/cancellation tracking.
    private final class DelayedRoutedClient: ArtworkHTTPClient {
        private struct State {
            var routes: [String: Data] = [:]
            var delays: [String: UInt64] = [:]
            var defaultDelay: UInt64 = 0
            var requested: [String] = []
            var cancelled: [String] = []
            var currentConcurrent = 0
            var maxConcurrent = 0
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        var routes: [String: Data] {
            get { state.withLock { $0.routes } }
            set { state.withLock { $0.routes = newValue } }
        }
        var delays: [String: UInt64] {
            get { state.withLock { $0.delays } }
            set { state.withLock { $0.delays = newValue } }
        }
        var defaultDelay: UInt64 {
            get { state.withLock { $0.defaultDelay } }
            set { state.withLock { $0.defaultDelay = newValue } }
        }
        var requested: [String] { state.withLock { $0.requested } }
        var cancelled: [String] { state.withLock { $0.cancelled } }
        var maxConcurrent: Int { state.withLock { $0.maxConcurrent } }

        func resetMetrics() {
            state.withLock { s in
                s.requested = []
                s.cancelled = []
                s.currentConcurrent = 0
                s.maxConcurrent = 0
            }
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!.absoluteString
            let (delay, body): (UInt64, Data?) = state.withLock { s in
                s.requested.append(url)
                s.currentConcurrent += 1
                if s.currentConcurrent > s.maxConcurrent { s.maxConcurrent = s.currentConcurrent }
                return (s.delays[url] ?? s.defaultDelay, s.routes[url])
            }
            defer {
                state.withLock { $0.currentConcurrent -= 1 }
            }
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch is CancellationError {
                    state.withLock { $0.cancelled.append(url) }
                    throw CancellationError()
                }
            }
            if Task.isCancelled {
                state.withLock { $0.cancelled.append(url) }
                throw CancellationError()
            }
            return (body ?? Data(), HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200,
                                                    httpVersion: nil, headerFields: nil)!)
        }
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BoxArt-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func jpeg(width: Int, height: Int, color: NSColor = .blue) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .jpeg, properties: [:])!
    }

    private let zelda = GameTDBEntry(id: "AAAAA", title: "The Legend of Zelda: Breath of the Wild", region: "ALL")
    private let totk = GameTDBEntry(id: "AAAAB", title: "The Legend of Zelda: Tears of the Kingdom", region: "ALL")

    private func service(_ client: ArtworkHTTPClient, now: @escaping () -> Date = Date.init,
                         unzip: @escaping (Data) throws -> Data = { $0 }) throws -> (BoxArtService, ArtworkStore, GameTDBStore) {
        let root = tempDir()
        let artwork = ArtworkStore(cacheDirectory: root.appendingPathComponent("artwork"), client: client)
        let index = GameTDBStore(directory: root.appendingPathComponent("metadata"))
        return (BoxArtService(artwork: artwork, index: index, client: client, unzip: unzip, now: now), artwork, index)
    }

    func testFindsCoverByNameAndWalksRegions() async throws {
        let client = RoutedClient()
        client.routes["https://art.gametdb.com/switch/coverHQ/EN/AAAAB.jpg"] = jpeg(width: 1166, height: 1888)
        let (boxArt, artwork, index) = try service(client)
        try index.save([zelda, totk])

        // The player's own name misses; the official name (second) finds it, US 404s, EN answers in the primary batch.
        let url = await boxArt.boxArt(titleID: "0100F2C0115B6000", names: ["TOTK", "The Legend of Zelda™: Tears of the Kingdom"])
        XCTAssertEqual(url, artwork.cachedURL(titleID: "0100F2C0115B6000", kind: .boxart))
        XCTAssertEqual(client.requested.count, 2)
        XCTAssertEqual(Set(client.requested), Set(["https://art.gametdb.com/switch/coverHQ/US/AAAAB.jpg",
                                                   "https://art.gametdb.com/switch/coverHQ/EN/AAAAB.jpg"]))
        let image = NSBitmapImageRep(data: try Data(contentsOf: try XCTUnwrap(url)))!
        XCTAssertEqual(image.pixelsHigh, 1400)

        client.requested = []
        _ = await boxArt.boxArt(titleID: "0100F2C0115B6000", names: ["TOTK"])
        XCTAssertEqual(client.requested, [], "a cached cover needs no network")
    }

    func testMissIsRememberedForAWeek() async throws {
        let client = RoutedClient()
        var now = Date()
        let (boxArt, _, index) = try service(client, now: { now })
        try index.save([zelda])

        let none = await boxArt.boxArt(titleID: "01007EF00011E000", names: ["The Legend of Zelda: Breath of the Wild"])
        XCTAssertNil(none)
        XCTAssertEqual(client.requested.count, GameTDB.coverRegions.count + 1, "every GameTDB region, then the TheGamesDB search")

        client.requested = []
        _ = await boxArt.boxArt(titleID: "01007EF00011E000", names: ["The Legend of Zelda: Breath of the Wild"])
        XCTAssertEqual(client.requested, [])

        now = now.addingTimeInterval(8 * 24 * 3600)
        _ = await boxArt.boxArt(titleID: "01007EF00011E000", names: ["The Legend of Zelda: Breath of the Wild"])
        XCTAssertEqual(client.requested.count, GameTDB.coverRegions.count + 1, "every GameTDB region, then the TheGamesDB search")
    }

    func testTheGamesDBCoverWhenGameTDBHasNone() async throws {
        let client = RoutedClient()
        let search = "https://thegamesdb.net/search.php?name=Donkey%20Kong%20Bananza&platform_id%5B%5D=5021"
        client.routes[search] = Data("""
        <a href="./game.php?id=132468"><div class="card"><img src="x"><div class="card-footer bg-secondary">
          <p>Donkey Kong Bananza</p><p class="text-muted">Nintendo Switch 2</p></div></div></a>
        """.utf8)
        client.routes[TheGamesDBArt.gameURL(id: 132468).absoluteString] = Data("""
        <h1>Donkey Kong Bananza</h1><p>Platform: <a href="/platform.php?id=5021">Nintendo Switch 2</a></p>
        <a href="https://cdn.thegamesdb.net/images/original/boxart/front/132468-1.jpg"></a>
        """.utf8)
        client.routes["https://cdn.thegamesdb.net/images/original/boxart/front/132468-1.jpg"] = jpeg(width: 500, height: 500)
        let (boxArt, artwork, index) = try service(client)
        try index.save([zelda])
        let oldKey = ["tgdb", "040074A01BF12000", GameTDB.normalize("Donkey Kong Bananza")].joined(separator: "|")
        try JSONEncoder().encode([oldKey: Date()]).write(to: index.directory.appendingPathComponent("boxart-misses.json"))

        let url = await boxArt.boxArt(titleID: "040074A01BF12000", names: ["Donkey Kong Bananza"])
        XCTAssertNotNil(url)
        XCTAssertEqual(url, artwork.cachedURL(titleID: "040074A01BF12000", kind: .boxart))
    }

    func testNewNameRetriesAfterMiss() async throws {
        let client = RoutedClient()
        client.routes["https://art.gametdb.com/switch/coverHQ/US/AAAAB.jpg"] = jpeg(width: 400, height: 640)
        let (boxArt, _, index) = try service(client)
        try index.save([zelda, totk])

        let none = await boxArt.boxArt(titleID: "0100F2C0115B6000", names: ["TOTK"])
        XCTAssertNil(none)
        // The official name arrives later (store metadata): the miss must not block it.
        let found = await boxArt.boxArt(titleID: "0100F2C0115B6000",
                                        names: ["TOTK", "The Legend of Zelda: Tears of the Kingdom"])
        XCTAssertNotNil(found)
    }

    func testPickerEntriesPutExactTitlesFirst() async throws {
        let client = RoutedClient()
        let (boxArt, _, index) = try service(client)
        let totkJP = GameTDBEntry(id: "AAAAC", title: "The Legend of Zelda: Tears of the Kingdom", region: "NTSC-J")
        let echoes = GameTDBEntry(id: "AAAAD", title: "The Legend of Zelda: Echoes of Wisdom", region: "ALL")
        try index.save([zelda, echoes, totkJP, totk])

        let entries = await boxArt.pickerEntries(names: ["TOTK", "The Legend of Zelda: Tears of the Kingdom"])
        XCTAssertEqual(Array(entries.prefix(2).map(\.id)), ["AAAAB", "AAAAC"], "every region of the exact title, widest first")
        XCTAssertLessThanOrEqual(entries.count, BoxArtService.pickerLimit)
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        let none = await boxArt.pickerEntries(names: ["Metroid Dread"])
        XCTAssertEqual(none, [])
    }

    func testNoIndexYetIsNotAMiss() async throws {
        let client = RoutedClient()
        let (boxArt, _, index) = try service(client)
        let none = await boxArt.boxArt(titleID: "01007EF00011E000", names: ["The Legend of Zelda: Breath of the Wild"])
        XCTAssertNil(none)
        try index.save([zelda])
        client.routes["https://art.gametdb.com/switch/coverHQ/US/AAAAA.jpg"] = jpeg(width: 400, height: 640)
        let found = await boxArt.boxArt(titleID: "01007EF00011E000", names: ["The Legend of Zelda: Breath of the Wild"])
        XCTAssertNotNil(found)
    }

    func testRefreshIndexDownloadsWhenStale() async throws {
        let client = RoutedClient()
        let xml = """
        <datafile><game name="x"><id>AAAAA</id><region>ALL</region>
        <locale lang="EN"><title>The Legend of Zelda: Breath of the Wild</title></locale></game></datafile>
        """
        client.routes[GameTDB.databaseURL.absoluteString] = Data(xml.utf8)
        let (boxArt, _, index) = try service(client)

        await boxArt.refreshIndexIfNeeded()
        XCTAssertEqual(index.load()?.map(\.id), ["AAAAA"])
        XCTAssertEqual(client.requested, [GameTDB.databaseURL.absoluteString])

        client.requested = []
        await boxArt.refreshIndexIfNeeded()
        XCTAssertEqual(client.requested, [], "a fresh index is not downloaded again")
    }

    private func switchTDBZip(xmlData: Data) throws -> Data {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let xmlURL = dir.appendingPathComponent("switchtdb.xml")
        try xmlData.write(to: xmlURL)
        let zipURL = dir.appendingPathComponent("switchtdb.zip")
        let result = try SystemCommandRunner().run(
            URL(fileURLWithPath: "/usr/bin/zip"),
            ["-q", "-9", zipURL.path, "switchtdb.xml"],
            environment: nil,
            currentDirectory: dir
        )
        XCTAssertEqual(result.status, 0, result.stderr)
        return try Data(contentsOf: zipURL)
    }

    func testUnzipDatabaseExtractsValidSwitchTDBXML() throws {
        let xml = """
        <datafile><game name="x"><id>AAAAA</id><region>ALL</region>
        <locale lang="EN"><title>The Legend of Zelda: Breath of the Wild</title></locale></game></datafile>
        """
        let expected = Data(xml.utf8)
        let zip = try switchTDBZip(xmlData: expected)
        let extracted = try BoxArtService.unzipDatabase(zip)
        XCTAssertEqual(extracted, expected)
        let exactCap = try BoxArtService.unzipDatabase(zip, maxBytes: expected.count)
        XCTAssertEqual(exactCap, expected)
        let entries = try GameTDB.parse(extracted)
        XCTAssertEqual(entries.map(\.id), ["AAAAA"])
    }

    func testUnzipDatabaseRejectsArchiveExceedingByteCap() throws {
        // 2 MiB of repetitive bytes compresses to a few KiB, simulating a zip bomb.
        let inflatedSize = 2 * 1024 * 1024
        let zip = try switchTDBZip(xmlData: Data(repeating: UInt8(ascii: "A"), count: inflatedSize))
        XCTAssertLessThan(zip.count, 16 * 1024, "archive should be highly compressed")

        let started = Date()
        XCTAssertThrowsError(try BoxArtService.unzipDatabase(zip, maxBytes: 128 * 1024)) { error in
            XCTAssertEqual(error as? GameTDB.Failure, .unreadable)
        }
        // Early pipe close + terminate + waitForExit must complete promptly without hanging.
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testRefreshIndexRejectsOversizedHTTPResponse() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHTTPProtocol.self]
        let session = URLSession(configuration: config)
        let client = URLSessionArtworkClient(session: session)
        addTeardownBlock {
            StubHTTPProtocol.chunks = []
            StubHTTPProtocol.declaredLength = nil
            session.invalidateAndCancel()
        }

        // Streamed chunks exceeding maxDownloadBytes (no Content-Length header).
        StubHTTPProtocol.declaredLength = nil
        StubHTTPProtocol.chunks = [Data(repeating: 1, count: 64), Data(repeating: 2, count: 64)]

        let root = tempDir()
        let artwork = ArtworkStore(cacheDirectory: root.appendingPathComponent("artwork"), client: client)
        let index = GameTDBStore(directory: root.appendingPathComponent("metadata"))
        let boxArt = BoxArtService(artwork: artwork, index: index, client: client,
                                   unzip: { $0 }, maxDownloadBytes: 100)

        let updated = await boxArt.refreshIndexIfNeeded()
        XCTAssertFalse(updated)
        XCTAssertNil(index.load())

        // Declared Content-Length exceeding maxDownloadBytes.
        StubHTTPProtocol.declaredLength = 101
        StubHTTPProtocol.chunks = [Data(repeating: 1, count: 10)]
        let updatedWithDeclaredLength = await boxArt.refreshIndexIfNeeded()
        XCTAssertFalse(updatedWithDeclaredLength)
        XCTAssertNil(index.load())
    }

    func testPrimaryBatchPrefersUSOverENAndCancelsLosingTask() async throws {
        let ms: UInt64 = 1_000_000
        let usURL = "https://art.gametdb.com/switch/coverHQ/US/AAAAA.jpg"
        let enURL = "https://art.gametdb.com/switch/coverHQ/EN/AAAAA.jpg"

        // Case 1: EN finishes faster than US, yet US still wins deterministically.
        do {
            let client = DelayedRoutedClient()
            client.routes[usURL] = jpeg(width: 100, height: 100, color: .red)
            client.routes[enURL] = jpeg(width: 100, height: 100, color: .blue)
            client.delays[usURL] = 80 * ms
            client.delays[enURL] = 10 * ms
            let (boxArt, _, index) = try service(client)
            try index.save([zelda])

            let fetchedURL = await boxArt.boxArt(titleID: "01007EF00011E000", names: [zelda.title])
            let url = try XCTUnwrap(fetchedURL)
            let data = try Data(contentsOf: url)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            let color = try XCTUnwrap(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.redComponent, 0.7, "US cover must win over EN even when EN finishes first")
            XCTAssertLessThan(color.blueComponent, 0.3)
            XCTAssertEqual(Set(client.requested), Set([usURL, enURL]), "primary batch must not probe later regions")
            XCTAssertLessThanOrEqual(client.maxConcurrent, BoxArtService.primaryBatchSize)
        }

        // Case 2: US finishes first and cancels the slower EN probe.
        do {
            let client = DelayedRoutedClient()
            client.routes[usURL] = jpeg(width: 100, height: 100, color: .red)
            client.routes[enURL] = jpeg(width: 100, height: 100, color: .blue)
            client.delays[usURL] = 40 * ms
            client.delays[enURL] = 500 * ms
            let (boxArt, _, index) = try service(client)
            try index.save([zelda])

            let started = Date()
            let fetchedURL = await boxArt.boxArt(titleID: "01007EF00011E000", names: [zelda.title])
            let elapsed = Date().timeIntervalSince(started)
            let url = try XCTUnwrap(fetchedURL)
            let data = try Data(contentsOf: url)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            let color = try XCTUnwrap(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.redComponent, 0.7)
            XCTAssertTrue(client.cancelled.contains(enURL) || !client.requested.contains(enURL),
                          "losing EN probe should be cancelled when US wins")
            XCTAssertLessThan(elapsed, 0.35, "should not wait for cancelled EN probe")
        }
    }

    func testSecondaryBatchPrefersHigherPriorityRegionAndCancelsRemaining() async throws {
        let ms: UInt64 = 1_000_000
        let frURL = "https://art.gametdb.com/switch/coverHQ/FR/AAAAA.jpg"
        let deURL = "https://art.gametdb.com/switch/coverHQ/DE/AAAAA.jpg"
        let itURL = "https://art.gametdb.com/switch/coverHQ/IT/AAAAA.jpg"
        let esURL = "https://art.gametdb.com/switch/coverHQ/ES/AAAAA.jpg"

        let client = DelayedRoutedClient()
        client.routes[deURL] = jpeg(width: 100, height: 100, color: .red)
        client.routes[itURL] = jpeg(width: 100, height: 100, color: .blue)
        client.delays[frURL] = 15 * ms
        client.delays[deURL] = 40 * ms
        client.delays[itURL] = 500 * ms
        client.delays[esURL] = 500 * ms
        let (boxArt, _, index) = try service(client)
        try index.save([zelda])

        let started = Date()
        let fetchedURL = await boxArt.boxArt(titleID: "01007EF00011E000", names: [zelda.title])
        let elapsed = Date().timeIntervalSince(started)
        let url = try XCTUnwrap(fetchedURL)
        let data = try Data(contentsOf: url)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let color = try XCTUnwrap(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.7, "DE cover must win in batch 2")
        XCTAssertTrue(client.cancelled.contains(itURL) || !client.requested.contains(itURL))
        XCTAssertTrue(client.cancelled.contains(esURL) || !client.requested.contains(esURL))
        XCTAssertLessThan(elapsed, 0.35)
        XCTAssertLessThanOrEqual(client.requested.count, 6, "later batches must not run after batch 2 wins")
        XCTAssertLessThanOrEqual(client.maxConcurrent, BoxArtService.secondaryBatchSize)
    }

    func testLateRegionAndMissParallelBatchBenchmark() async throws {
        let ms: UInt64 = 1_000_000
        let zhURL = "https://art.gametdb.com/switch/coverHQ/ZH/AAAAA.jpg"

        // Late-region hit (ZH = 10th region): 100 ms per response -> 1000 ms serial baseline vs ~300 ms in 3 rounds.
        let hitClient = DelayedRoutedClient()
        hitClient.defaultDelay = 100 * ms
        hitClient.routes[zhURL] = jpeg(width: 200, height: 320, color: .blue)
        let (hitService, _, hitIndex) = try service(hitClient)
        try hitIndex.save([zelda])

        let hitStart = Date()
        let hitURL = await hitService.boxArt(titleID: "01007EF00011E000", names: [zelda.title])
        let hitElapsed = Date().timeIntervalSince(hitStart)
        XCTAssertNotNil(hitURL)
        XCTAssertEqual(hitClient.requested.count, GameTDB.coverRegions.count)
        XCTAssertLessThanOrEqual(hitClient.maxConcurrent, BoxArtService.secondaryBatchSize)
        // Serial baseline for ZH (10 regions * 100 ms) is 1.0 s; 3 parallel rounds should finish well under 0.6 s.
        XCTAssertLessThan(hitElapsed, 0.6, "expected 3 parallel rounds (~0.3s) instead of 10 serial hops (~1.0s), took \(hitElapsed)s")

        // Complete GameTDB miss + TheGamesDB search miss: 11 * 100 ms = 1.1 s serial vs ~0.4 s parallel.
        let missClient = DelayedRoutedClient()
        missClient.defaultDelay = 100 * ms
        let (missService, _, missIndex) = try service(missClient)
        try missIndex.save([zelda])

        let missStart = Date()
        let missURL = await missService.boxArt(titleID: "01007EF00011E000", names: [zelda.title])
        let missElapsed = Date().timeIntervalSince(missStart)
        XCTAssertNil(missURL)
        XCTAssertEqual(missClient.requested.count, GameTDB.coverRegions.count + 1)
        XCTAssertLessThanOrEqual(missClient.maxConcurrent, BoxArtService.secondaryBatchSize)
        XCTAssertLessThan(missElapsed, 0.7, "expected 3 GameTDB rounds + TheGamesDB search (~0.4s) instead of 11 serial hops (~1.1s), took \(missElapsed)s")
    }

    func testConcurrentCallsForSameTitleDeduplicateInFlightRequests() async throws {
        let ms: UInt64 = 1_000_000
        let enURL = "https://art.gametdb.com/switch/coverHQ/EN/AAAAB.jpg"
        let client = DelayedRoutedClient()
        client.defaultDelay = 80 * ms
        client.routes[enURL] = jpeg(width: 200, height: 320, color: .blue)
        let (boxArt, artwork, index) = try service(client)
        try index.save([zelda, totk])
        let title = totk.title

        let results: [URL?] = await withTaskGroup(of: URL?.self) { group in
            for _ in 0 ..< 3 {
                group.addTask {
                    await boxArt.boxArt(titleID: "0100F2C0115B6000", names: [title])
                }
            }
            var urls: [URL?] = []
            for await url in group { urls.append(url) }
            return urls
        }

        let expected = artwork.cachedURL(titleID: "0100F2C0115B6000", kind: .boxart)
        XCTAssertNotNil(expected)
        XCTAssertEqual(results, [expected, expected, expected])
        XCTAssertEqual(client.requested.count, 2, "concurrent callers for the same title must share one batch sequence")
        XCTAssertEqual(Set(client.requested).count, 2)
    }

    func testCancellationPropagatesToChildProbesAndDoesNotRecordMiss() async throws {
        let ms: UInt64 = 1_000_000
        let usURL = "https://art.gametdb.com/switch/coverHQ/US/AAAAA.jpg"
        let client = DelayedRoutedClient()
        client.defaultDelay = 500 * ms
        let (boxArt, _, index) = try service(client)
        try index.save([zelda])
        let title = zelda.title

        let task = Task {
            await boxArt.boxArt(titleID: "01007EF00011E000", names: [title])
        }
        try await Task.sleep(nanoseconds: 60 * ms)
        task.cancel()
        let cancelledResult = await task.value
        XCTAssertNil(cancelledResult)
        XCTAssertFalse(client.cancelled.isEmpty, "cancelling caller task should cancel in-flight region probes")

        // Subsequent request must not be blocked by a recorded miss.
        client.defaultDelay = 0
        client.routes[usURL] = jpeg(width: 200, height: 320, color: .red)
        let recovered = await boxArt.boxArt(titleID: "01007EF00011E000", names: [zelda.title])
        XCTAssertNotNil(recovered, "a cancelled fetch must not persist a 7-day miss")
    }

    func testTheGamesDBFallbackFetchesCandidatesConcurrentlyInPriorityOrder() async throws {
        let ms: UInt64 = 1_000_000
        let client = DelayedRoutedClient()
        let search = "https://thegamesdb.net/search.php?name=Donkey%20Kong%20Bananza&platform_id%5B%5D=5021"
        let cover1 = "https://cdn.thegamesdb.net/images/original/boxart/front/132468-1.jpg"
        let cover2 = "https://cdn.thegamesdb.net/images/original/boxart/front/132468-2.jpg"
        let cover3 = "https://cdn.thegamesdb.net/images/original/boxart/front/132468-3.jpg"

        client.routes[search] = Data("""
        <a href="./game.php?id=132468"><div class="card"><img src="x"><div class="card-footer bg-secondary">
          <p>Donkey Kong Bananza</p><p class="text-muted">Nintendo Switch 2</p></div></div></a>
        """.utf8)
        client.routes[TheGamesDBArt.gameURL(id: 132468).absoluteString] = Data("""
        <h1>Donkey Kong Bananza</h1><p>Platform: <a href="/platform.php?id=5021">Nintendo Switch 2</a></p>
        <a href="\(cover1)"></a><a href="\(cover2)"></a><a href="\(cover3)"></a>
        """.utf8)
        client.routes[cover1] = jpeg(width: 200, height: 200, color: .red)
        client.routes[cover2] = jpeg(width: 200, height: 200, color: .blue)
        client.delays[cover1] = 80 * ms
        client.delays[cover2] = 10 * ms
        client.delays[cover3] = 10 * ms

        let (boxArt, _, index) = try service(client)
        try index.save([zelda])

        let fetchedURL = await boxArt.boxArt(titleID: "040074A01BF12000", names: ["Donkey Kong Bananza"])
        let url = try XCTUnwrap(fetchedURL)
        let data = try Data(contentsOf: url)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let color = try XCTUnwrap(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.7, "first TheGamesDB cover candidate must win over second")
        XCTAssertLessThanOrEqual(client.maxConcurrent, BoxArtService.fallbackBatchSize)
    }
}
