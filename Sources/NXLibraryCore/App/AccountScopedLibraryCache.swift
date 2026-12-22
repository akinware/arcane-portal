import Foundation

/// Thread-safe, generation-serialized on-disk cache for account-scoped storefront libraries.
///
/// Serializes cache publication, sign-out credential/cache clearing, and offline reads behind
/// a single lock and monotonic `accountGeneration` counter so a delayed network response from
/// Account A can never repopulate the shared cache file after sign-out or switching to Account B.
/// Offline reads require both a matching stable `accountID` and an unexpired, fresh timestamp.
public final class AccountScopedLibraryCache<Item: Codable & Sendable & Equatable>: @unchecked Sendable {
    public struct Record: Codable, Sendable, Equatable {
        public static var currentSchemaVersion: Int { 2 }

        public let schemaVersion: Int
        public let accountID: String
        public let accountDisplayName: String?
        public let games: [Item]
        public let updatedAt: Date
        public let expiresAt: Date

        public init(
            schemaVersion: Int = Self.currentSchemaVersion,
            accountID: String,
            accountDisplayName: String?,
            games: [Item],
            updatedAt: Date,
            expiresAt: Date
        ) {
            self.schemaVersion = schemaVersion
            self.accountID = accountID
            self.accountDisplayName = accountDisplayName
            self.games = games
            self.updatedAt = updatedAt
            self.expiresAt = expiresAt
        }
    }

    /// Default offline cache lifetime (7 days).
    public static var defaultTTL: TimeInterval { 7 * 24 * 60 * 60 }

    /// Maximum allowed forward clock skew on `updatedAt` before rejecting a cached record (5 minutes).
    public static var maxClockSkewTolerance: TimeInterval { 300 }

    private let lock = NSLock()
    private var generation: UInt64 = 0

    public init() {}

    /// Returns the current serialized account/cache generation.
    public func currentGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// Advances and returns a new generation for a refresh attempt, superseding any earlier
    /// in-flight refresh so stale responses cannot overwrite fresher disk state.
    @discardableResult
    public func beginRefreshGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    /// Invalidates all in-flight refreshes without deleting files on disk (for example when
    /// switching storage roots or cancelling pending refreshes).
    @discardableResult
    public func invalidateGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    /// Atomically advances the generation and deletes `cacheURL` on disk so no in-flight refresh
    /// started before this call can repopulate the file.
    @discardableResult
    public func clearAndInvalidate(at cacheURL: URL) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        try? FileManager.default.removeItem(at: cacheURL)
        return generation
    }

    /// Atomically advances the generation, removes credentials via `removeCredentials`, and
    /// deletes `cacheURL` on disk inside the same critical section as `publishIfCurrent`.
    @discardableResult
    public func signOutAndClear(at cacheURL: URL, removeCredentials: () -> Void) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        removeCredentials()
        try? FileManager.default.removeItem(at: cacheURL)
        return generation
    }

    /// Publishes an account-scoped library snapshot to `cacheURL` only if `expectedGeneration`
    /// is still current AND `isCurrentAccount()` returns the exact same non-empty `accountID`.
    ///
    /// Returns `true` if the cache file was written, or `false` if the write was rejected as stale,
    /// mismatched, invalid, or failed to write.
    @discardableResult
    public func publishIfCurrent(
        expectedGeneration: UInt64,
        accountID: String,
        accountDisplayName: String?,
        games: [Item],
        to cacheURL: URL,
        ttl: TimeInterval = defaultTTL,
        now: () -> Date = Date.init,
        isCurrentAccount: () -> String?
    ) -> Bool {
        let normalizedID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedID.isEmpty, ttl > 0 else { return false }

        lock.lock()
        defer { lock.unlock() }

        guard generation == expectedGeneration else { return false }
        let liveAccountID = isCurrentAccount()?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard liveAccountID == normalizedID else { return false }

        let timestamp = now()
        let record = Record(
            schemaVersion: Record.currentSchemaVersion,
            accountID: normalizedID,
            accountDisplayName: accountDisplayName,
            games: games,
            updatedAt: timestamp,
            expiresAt: timestamp.addingTimeInterval(ttl)
        )
        do {
            try FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(record)
            try data.write(to: cacheURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Loads `cacheURL` only if it matches the current schema, belongs to the non-empty
    /// `expectedAccountID`, has not expired, and is within `maxAge` of `now`.
    public func loadValidCache(
        from cacheURL: URL,
        expectedAccountID: String?,
        maxAge: TimeInterval = defaultTTL,
        now: Date = Date()
    ) -> Record? {
        lock.lock()
        defer { lock.unlock() }
        return unlockedLoadValidCache(
            from: cacheURL,
            expectedAccountID: expectedAccountID,
            maxAge: maxAge,
            now: now
        )
    }

    /// Generation-checked offline cache read: returns `nil` if `expectedGeneration` has been
    /// invalidated (e.g. by sign-out or account switch) or if scope/freshness validation fails.
    public func loadValidCacheIfCurrent(
        expectedGeneration: UInt64,
        from cacheURL: URL,
        expectedAccountID: String?,
        maxAge: TimeInterval = defaultTTL,
        now: Date = Date()
    ) -> Record? {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return nil }
        return unlockedLoadValidCache(
            from: cacheURL,
            expectedAccountID: expectedAccountID,
            maxAge: maxAge,
            now: now
        )
    }

    private func unlockedLoadValidCache(
        from cacheURL: URL,
        expectedAccountID: String?,
        maxAge: TimeInterval,
        now: Date
    ) -> Record? {
        guard maxAge > 0,
              let expected = expectedAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expected.isEmpty else {
            return nil
        }
        guard let data = try? Data(contentsOf: cacheURL),
              let record = try? JSONDecoder().decode(Record.self, from: data) else {
            return nil
        }
        guard record.schemaVersion == Record.currentSchemaVersion else { return nil }
        guard record.accountID == expected else { return nil }
        guard record.expiresAt > record.updatedAt else { return nil }
        guard now < record.expiresAt else { return nil }
        guard record.updatedAt <= now.addingTimeInterval(Self.maxClockSkewTolerance) else { return nil }
        guard now.timeIntervalSince(record.updatedAt) <= maxAge else { return nil }
        return record
    }
}
