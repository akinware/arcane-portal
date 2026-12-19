import XCTest
@testable import NXLibraryCore

/// Serves a fixed body in several chunks, or a redirect, without the network.
private final class ChunkedStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) static var chunks: [Data] = []
    nonisolated(unsafe) static var declaredLength: Int?
    nonisolated(unsafe) static var redirect: URL?
    nonisolated(unsafe) static var redirects: [URL: URL] = [:]
    nonisolated(unsafe) private static var requested: [String] = []

    static func reset() {
        lock.lock()
        chunks = []
        declaredLength = nil
        redirect = nil
        redirects = [:]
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
        let mappedRedirect = Self.redirects[url]
        let singleRedirect = Self.redirect
        let declared = Self.declaredLength
        let payloadChunks = Self.chunks
        Self.lock.unlock()

        if let target = mappedRedirect ?? ((singleRedirect != nil && url != singleRedirect) ? singleRedirect : nil) {
            // A refused redirect leaves the 302 as the final response; followed, the target would load with 200.
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers: [String: String] = [:]
        if let length = declared { headers["Content-Length"] = String(length) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in payloadChunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class BoundedDownloadTests: XCTestCase {
    private let url = URL(string: "https://example.invalid/page")!
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedStub.self]
        return URLSession(configuration: config)
    }
    override func setUp() {
        ChunkedStub.reset()
    }

    func testCollectsEveryChunkUpToTheLimit() async throws {
        ChunkedStub.chunks = [Data(repeating: 1, count: 4), Data(repeating: 2, count: 4), Data(repeating: 3, count: 2)]
        let (data, response) = try await BoundedDownload.data(for: URLRequest(url: url), session: session(), limit: 10)
        XCTAssertEqual(data, Data([1, 1, 1, 1, 2, 2, 2, 2, 3, 3]))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(response.url, url)
    }

    func testStopsWhenTheBodyGrowsPastTheLimit() async {
        ChunkedStub.chunks = [Data(repeating: 1, count: 6), Data(repeating: 2, count: 6)]
        do {
            _ = try await BoundedDownload.data(for: URLRequest(url: url), session: session(), limit: 10)
            XCTFail("An oversized body must not be returned")
        } catch { XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum) }
    }

    func testRefusesADeclaredLengthPastTheLimit() async {
        ChunkedStub.chunks = [Data(repeating: 1, count: 4)]
        ChunkedStub.declaredLength = 11
        do {
            _ = try await BoundedDownload.data(for: URLRequest(url: url), session: session(), limit: 10)
            XCTFail("A declared oversized body must not be read")
        } catch { XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum) }
    }

    func testNeverFollowsARedirect() async throws {
        ChunkedStub.redirect = URL(string: "https://elsewhere.invalid/")!
        let (_, response) = try await BoundedDownload.data(for: URLRequest(url: url), session: session(), limit: 10)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 302)
        XCTAssertEqual(response.url, url)
    }

    func testCancellationStopsTheRead() async {
        ChunkedStub.chunks = [Data(repeating: 1, count: 4)]
        let session = session()
        let task = Task { try await BoundedDownload.data(for: URLRequest(url: self.url), session: session, limit: 10) }
        task.cancel()
        do { _ = try await task.value; XCTFail("A cancelled read must not return data") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testArtworkClientFollowsValidHTTPSRedirectWithinHopLimit() async throws {
        let target = URL(string: "https://cdn.example.invalid/final.png")!
        ChunkedStub.redirect = target
        ChunkedStub.chunks = [Data(repeating: 7, count: 5)]
        let client = URLSessionArtworkClient(session: session(), maxBytes: 10, maxRedirects: 3)
        let (data, response) = try await client.data(for: URLRequest(url: url))
        XCTAssertEqual(data, Data(repeating: 7, count: 5))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.url, target)
    }

    func testArtworkClientBlocksUnsafeInitialURLAndUnsafeRedirects() async {
        let client = URLSessionArtworkClient(session: session(), maxBytes: 10, maxRedirects: 3)
        for bad in ["http://example.invalid/a.png", "file:///etc/passwd", "https://127.0.0.1/a.png", "https://192.168.1.5/a.png"] {
            do {
                _ = try await client.data(for: URLRequest(url: URL(string: bad)!))
                XCTFail("Expected rejection for initial URL \(bad)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .unsupportedURL, bad)
            }
        }
        for badRedirect in ["http://cdn.example.invalid/a.png", "https://127.0.0.1/a.png", "https://10.0.0.1/a.png", "https://printer.local/a.png"] {
            ChunkedStub.redirect = URL(string: badRedirect)!
            do {
                _ = try await client.data(for: URLRequest(url: url))
                XCTFail("Expected rejection for redirect to \(badRedirect)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .unsupportedURL, badRedirect)
            }
        }
    }

    func testArtworkClientEnforcesRedirectHopLimitAndSizeCaps() async throws {
        let target = URL(string: "https://cdn.example.invalid/final.png")!
        ChunkedStub.redirect = target
        let zeroHopClient = URLSessionArtworkClient(session: session(), maxBytes: 10, maxRedirects: 0)
        do {
            _ = try await zeroHopClient.data(for: URLRequest(url: url))
            XCTFail("Expected tooManyRedirects when hop limit is exceeded")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .httpTooManyRedirects)
        }

        // Multi-hop redirect chain: 2 hops succeed with maxRedirects: 2, while 3 hops fail without requesting hop 3.
        let hop1 = URL(string: "https://cdn.example.invalid/hop1.png")!
        let hop2 = URL(string: "https://cdn.example.invalid/hop2.png")!
        let hop3 = URL(string: "https://cdn.example.invalid/hop3.png")!
        let twoHopClient = URLSessionArtworkClient(session: session(), maxBytes: 10, maxRedirects: 2)

        ChunkedStub.reset()
        ChunkedStub.redirects = [url: hop1, hop1: hop2]
        ChunkedStub.chunks = [Data([1, 2, 3, 4])]
        let (twoHopData, twoHopResponse) = try await twoHopClient.data(for: URLRequest(url: url))
        XCTAssertEqual(twoHopResponse.statusCode, 200)
        XCTAssertEqual(twoHopResponse.url, hop2)
        XCTAssertEqual(twoHopData, Data([1, 2, 3, 4]))

        ChunkedStub.reset()
        ChunkedStub.redirects = [url: hop1, hop1: hop2, hop2: hop3]
        ChunkedStub.chunks = [Data([1, 2, 3, 4])]
        do {
            _ = try await twoHopClient.data(for: URLRequest(url: url))
            XCTFail("Expected tooManyRedirects when 3-hop chain exceeds maxRedirects: 2")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .httpTooManyRedirects)
        }
        XCTAssertFalse(ChunkedStub.snapshotRequested().contains(hop3.absoluteString),
                       "Redirect target past hop limit must not be requested")

        ChunkedStub.reset()
        ChunkedStub.declaredLength = 20
        ChunkedStub.chunks = [Data(repeating: 1, count: 4)]
        let client = URLSessionArtworkClient(session: session(), maxBytes: 10, maxRedirects: 3)
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected dataLengthExceedsMaximum for oversized Content-Length")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        ChunkedStub.declaredLength = nil
        ChunkedStub.chunks = [Data(repeating: 1, count: 6), Data(repeating: 2, count: 6)]
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected dataLengthExceedsMaximum for oversized streamed chunks")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        // Per-call maxBytes overrides the client default cap during streaming.
        ChunkedStub.declaredLength = nil
        ChunkedStub.chunks = [Data(repeating: 3, count: 4), Data(repeating: 4, count: 4)]
        do {
            _ = try await client.data(for: URLRequest(url: url), maxBytes: 5)
            XCTFail("Expected dataLengthExceedsMaximum for per-call maxBytes cap")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        ChunkedStub.chunks = [Data(repeating: 5, count: 5)]
        let (cappedData, cappedResponse) = try await client.data(for: URLRequest(url: url), maxBytes: 5)
        XCTAssertEqual(cappedResponse.statusCode, 200)
        XCTAssertEqual(cappedData, Data(repeating: 5, count: 5))
    }

    func testBoundedFileDownloadValidatesURLsRedirectsAndByteLimits() async throws {
        ChunkedStub.chunks = [Data(repeating: 9, count: 4), Data(repeating: 8, count: 4)]
        ChunkedStub.declaredLength = 8
        let (file, response) = try await BoundedDownload.download(
            for: URLRequest(url: url), session: session(), limit: 10, maxRedirects: 3,
            validateURL: RemoteMediaURL.isPublicHTTPS
        )
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(try Data(contentsOf: file), Data([9, 9, 9, 9, 8, 8, 8, 8]))

        // Disallowed initial URL
        do {
            _ = try await BoundedDownload.download(
                for: URLRequest(url: URL(string: "http://127.0.0.1/file.mp4")!), session: session(), limit: 10
            )
            XCTFail("Disallowed initial URL must fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .unsupportedURL)
        }

        // Disallowed redirect target
        ChunkedStub.redirect = URL(string: "http://127.0.0.1/secret")!
        ChunkedStub.declaredLength = nil
        ChunkedStub.chunks = [Data(repeating: 1, count: 4)]
        do {
            _ = try await BoundedDownload.download(
                for: URLRequest(url: url), session: session(), limit: 10, maxRedirects: 3,
                validateURL: { RemoteMediaURL.isTrusted($0, allowedDomains: ["example.invalid"]) }
            )
            XCTFail("Disallowed redirect must fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .unsupportedURL)
        }

        // Oversized Content-Length
        ChunkedStub.redirect = nil
        ChunkedStub.declaredLength = 25
        ChunkedStub.chunks = [Data(repeating: 1, count: 4)]
        do {
            _ = try await BoundedDownload.download(for: URLRequest(url: url), session: session(), limit: 10)
            XCTFail("Oversized Content-Length must abort file download")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        // Oversized streamed chunks
        ChunkedStub.declaredLength = nil
        ChunkedStub.chunks = [Data(repeating: 1, count: 6), Data(repeating: 2, count: 6)]
        do {
            _ = try await BoundedDownload.download(for: URLRequest(url: url), session: session(), limit: 10)
            XCTFail("Oversized streamed file download must abort")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }
    }

    func testSharedArtworkFetchImageDataRejectsUnsafeURLsRedirectsAndOver16MiB() async {
        let client = URLSessionArtworkClient(session: session())

        // Valid public HTTPS response succeeds
        let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        ChunkedStub.chunks = [payload]
        let ok = await client.fetchImageData(from: url)
        XCTAssertEqual(ok, payload)

        // Unsafe initial URLs: plaintext loopback and link-local cloud metadata
        for unsafe in ["http://127.0.0.1/art.png", "https://169.254.169.254/latest/meta-data", "file:///etc/passwd"] {
            let result = await client.fetchImageData(from: URL(string: unsafe)!)
            XCTAssertNil(result, "Expected rejection for \(unsafe)")
        }

        // 302 redirect to plaintext loopback is rejected
        ChunkedStub.redirect = URL(string: "http://127.0.0.1/internal.png")!
        ChunkedStub.chunks = [payload]
        let redirected = await client.fetchImageData(from: url)
        XCTAssertNil(redirected, "Expected rejection for 302 redirect to http://127.0.0.1/...")

        // >16 MiB declared Content-Length is rejected
        ChunkedStub.redirect = nil
        ChunkedStub.declaredLength = URLSessionArtworkClient.defaultMaxBytes + 1
        ChunkedStub.chunks = [payload]
        let declaredTooLarge = await client.fetchImageData(from: url)
        XCTAssertNil(declaredTooLarge, "Expected rejection for Content-Length > 16 MiB")

        // >16 MiB streamed chunks without Content-Length are rejected
        ChunkedStub.declaredLength = nil
        let eightMiB = Data(count: 8 * 1024 * 1024)
        ChunkedStub.chunks = [eightMiB, eightMiB, Data([0x01])]
        let streamedTooLarge = await client.fetchImageData(from: url)
        XCTAssertNil(streamedTooLarge, "Expected rejection for streamed body > 16 MiB")
    }

    func testSteamCDNArtworkClientPinsInitialAndRedirectHosts() async {
        let steamClient = URLSessionArtworkClient(session: session(), validateURL: RemoteMediaURL.isSteamCDN)
        let steamURL = URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/440/header.jpg")!
        let payload = Data([0xFF, 0xD8, 0xFF, 0xE0])

        // Direct Steam CDN fetch succeeds
        ChunkedStub.chunks = [payload]
        let direct = await steamClient.fetchImageData(from: steamURL)
        XCTAssertEqual(direct, payload)

        // Redirect within Steam CDN succeeds
        ChunkedStub.redirect = URL(string: "https://cdn.steamusercontent.com/ugc/440/header.jpg")!
        let sameCDN = await steamClient.fetchImageData(from: steamURL)
        XCTAssertEqual(sameCDN, payload)

        // Redirect off Steam CDN is rejected
        ChunkedStub.redirect = URL(string: "https://example.invalid/redirected.jpg")!
        let offCDN = await steamClient.fetchImageData(from: steamURL)
        XCTAssertNil(offCDN, "Steam CDN client must reject redirects leaving Steam CDN hosts")

        // Non-Steam initial URL is rejected
        ChunkedStub.redirect = nil
        let nonSteam = await steamClient.fetchImageData(from: url)
        XCTAssertNil(nonSteam, "Steam CDN client must reject non-Steam initial URLs")
    }

    func testHTTPClientBlockPolicyReturnsRawRedirectAndUsesConfiguredInvalidURLError() async throws {
        let client = URLSessionHTTPClient(
            session: session(),
            maxBytes: 10,
            redirectPolicy: .block,
            validateURL: { RemoteMediaURL.isTrusted($0, exactHosts: ["example.invalid"]) },
            invalidURLError: .badURL,
            requireExactResponseURL: true
        )

        do {
            _ = try await client.data(for: URLRequest(url: URL(string: "https://other.invalid/page")!))
            XCTFail("Expected configured URLError(.badURL) for disallowed host")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badURL)
        }

        let redirectTarget = URL(string: "https://elsewhere.invalid/target")!
        ChunkedStub.redirect = redirectTarget
        let (_, response) = try await client.data(for: URLRequest(url: url))
        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(response.url, url)
        XCTAssertFalse(ChunkedStub.snapshotRequested().contains(redirectTarget.absoluteString),
                       "Blocked redirect target must not be requested")

        ChunkedStub.reset()
        ChunkedStub.chunks = [Data(repeating: 1, count: 6), Data(repeating: 2, count: 6)]
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected dataLengthExceedsMaximum for oversized response under .block policy")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        ChunkedStub.reset()
        ChunkedStub.chunks = [Data(repeating: 1, count: 8)]
        do {
            _ = try await client.data(for: URLRequest(url: url), maxBytes: 4)
            XCTFail("Expected dataLengthExceedsMaximum for per-call maxBytes under .block policy")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }
    }
}
