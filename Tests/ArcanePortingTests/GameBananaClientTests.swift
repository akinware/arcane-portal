import XCTest
@testable import NXLibraryCore
@testable import ArcanePorting

/// One-shot async gate used by `FakeGameBananaHTTP` to hold and release specific requests deterministically.
private final class RequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func wait() async {
        await withCheckedContinuation { cont in
            lock.lock()
            let shouldResume = isReleased
            if !shouldResume { continuation = cont }
            lock.unlock()
            if shouldResume { cont.resume() }
        }
    }

    func release() {
        lock.lock()
        isReleased = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }
}

/// Serves canned bodies by URL (exact string, else by substring), records requests, and can fail or suspend.
final class FakeGameBananaHTTP: ArtworkHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [(String, Data, Int)] = []
    private var failures: [String: URLError] = [:]
    private(set) var requestLog: [URLRequest] = []
    private var inFlight = 0
    private(set) var highWater = 0
    var delayNanoseconds: UInt64 = 0
    private var delays: [(String, UInt64)] = []
    private var inFlightByPattern: [String: Int] = [:]
    private var highWaterByPattern: [String: Int] = [:]
    private var holds: [(pattern: String, releaseOnCancel: Bool)] = []
    private var heldGates: [(pattern: String, gate: RequestGate)] = []
    private var cancelledURLs: [String] = []

    func serve(_ match: String, _ body: String, status: Int = 200) { locked { routes.append((match, Data(body.utf8), status)) } }
    func fail(_ match: String, _ error: URLError) { locked { failures[match] = error } }
    func clearFailures() { locked { failures = [:] } }
    func delay(_ match: String, nanoseconds: UInt64) { locked { delays.append((match, nanoseconds)) } }
    func hold(_ match: String, releaseOnCancel: Bool = true) { locked { holds.append((match, releaseOnCancel)) } }
    func release(_ match: String) {
        let gates: [RequestGate] = locked {
            holds.removeAll { $0.pattern == match }
            let matching = heldGates.filter { $0.pattern == match }.map(\.gate)
            heldGates.removeAll { $0.pattern == match }
            return matching
        }
        for gate in gates { gate.release() }
    }
    func releaseAll() {
        let gates: [RequestGate] = locked {
            holds.removeAll()
            let all = heldGates.map(\.gate)
            heldGates.removeAll()
            return all
        }
        for gate in gates { gate.release() }
    }
    func trackConcurrency(_ pattern: String) {
        locked {
            highWaterByPattern[pattern] = 0
            inFlightByPattern[pattern] = 0
        }
    }
    func highWater(for pattern: String) -> Int { locked { highWaterByPattern[pattern] ?? 0 } }
    var requests: [URLRequest] { locked { requestLog } }
    var cancelled: [String] { locked { cancelledURLs } }
    func count(_ match: String) -> Int { requests.filter { $0.url!.absoluteString.contains(match) }.count }

    func waitForRequests(_ match: String, count target: Int = 1, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where self.count(match) < target {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(self.count(match), target, "timed out waiting for \(target) request(s) matching \(match)", file: file, line: line)
    }

    func waitForCancelled(_ match: String, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !cancelled.contains(where: { $0.contains(match) }) {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(cancelled.contains(where: { $0.contains(match) }), "timed out waiting for cancellation matching \(match)", file: file, line: line)
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    private func recordCancelled(_ url: String) { locked { cancelledURLs.append(url) } }

    private func begin(_ request: URLRequest) -> (Result<(Data, Int), URLError>?, UInt64, (gate: RequestGate, releaseOnCancel: Bool)?) {
        locked {
            requestLog.append(request)
            inFlight += 1
            highWater = max(highWater, inFlight)
            let url = request.url!.absoluteString
            for pattern in highWaterByPattern.keys where url.contains(pattern) {
                let next = (inFlightByPattern[pattern] ?? 0) + 1
                inFlightByPattern[pattern] = next
                highWaterByPattern[pattern] = max(highWaterByPattern[pattern] ?? 0, next)
            }
            let delay = delays.last(where: { url.contains($0.0) })?.1 ?? delayNanoseconds
            let holdConfig: (gate: RequestGate, releaseOnCancel: Bool)? = holds.last(where: { url.contains($0.pattern) }).map { hold in
                let gate = RequestGate()
                heldGates.append((hold.pattern, gate))
                return (gate, hold.releaseOnCancel)
            }
            if let failure = failures.first(where: { url.contains($0.key) }) { return (.failure(failure.value), delay, holdConfig) }
            if let exact = routes.last(where: { $0.0 == url }) ?? routes.last(where: { url.contains($0.0) }) {
                return (.success((exact.1, exact.2)), delay, holdConfig)
            }
            return (nil, delay, holdConfig)
        }
    }

    private func end(_ url: String) {
        locked {
            inFlight -= 1
            for pattern in highWaterByPattern.keys where url.contains(pattern) {
                inFlightByPattern[pattern] = max(0, (inFlightByPattern[pattern] ?? 0) - 1)
            }
        }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let urlString = url.absoluteString
        let (outcome, delay, holdConfig) = begin(request)
        defer { end(urlString) }
        if let holdConfig {
            await withTaskCancellationHandler {
                await holdConfig.gate.wait()
            } onCancel: {
                self.recordCancelled(urlString)
                if holdConfig.releaseOnCancel { holdConfig.gate.release() }
            }
        } else if delay > 0 {
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                recordCancelled(urlString)
                throw error
            }
        }
        if Task.isCancelled, holdConfig?.releaseOnCancel != false {
            recordCancelled(urlString)
            throw CancellationError()
        }
        switch outcome {
        case .failure(let error): throw error
        case .success(let (data, status)):
            return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        case nil:
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
    }
}

final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

final class GameBananaClientTests: XCTestCase {
    private var dir: URL!
    private let http = FakeGameBananaHTTP()
    private let clock = TestClock()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("GBClient-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func client() -> GameBananaClient {
        let clock = clock
        return GameBananaClient(http: http, cacheFolder: dir.appendingPathComponent("cache"),
                                userAgent: GameBananaClient.userAgent(version: "0.1.4"), now: { clock.now })
    }

    private let profile = #"{"_idRow": 5, "_sName": "Mod", "_aSubmitter": {"_sName": "A"}}"#

    func testSendsUserAgentAndTimeout() async throws {
        http.serve("Mod/5/ProfilePage", profile)
        _ = try await client().profile(modID: 5)
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Arcane Portal/0.1.4 (macOS; +https://github.com/akinware/arcane-portal)")
        XCTAssertEqual(request.timeoutInterval, 15)
    }

    func testProfileIsCachedForSixHours() async throws {
        http.serve("Mod/5/ProfilePage", profile)
        let first = try await client().profile(modID: 5)
        XCTAssertEqual(first.name, "Mod")
        clock.now += 6 * 3600 - 1
        _ = try await client().profile(modID: 5)
        XCTAssertEqual(http.count("ProfilePage"), 1)
        clock.now += 2
        _ = try await client().profile(modID: 5)
        XCTAssertEqual(http.count("ProfilePage"), 2)
    }

    func testListingIsCachedForever() async throws {
        http.serve("itemid=7&", #"[["romfs/a"]]"#)
        let paths = try await client().archivePaths(fileID: 7)
        XCTAssertEqual(paths, ["romfs/a"])
        clock.now += 365 * 86400
        _ = try await client().archivePaths(fileID: 7)
        XCTAssertEqual(http.count("Core/Item/Data"), 1)
    }

    func testEmptyListingIsAskedAgain() async throws {
        http.serve("itemid=8&", "[]")
        let first = try await client().archivePaths(fileID: 8)
        XCTAssertEqual(first, [])
        http.serve("itemid=8&", #"[["romfs/a"]]"#)
        let second = try await client().archivePaths(fileID: 8)
        XCTAssertEqual(second, ["romfs/a"])
    }

    func testOfflineFallsBackToExpiredCache() async throws {
        http.serve("Mod/5/ProfilePage", profile)
        _ = try await client().profile(modID: 5)
        clock.now += 86400
        http.fail("ProfilePage", URLError(.notConnectedToInternet))
        let cached = try await client().profile(modID: 5)
        XCTAssertEqual(cached.name, "Mod")
        do {
            _ = try await client().profile(modID: 6)
            XCTFail("expected offline")
        } catch {
            XCTAssertEqual(error as? GameBananaError, .offline)
        }
    }

    func testServerErrorIsUnavailable() async throws {
        http.serve("Mod/5/ProfilePage", "busy", status: 503)
        http.serve("Mod/6/ProfilePage", "<html>maintenance</html>")
        for id in [5, 6] {
            do {
                _ = try await client().profile(modID: id)
                XCTFail("expected unavailable")
            } catch {
                XCTAssertEqual(error as? GameBananaError, .unavailable)
            }
        }
        let profiles = dir.appendingPathComponent("cache/profile")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: profiles.path)) ?? [], [])
    }

    func testConcurrencyIsLimited() async throws {
        http.serve("Core/Item/Data", #"[["romfs/a"]]"#)
        http.delayNanoseconds = 30_000_000
        let client = client()
        try await withThrowingTaskGroup(of: [String].self) { group in
            for id in 1...10 { group.addTask { try await client.archivePaths(fileID: id) } }
            for try await _ in group {}
        }
        XCTAssertEqual(http.count("Core/Item/Data"), 10)
        XCTAssertLessThanOrEqual(http.highWater, 4)
        XCTAssertGreaterThan(http.highWater, 1)
    }

    func testSearchGamesByNamesRunsConcurrentlyAndPreservesDeduplicationOrder() async throws {
        http.serve("First%20Name", #"{"_aRecords": [{"_idRow": 1, "_sName": "First"}, {"_idRow": 2, "_sName": "From First"}]}"#)
        http.serve("Second%20Name", #"{"_aRecords": [{"_idRow": 2, "_sName": "From Second"}, {"_idRow": 3, "_sName": "Third"}]}"#)
        http.delay("First%20Name", nanoseconds: 120_000_000)
        http.delay("Second%20Name", nanoseconds: 40_000_000)
        http.trackConcurrency("Util/Search")
        let games = try await client().searchGames(names: ["", "First Name", "Second Name", "Ignored Third"])
        XCTAssertEqual(http.count("Util/Search"), 2)
        XCTAssertEqual(http.highWater(for: "Util/Search"), 2)
        XCTAssertEqual(games.map(\.id), [1, 2, 3])
        XCTAssertEqual(games[1].name, "From First")
    }

    func testCancelledArchiveProbeDoesNotCacheStaleResponseAndSkipsQueuedWaiter() async throws {
        defer { http.releaseAll() }
        http.serve("itemid=1&", #"[["romfs/a.bin"]]"#)
        http.serve("itemid=2&", #"[["romfs/b.bin"]]"#)
        http.hold("itemid=1&", releaseOnCancel: false)
        let clock = self.clock
        let singleSlotClient = GameBananaClient(
            http: http, cacheFolder: dir.appendingPathComponent("cache"),
            userAgent: GameBananaClient.userAgent(version: "0.1.4"),
            now: { clock.now }, maxConcurrent: 1
        )
        let active = Task { try await singleSlotClient.archivePaths(fileID: 1) }
        await http.waitForRequests("itemid=1&")
        let queued = Task { try await singleSlotClient.archivePaths(fileID: 2) }
        try? await Task.sleep(nanoseconds: 30_000_000)

        queued.cancel()
        active.cancel()
        await http.waitForCancelled("itemid=1&")
        http.release("itemid=1&")

        do {
            _ = try await active.value
            XCTFail("expected CancellationError for active request")
        } catch is CancellationError {}
        do {
            _ = try await queued.value
            XCTFail("expected CancellationError for queued request")
        } catch is CancellationError {}

        XCTAssertEqual(http.count("itemid=2&"), 0, "a waiter cancelled while queued in GameBananaGate must not fire HTTP")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("cache/listing/1.json").path),
                       "a stale HTTP response arriving after cancellation must not be cached")
    }

    func testImageCacheRefusesUntrustedHost() async throws {
        let images = GameBananaImageCache(http: http, folder: dir.appendingPathComponent("images"),
                                          userAgent: GameBananaClient.userAgent(version: "0.1.4"))
        let bad = await images.file(for: URL(string: "https://example.com/a.jpg")!)
        XCTAssertNil(bad)
        XCTAssertEqual(http.requests.count, 0)
        http.serve("images.gamebanana.com", "jpegbytes")
        let url = URL(string: "https://images.gamebanana.com/img/ss/mods/530-90_x.jpg")!
        let fetched = await images.file(for: url)
        let file = try XCTUnwrap(fetched)
        XCTAssertEqual(try Data(contentsOf: file), Data("jpegbytes".utf8))
        XCTAssertEqual(file.pathExtension, "jpg")
        _ = await images.file(for: url)
        XCTAssertEqual(http.requests.count, 1)
    }
}
