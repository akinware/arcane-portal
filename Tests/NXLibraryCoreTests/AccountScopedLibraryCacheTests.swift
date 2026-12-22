import Foundation
import XCTest
@testable import NXLibraryCore

final class AccountScopedLibraryCacheTests: XCTestCase {
    private struct SyntheticGame: Codable, Sendable, Equatable {
        let id: String
        let title: String
    }

    private final class SyntheticCredentialStore: @unchecked Sendable {
        private let lock = NSLock()
        private var currentID: String?

        init(accountID: String? = nil) {
            self.currentID = accountID
        }

        var accountID: String? {
            get {
                lock.lock()
                defer { lock.unlock() }
                return currentID
            }
            set {
                lock.lock()
                currentID = newValue
                lock.unlock()
            }
        }
    }

    private func makeTempCacheURL() throws -> (dir: URL, cacheURL: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arcane-gog-cache-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("library-cache.json"))
    }

    func testPublishAndValidOfflineReadForSameAccountWithinTTL() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A")
        let gamesA = [SyntheticGame(id: "1207658924", title: "The Witcher 3")]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let gen = cache.beginRefreshGeneration()
        let published = cache.publishIfCurrent(
            expectedGeneration: gen,
            accountID: "synthetic-gog-account-A",
            accountDisplayName: "alice-gog",
            games: gamesA,
            to: cacheURL,
            ttl: 3600,
            now: { t0 },
            isCurrentAccount: { creds.accountID }
        )
        XCTAssertTrue(published)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))

        let loaded = cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 3600,
            now: t0.addingTimeInterval(1800)
        )
        XCTAssertEqual(loaded?.accountID, "synthetic-gog-account-A")
        XCTAssertEqual(loaded?.accountDisplayName, "alice-gog")
        XCTAssertEqual(loaded?.games, gamesA)
    }

    func testDelayedAccountAResponseAfterSignOutCannotRepopulateDiskCache() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A")
        let gamesA = [SyntheticGame(id: "1207658924", title: "The Witcher 3")]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Account A starts an in-flight refresh.
        let genA = cache.beginRefreshGeneration()

        // User signs out before Account A's network call returns.
        cache.signOutAndClear(at: cacheURL) {
            creds.accountID = nil
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))

        // Delayed Account A response attempts to publish to library-cache.json.
        let published = cache.publishIfCurrent(
            expectedGeneration: genA,
            accountID: "synthetic-gog-account-A",
            accountDisplayName: "alice-gog",
            games: gamesA,
            to: cacheURL,
            ttl: 3600,
            now: { t0 },
            isCurrentAccount: { creds.accountID }
        )
        XCTAssertFalse(published)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))
    }

    func testDelayedAccountAResponseAfterSwitchingToAccountBDoesNotLeakIntoAccountBOfflineRead() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A")
        let gamesA = [SyntheticGame(id: "1207658924", title: "Account A Exclusive")]
        let gamesB = [SyntheticGame(id: "1423049311", title: "Account B Exclusive")]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Account A starts a slow refresh.
        let genA = cache.beginRefreshGeneration()

        // 2. Sign out Account A (clears credentials + cache file and advances generation).
        cache.signOutAndClear(at: cacheURL) {
            creds.accountID = nil
        }

        // 3. Sign in synthetic Account B.
        creds.accountID = "synthetic-gog-account-B"
        cache.clearAndInvalidate(at: cacheURL)

        // 4. Delayed Account A response arrives after Account B is signed in.
        let stalePublished = cache.publishIfCurrent(
            expectedGeneration: genA,
            accountID: "synthetic-gog-account-A",
            accountDisplayName: "alice-gog",
            games: gamesA,
            to: cacheURL,
            ttl: 3600,
            now: { t0 },
            isCurrentAccount: { creds.accountID }
        )
        XCTAssertFalse(stalePublished)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))

        // 5. Account B performs an offline refresh: must NOT fall back to Account A's library.
        let genBOffline = cache.beginRefreshGeneration()
        let offlineB = cache.loadValidCacheIfCurrent(
            expectedGeneration: genBOffline,
            from: cacheURL,
            expectedAccountID: creds.accountID,
            maxAge: 3600,
            now: t0.addingTimeInterval(60)
        )
        XCTAssertNil(offlineB)

        // 6. Account B later syncs online and can read its own cached library offline.
        let genBOnline = cache.beginRefreshGeneration()
        let publishedB = cache.publishIfCurrent(
            expectedGeneration: genBOnline,
            accountID: "synthetic-gog-account-B",
            accountDisplayName: "bob-gog",
            games: gamesB,
            to: cacheURL,
            ttl: 3600,
            now: { t0.addingTimeInterval(120) },
            isCurrentAccount: { creds.accountID }
        )
        XCTAssertTrue(publishedB)

        let loadedB = cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-B",
            maxAge: 3600,
            now: t0.addingTimeInterval(180)
        )
        XCTAssertEqual(loadedB?.accountID, "synthetic-gog-account-B")
        XCTAssertEqual(loadedB?.accountDisplayName, "bob-gog")
        XCTAssertEqual(loadedB?.games, gamesB)
    }

    func testOfflineReadRejectsDifferentAccountAndMissingAccountID() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A")
        let gamesA = [SyntheticGame(id: "1207658924", title: "The Witcher 3")]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let genA = cache.beginRefreshGeneration()
        XCTAssertTrue(cache.publishIfCurrent(
            expectedGeneration: genA,
            accountID: "synthetic-gog-account-A",
            accountDisplayName: "alice-gog",
            games: gamesA,
            to: cacheURL,
            ttl: 3600,
            now: { t0 },
            isCurrentAccount: { creds.accountID }
        ))

        // Different account ID is rejected even though the file on disk is fresh.
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-B",
            maxAge: 3600,
            now: t0.addingTimeInterval(10)
        ))

        // Missing or blank account ID is rejected.
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: nil,
            maxAge: 3600,
            now: t0.addingTimeInterval(10)
        ))
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "   ",
            maxAge: 3600,
            now: t0.addingTimeInterval(10)
        ))
    }

    func testOfflineReadValidatesExpiryMaxAgeLegacySchemaAndClockSkew() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A")
        let gamesA = [SyntheticGame(id: "1207658924", title: "The Witcher 3")]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let genA = cache.beginRefreshGeneration()
        XCTAssertTrue(cache.publishIfCurrent(
            expectedGeneration: genA,
            accountID: "synthetic-gog-account-A",
            accountDisplayName: "alice-gog",
            games: gamesA,
            to: cacheURL,
            ttl: 3600,
            now: { t0 },
            isCurrentAccount: { creds.accountID }
        ))

        // Valid 1 second before expiry.
        XCTAssertNotNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 3600,
            now: t0.addingTimeInterval(3599)
        ))

        // Rejected at exact expiry and after expiry.
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 3600,
            now: t0.addingTimeInterval(3600)
        ))
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 3600,
            now: t0.addingTimeInterval(3601)
        ))

        // Rejected when older than caller's maxAge even if before expiresAt.
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 600,
            now: t0.addingTimeInterval(1200)
        ))

        // Rejected if updatedAt is far in the future beyond clock skew tolerance.
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 3600,
            now: t0.addingTimeInterval(-600)
        ))

        // Legacy unversioned library-cache.json without accountID/expiresAt is rejected.
        let legacyJSON = #"{"account":"alice-gog","games":[{"id":"1207658924","title":"The Witcher 3"}],"updatedAt":1800000000}"#
        try Data(legacyJSON.utf8).write(to: cacheURL, options: .atomic)
        XCTAssertNil(cache.loadValidCache(
            from: cacheURL,
            expectedAccountID: "synthetic-gog-account-A",
            maxAge: 3600,
            now: t0.addingTimeInterval(10)
        ))
    }

    func testPublishRejectsExternalCredentialSwapEvenWithMatchingGeneration() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A")
        let gamesA = [SyntheticGame(id: "1207658924", title: "The Witcher 3")]

        let gen = cache.beginRefreshGeneration()
        // Credentials swapped externally to Account B without advancing generation.
        creds.accountID = "synthetic-gog-account-B"

        let published = cache.publishIfCurrent(
            expectedGeneration: gen,
            accountID: "synthetic-gog-account-A",
            accountDisplayName: "alice-gog",
            games: gamesA,
            to: cacheURL,
            ttl: 3600,
            isCurrentAccount: { creds.accountID }
        )
        XCTAssertFalse(published)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))
    }

    func testConcurrentDelayedAccountAPublishRacesWithSignOutAndAccountBSwitch() throws {
        let (dir, cacheURL) = try makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AccountScopedLibraryCache<SyntheticGame>()
        let gamesA = [SyntheticGame(id: "1207658924", title: "Account A Game")]
        let queue = DispatchQueue(label: "com.arcaneportal.test.gog-cache-race", attributes: .concurrent)

        for iteration in 0..<50 {
            let creds = SyntheticCredentialStore(accountID: "synthetic-gog-account-A-\(iteration)")
            let accountB = "synthetic-gog-account-B-\(iteration)"
            let genA = cache.beginRefreshGeneration()
            let group = DispatchGroup()

            group.enter()
            queue.async {
                _ = cache.publishIfCurrent(
                    expectedGeneration: genA,
                    accountID: "synthetic-gog-account-A-\(iteration)",
                    accountDisplayName: "alice-gog",
                    games: gamesA,
                    to: cacheURL,
                    ttl: 3600,
                    isCurrentAccount: { creds.accountID }
                )
                group.leave()
            }

            group.enter()
            queue.async {
                cache.signOutAndClear(at: cacheURL) {
                    creds.accountID = nil
                }
                creds.accountID = accountB
                cache.clearAndInvalidate(at: cacheURL)
                group.leave()
            }

            group.wait()

            // After sign-out + switch to Account B, Account B's offline read must NEVER see Account A.
            let offlineB = cache.loadValidCache(
                from: cacheURL,
                expectedAccountID: accountB,
                maxAge: 3600
            )
            XCTAssertNil(offlineB, "Iteration \(iteration): Account B offline read must not see Account A cache")
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: cacheURL.path),
                "Iteration \(iteration): Delayed Account A publish must not leave cache file after sign-out/switch"
            )
        }
    }
}
