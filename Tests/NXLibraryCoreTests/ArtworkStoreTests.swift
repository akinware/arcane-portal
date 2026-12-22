import XCTest
import AppKit
@testable import NXLibraryCore

final class ArtworkStoreTests: XCTestCase {
    private final class FakeClient: ArtworkHTTPClient {
        var data: Data?
        var error: Error?
        var calls = 0
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls += 1
            if let error { throw error }
            return (data ?? Data(), HTTPURLResponse(url: request.url!, statusCode: 200,
                                                    httpVersion: nil, headerFields: nil)!)
        }
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NXArt-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func imageData(width: Int, height: Int) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
    }

    func testFetchCachesAndDoesNotRedownload() async throws {
        let client = FakeClient()
        client.data = imageData(width: 3000, height: 2000)
        let store = ArtworkStore(cacheDirectory: tempDir(), client: client)
        let url = URL(string: "https://example.com/hero.jpg")!
        let first = await store.fetch(titleID: "0100", remoteURL: url, kind: .hero)
        XCTAssertNotNil(first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first!.path))
        let second = await store.fetch(titleID: "0100", remoteURL: url, kind: .hero)
        XCTAssertEqual(first, second)
        XCTAssertEqual(client.calls, 1)
    }

    func testFailureReturnsNilWithoutCache() async {
        let client = FakeClient()
        client.error = URLError(.notConnectedToInternet)
        let store = ArtworkStore(cacheDirectory: tempDir(), client: client)
        let url = URL(string: "https://example.com/hero.jpg")!
        let result = await store.fetch(titleID: "0100", remoteURL: url, kind: .hero)
        XCTAssertNil(result)
    }

    func testNilRemoteURLReturnsCachedFileWhenPresent() async {
        let client = FakeClient()
        client.data = imageData(width: 800, height: 600)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let url = URL(string: "https://example.com/cover.jpg")!
        let cached = await store.fetch(titleID: "0100", remoteURL: url, kind: .boxart)
        XCTAssertNotNil(cached)
        let offline = await store.fetch(titleID: "0100", remoteURL: nil, kind: .boxart)
        XCTAssertEqual(cached, offline)
    }

    func testClearRemovesFiles() async {
        let client = FakeClient()
        client.data = imageData(width: 800, height: 600)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        _ = await store.fetch(titleID: "0100",
                              remoteURL: URL(string: "https://example.com/cover.jpg"),
                              kind: .boxart)
        XCTAssertGreaterThan(store.cacheSize(), 0)
        store.clear()
        XCTAssertEqual(store.cacheSize(), 0)
    }

    func testTrimRemovesFilesOverCap() async {
        let client = FakeClient()
        client.data = imageData(width: 800, height: 600)
        let store = ArtworkStore(cacheDirectory: tempDir(), client: client)
        _ = await store.fetch(titleID: "0100",
                              remoteURL: URL(string: "https://example.com/cover.jpg"),
                              kind: .boxart)
        XCTAssertGreaterThan(store.cacheSize(), 0)
        store.trimCache(maxBytes: 1)
        XCTAssertEqual(store.cacheSize(), 0)
    }

    func testDownsampleLimitsHeroAndCover() async {
        let client = FakeClient()
        client.data = imageData(width: 4000, height: 3000)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let hero = await store.fetch(titleID: "0100",
                                     remoteURL: URL(string: "https://example.com/h.jpg"),
                                     kind: .hero)!
        let cover = await store.fetch(titleID: "0100",
                                      remoteURL: URL(string: "https://example.com/c.jpg"),
                                      kind: .boxart)!
        let heroImage = NSImage(contentsOf: hero)!
        let coverImage = NSImage(contentsOf: cover)!
        XCTAssertLessThanOrEqual(max(heroImage.size.width, heroImage.size.height), 2560)
        XCTAssertLessThanOrEqual(max(coverImage.size.width, coverImage.size.height), 1400)
    }

    func testLogoPreservesPNG() async {
        let client = FakeClient()
        client.data = imageData(width: 800, height: 400)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let logo = await store.fetch(titleID: "0100",
                                     remoteURL: URL(string: "https://example.com/logo.png"),
                                     kind: .logo)!
        XCTAssertEqual(logo.pathExtension, "png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logo.path))
    }

    func testLogoRejectsNonImagePayloadWithoutCaching() async {
        let client = FakeClient()
        client.data = Data("<html><body>not an image</body></html>".utf8)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let logo = await store.fetch(titleID: "0100",
                                     remoteURL: URL(string: "https://example.com/logo.png"),
                                     kind: .logo)
        XCTAssertNil(logo)
        XCTAssertNil(store.cachedURL(titleID: "0100", kind: .logo))
        XCTAssertEqual(store.cacheSize(), 0)
    }

    func testSquareKindFileURL() async {
        let client = FakeClient()
        client.data = imageData(width: 1024, height: 1024)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let url = await store.fetch(titleID: "0100ABC",
                                    remoteURL: URL(string: "https://example.com/s.png"),
                                    kind: .square)
        XCTAssertEqual(url, dir.appendingPathComponent("0100ABC").appendingPathComponent("square.png"))
        XCTAssertEqual(store.cachedURL(titleID: "0100ABC", kind: .square), url)
    }

    func testSquareMaxPixelSize512() async {
        XCTAssertEqual(ArtworkKind.square.maxPixelSize, 512)
        let client = FakeClient()
        client.data = imageData(width: 1024, height: 1024)
        let store = ArtworkStore(cacheDirectory: tempDir(), client: client)
        let url = await store.fetch(titleID: "0100",
                                    remoteURL: URL(string: "https://example.com/s.png"),
                                    kind: .square)!
        let image = NSImage(contentsOf: url)!
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), 512)
    }

    func testSquareKeepsAlpha() async {
        let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.clear(CGRect(x: 0, y: 0, width: 64, height: 64))
        ctx.setFillColor(NSColor.red.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        let client = FakeClient()
        client.data = png
        let store = ArtworkStore(cacheDirectory: tempDir(), client: client)
        let url = await store.fetch(titleID: "0100",
                                    remoteURL: URL(string: "https://example.com/s.png"),
                                    kind: .square)!
        XCTAssertEqual(url.pathExtension, "png")
        let rep = NSBitmapImageRep(data: try! Data(contentsOf: url))!
        XCTAssertTrue(rep.hasAlpha)
        XCTAssertEqual(rep.colorAt(x: 60, y: 30)?.alphaComponent ?? 1, 0, accuracy: 0.01)
    }

    func testScreenshotCachePath() async throws {
        let client = FakeClient()
        client.data = imageData(width: 3200, height: 1800)
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let url = URL(string: "https://api.nlib.cc/nx/0100/screen/1")!
        let first = await store.screenshot(titleID: "0100", index: 1, remoteURL: url)
        XCTAssertEqual(first?.lastPathComponent, "screen-1.jpg")
        XCTAssertEqual(first?.deletingLastPathComponent().lastPathComponent, "0100")
        let image = NSImage(contentsOf: first!)!.representations[0]
        XCTAssertEqual(max(image.pixelsWide, image.pixelsHigh), 1600)
        let second = await store.screenshot(titleID: "0100", index: 1, remoteURL: url)
        XCTAssertEqual(first, second)
        XCTAssertEqual(client.calls, 1)
    }

    func testStoreDownsamplesAndValidatesImageData() async {
        let store = ArtworkStore(cacheDirectory: tempDir(), client: FakeClient())
        let invalid = Data("<html>not an image</html>".utf8)
        XCTAssertFalse(ArtworkStore.isValidImageData(invalid))
        XCTAssertFalse(ArtworkStore.isValidImageData(Data()))
        let rejected = await store.store(invalid, titleID: "0100", kind: .boxart)
        XCTAssertNil(rejected)
        XCTAssertNil(store.cachedURL(titleID: "0100", kind: .boxart))

        let valid = imageData(width: 2400, height: 1800)
        XCTAssertTrue(ArtworkStore.isValidImageData(valid))
        let saved = await store.store(valid, titleID: "0100", kind: .boxart)
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved, store.cachedURL(titleID: "0100", kind: .boxart))
        let image = NSImage(contentsOf: saved!)!
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), 1400)
    }

    func testIsValidImageChecksHeaderFileTypeAndByteLimit() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let valid = imageData(width: 64, height: 64)
        XCTAssertTrue(ArtworkStore.isValidImage(valid))
        XCTAssertFalse(ArtworkStore.isValidImage(Data()))
        XCTAssertFalse(ArtworkStore.isValidImage(Data("not an image".utf8)))

        let validFile = dir.appendingPathComponent("valid.jpg")
        try valid.write(to: validFile, options: .atomic)
        XCTAssertTrue(ArtworkStore.isValidImage(at: validFile, maximumBytes: valid.count))
        XCTAssertFalse(ArtworkStore.isValidImage(at: validFile, maximumBytes: valid.count - 1))
        XCTAssertFalse(ArtworkStore.isValidImage(at: validFile, maximumBytes: 0))

        let emptyFile = dir.appendingPathComponent("empty.jpg")
        try Data().write(to: emptyFile, options: .atomic)
        XCTAssertFalse(ArtworkStore.isValidImage(at: emptyFile, maximumBytes: 1024))

        let corruptFile = dir.appendingPathComponent("corrupt.jpg")
        try Data("<html>not an image</html>".utf8).write(to: corruptFile, options: .atomic)
        XCTAssertFalse(ArtworkStore.isValidImage(at: corruptFile, maximumBytes: 1024))

        let symlink = dir.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: validFile)
        XCTAssertFalse(ArtworkStore.isValidImage(at: symlink, maximumBytes: valid.count + 1024))

        XCTAssertFalse(ArtworkStore.isValidImage(at: dir, maximumBytes: valid.count + 1024))
    }

    func testExplicitScreenshotRetryPreservesCacheOnFailureAndReplacesCorruptImageOnSuccess() async throws {
        let client = FakeClient()
        let dir = tempDir()
        let store = ArtworkStore(cacheDirectory: dir, client: client)
        let url = URL(string: "https://example.com/screenshot.jpg")!
        let cached = dir.appendingPathComponent("0100").appendingPathComponent("screen-1.jpg")
        let other = cached.deletingLastPathComponent().appendingPathComponent("screen-2.jpg")
        let corrupt = Data("not an image".utf8)
        let otherData = imageData(width: 40, height: 40)
        try FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
        try corrupt.write(to: cached)
        try otherData.write(to: other)
        let initial = await store.screenshot(titleID: "0100", index: 1, remoteURL: url)
        XCTAssertEqual(initial, cached)
        XCTAssertNil(NSImage(contentsOf: cached))
        XCTAssertEqual(client.calls, 0, "ordinary cache hit is still offline")
        client.error = URLError(.notConnectedToInternet)
        let offline = await store.screenshot(titleID: "0100", index: 1, remoteURL: url, forceRefresh: true)
        XCTAssertNil(offline)
        XCTAssertEqual(try Data(contentsOf: cached), corrupt)
        client.error = nil
        client.data = Data("invalid remote image".utf8)
        let invalid = await store.screenshot(titleID: "0100", index: 1, remoteURL: url, forceRefresh: true)
        XCTAssertNil(invalid)
        XCTAssertEqual(try Data(contentsOf: cached), corrupt, "failing decode cannot replace cache")
        client.data = imageData(width: 100, height: 50)
        let recovered = await store.screenshot(titleID: "0100", index: 1, remoteURL: url, forceRefresh: true)
        XCTAssertEqual(recovered, cached)
        XCTAssertNotNil(NSImage(contentsOf: cached))
        XCTAssertEqual(client.calls, 3)
        XCTAssertEqual(try Data(contentsOf: other), otherData, "only the selected cache entry is written")
        let warm = await store.screenshot(titleID: "0100", index: 1, remoteURL: url)
        XCTAssertEqual(warm, cached)
        XCTAssertEqual(client.calls, 3)
    }
}
