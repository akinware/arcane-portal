import XCTest
@testable import NXLibraryCore
@testable import ArcanePorting

final class UpstreamCheckerTests: XCTestCase {
    final class FakeClient: UpstreamHTTPClient {
        var request: URLRequest?
        var result: Result<(Data, HTTPURLResponse), Error> = .failure(URLError(.notConnectedToInternet))

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            self.request = request
            return try result.get()
        }
    }

    private func response(_ code: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://api.github.com")!,
                        statusCode: code, httpVersion: nil, headerFields: headers)!
    }

    private func fixture() -> Data {
        Data("""
        {
          "status": "ahead",
          "ahead_by": 2,
          "behind_by": 0,
          "total_commits": 2,
          "base_commit": {"sha": "06b7b3e56303bc67213a98cae61925f9253bdf89"},
          "commits": [
            {
              "sha": "40b643b1234567890",
              "commit": {
                "author": {"name": "seedds", "date": "2026-10-26T16:41:11Z"},
                "message": "Keep Mac audio buffers near 5 ms across output changes\\n\\nBody"
              }
            },
            {
              "sha": "57080541234567890",
              "commit": {
                "author": {"name": "seedds", "date": "2026-10-26T23:12:02Z"},
                "message": "Port Mario + Rabbids Sparks of Hope\\n\\nBody"
              }
            }
          ]
        }
        """.utf8)
    }

    func testDecodesCompareAndOrdersNewestFirst() async throws {
        let client = FakeClient()
        client.result = .success((fixture(), response(200)))
        let checker = UpstreamChecker(client: client)
        let base = "06b7b3e56303bc67213a98cae61925f9253bdf89"

        let status = try await checker.check(from: base)

        XCTAssertEqual(status.repository, "seedds/nxnative")
        XCTAssertEqual(status.status, "ahead")
        XCTAssertEqual(status.aheadBy, 2)
        XCTAssertEqual(status.behindBy, 0)
        XCTAssertEqual(status.totalCommits, 2)
        XCTAssertEqual(status.upstreamCommit, "57080541234567890")
        XCTAssertEqual(status.commits.count, 2)
        XCTAssertEqual(status.commits.first?.subject, "Port Mario + Rabbids Sparks of Hope")
        XCTAssertEqual(status.commits.first?.author, "seedds")
        XCTAssertEqual(status.commits.first?.shortSha, "5708054")
        XCTAssertEqual(status.compareURL.absoluteString,
                       "https://github.com/seedds/nxnative/compare/\(base)...main")
        XCTAssertEqual(client.request?.url?.absoluteString,
                       "https://api.github.com/repos/seedds/nxnative/compare/\(base)...main")
        XCTAssertEqual(client.request?.value(forHTTPHeaderField: "Accept"),
                       "application/vnd.github+json")
    }

    func testIdenticalRepository() async throws {
        let client = FakeClient()
        let json = """
        {"status":"identical","ahead_by":0,"behind_by":0,"total_commits":0,
         "base_commit":{"sha":"06b7b3e"},"commits":[]}
        """
        client.result = .success((Data(json.utf8), response(200)))
        let status = try await UpstreamChecker(client: client).check(from: "06b7b3e")
        XCTAssertTrue(status.isUpToDate)
        XCTAssertEqual(status.upstreamCommit, "06b7b3e")
        XCTAssertTrue(status.commits.isEmpty)
    }

    func testRateLimitError() async throws {
        let client = FakeClient()
        client.result = .success((Data("{}".utf8), response(403, headers: [
            "x-ratelimit-remaining": "0",
            "x-ratelimit-reset": "1793056000",
        ])))
        do {
            _ = try await UpstreamChecker(client: client).check(from: "06b7b3e")
            XCTFail("expected rate limit")
        } catch let UpstreamCheckerError.rateLimited(reset) {
            XCTAssertNotNil(reset)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testHTTPErrorMessage() async throws {
        let client = FakeClient()
        client.result = .success((Data(#"{"message":"boom"}"#.utf8), response(500)))
        do {
            _ = try await UpstreamChecker(client: client).check(from: "06b7b3e")
            XCTFail("expected HTTP error")
        } catch let UpstreamCheckerError.http(status, message) {
            XCTAssertEqual(status, 500)
            XCTAssertEqual(message, "boom")
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpstreamClientStub.self]
        return URLSession(configuration: config)
    }

    func testURLSessionUpstreamClientAllowsValidGitHubResponsesAndRedirects() async throws {
        UpstreamClientStub.reset()
        UpstreamClientStub.chunks = [Data("ok".utf8)]
        let client = URLSessionUpstreamClient(session: stubbedSession(), maxBytes: 1024)

        let validURLs = [
            "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...main",
            "https://raw.githubusercontent.com/seedds/nxnative/06b7b3e/dm/gfx/tools/dmsh_chain.lock",
        ]
        for raw in validURLs {
            let url = try XCTUnwrap(URL(string: raw))
            let (data, response) = try await client.data(for: URLRequest(url: url))
            XCTAssertEqual(response.statusCode, 200)
            XCTAssertEqual(data, Data("ok".utf8))
        }

        let initial = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...main")!
        let target = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...HEAD")!
        UpstreamClientStub.redirect = target
        let (redirectedData, redirectedResponse) = try await client.data(for: URLRequest(url: initial))
        XCTAssertEqual(redirectedResponse.statusCode, 200)
        XCTAssertEqual(redirectedResponse.url, target)
        XCTAssertEqual(redirectedData, Data("ok".utf8))
    }

    func testURLSessionUpstreamClientRejectsNonHTTPSAndPrivateHosts() async throws {
        UpstreamClientStub.reset()
        UpstreamClientStub.chunks = [Data("ok".utf8)]
        let client = URLSessionUpstreamClient(session: stubbedSession(), maxBytes: 1024)

        let disallowed = [
            "http://api.github.com/repos/seedds/nxnative/compare/06b7b3e...main",
            "file:///etc/passwd",
            "https://127.0.0.1/repos/seedds/nxnative",
            "https://192.168.1.5/repos/seedds/nxnative",
            "https://169.254.169.254/latest/meta-data",
            "https://router.local/repos/seedds/nxnative",
        ]
        for raw in disallowed {
            let url = try XCTUnwrap(URL(string: raw))
            do {
                _ = try await client.data(for: URLRequest(url: url))
                XCTFail("Expected URLError(.unsupportedURL) for \(raw)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .unsupportedURL, "Unexpected error for \(raw): \(error)")
            }
        }
        XCTAssertTrue(UpstreamClientStub.snapshotRequested().isEmpty, "Disallowed URLs must not reach the network")

        let initial = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...main")!
        for badRedirect in ["http://api.github.com/final", "https://127.0.0.1/secret", "https://10.0.0.1/secret"] {
            UpstreamClientStub.redirect = try XCTUnwrap(URL(string: badRedirect))
            do {
                _ = try await client.data(for: URLRequest(url: initial))
                XCTFail("Expected URLError(.unsupportedURL) for redirect to \(badRedirect)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .unsupportedURL, "Unexpected error for redirect \(badRedirect): \(error)")
            }
        }
    }

    func testURLSessionUpstreamClientRejectsOversizedResponses() async throws {
        UpstreamClientStub.reset()
        let url = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...main")!
        let client = URLSessionUpstreamClient(session: stubbedSession(), maxBytes: 32)

        UpstreamClientStub.declaredLength = 64
        UpstreamClientStub.chunks = [Data(repeating: 0x41, count: 16)]
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected URLError(.dataLengthExceedsMaximum) for oversized Content-Length")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        UpstreamClientStub.declaredLength = nil
        UpstreamClientStub.chunks = [Data(repeating: 0x41, count: 20), Data(repeating: 0x42, count: 20)]
        do {
            _ = try await client.data(for: URLRequest(url: url))
            XCTFail("Expected URLError(.dataLengthExceedsMaximum) for oversized streamed body")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        // Per-call maxBytes enforces a tighter cap than the client default.
        UpstreamClientStub.reset()
        UpstreamClientStub.chunks = [Data(repeating: 0x43, count: 8), Data(repeating: 0x44, count: 8)]
        do {
            _ = try await client.data(for: URLRequest(url: url), maxBytes: 12)
            XCTFail("Expected URLError(.dataLengthExceedsMaximum) for per-call maxBytes cap")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .dataLengthExceedsMaximum)
        }

        UpstreamClientStub.reset()
        UpstreamClientStub.chunks = [Data(repeating: 0x45, count: 12)]
        let (cappedData, cappedResponse) = try await client.data(for: URLRequest(url: url), maxBytes: 12)
        XCTAssertEqual(cappedResponse.statusCode, 200)
        XCTAssertEqual(cappedData, Data(repeating: 0x45, count: 12))
    }

    func testURLSessionUpstreamClientEnforcesRedirectLimit() async throws {
        let hop0 = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...hop0")!
        let hop1 = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...hop1")!
        let hop2 = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...hop2")!
        let hop3 = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...hop3")!
        let hop4 = URL(string: "https://api.github.com/repos/seedds/nxnative/compare/06b7b3e...hop4")!

        let twoHopClient = URLSessionUpstreamClient(session: stubbedSession(), maxBytes: 1024, maxRedirects: 2)
        UpstreamClientStub.reset()
        UpstreamClientStub.redirects = [hop0: hop1, hop1: hop2]
        UpstreamClientStub.chunks = [Data("ok".utf8)]
        let (data, response) = try await twoHopClient.data(for: URLRequest(url: hop0))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.url, hop2)
        XCTAssertEqual(data, Data("ok".utf8))

        UpstreamClientStub.reset()
        UpstreamClientStub.redirects = [hop0: hop1, hop1: hop2, hop2: hop3]
        UpstreamClientStub.chunks = [Data("ok".utf8)]
        do {
            _ = try await twoHopClient.data(for: URLRequest(url: hop0))
            XCTFail("Expected URLError(.httpTooManyRedirects) when redirect chain exceeds maxRedirects: 2")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .httpTooManyRedirects)
        }
        XCTAssertFalse(UpstreamClientStub.snapshotRequested().contains(hop3.absoluteString),
                       "Redirect target past hop limit must not be requested")

        let defaultClient = URLSessionUpstreamClient(session: stubbedSession(), maxBytes: 1024)
        UpstreamClientStub.reset()
        UpstreamClientStub.redirects = [hop0: hop1, hop1: hop2, hop2: hop3, hop3: hop4]
        UpstreamClientStub.chunks = [Data("ok".utf8)]
        do {
            _ = try await defaultClient.data(for: URLRequest(url: hop0))
            XCTFail("Expected URLError(.httpTooManyRedirects) when 4-hop chain exceeds defaultMaxRedirects (3)")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .httpTooManyRedirects)
        }
        XCTAssertFalse(UpstreamClientStub.snapshotRequested().contains(hop4.absoluteString),
                       "Redirect target past defaultMaxRedirects must not be requested")
    }
}

private final class UpstreamClientStub: URLProtocol {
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
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in payloadChunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
