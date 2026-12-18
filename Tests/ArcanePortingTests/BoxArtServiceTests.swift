import AppKit
@testable import ArcanePorting
@testable import NXLibraryCore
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
        var routes: [String: Data] = [:]
        var requested: [String] = []
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!.absoluteString
            requested.append(url)
            let body = routes[url]
            return (body ?? Data(), HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200,
                                                    httpVersion: nil, headerFields: nil)!)
        }
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BoxArt-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func jpeg(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .jpeg, properties: [:])!
    }

    private let zelda = GameTDBEntry(id: "AAAAA", title: "The Legend of Zelda: Breath of the Wild", region: "ALL")
    private let totk = GameTDBEntry(id: "AAAAB", title: "The Legend of Zelda: Tears of the Kingdom", region: "ALL")

    private func service(_ client: RoutedClient, now: @escaping () -> Date = Date.init,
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

        // The player's own name misses; the official name (second) finds it, US 404s, EN answers.
        let url = await boxArt.boxArt(titleID: "0100F2C0115B6000", names: ["TOTK", "The Legend of Zelda™: Tears of the Kingdom"])
        XCTAssertEqual(url, artwork.cachedURL(titleID: "0100F2C0115B6000", kind: .boxart))
        XCTAssertEqual(client.requested, ["https://art.gametdb.com/switch/coverHQ/US/AAAAB.jpg",
                                          "https://art.gametdb.com/switch/coverHQ/EN/AAAAB.jpg"])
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
}
