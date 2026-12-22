import Foundation
import GamePortKit
import NXLibraryCore

/// Result of a generation-scoped GOG library synchronization pass.
enum GOGLibrarySyncResult: Sendable, Equatable {
    case synced(account: String?, games: [StorefrontGame])
    case stale
}

/// Process-wide registry mapping each standardized `library-cache.json` path to a single
/// serialized `AccountScopedLibraryCache` instance so all `GOGStorefront` value copies
/// targeting the same folder share the same lock and account generation.
private final class GOGLibraryCacheRegistry: @unchecked Sendable {
    static let shared = GOGLibraryCacheRegistry()

    private let lock = NSLock()
    private var caches: [String: AccountScopedLibraryCache<StorefrontGame>] = [:]

    func cache(for url: URL) -> AccountScopedLibraryCache<StorefrontGame> {
        let key = url.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        if let existing = caches[key] {
            return existing
        }
        let created = AccountScopedLibraryCache<StorefrontGame>()
        caches[key] = created
        return created
    }
}

/// Extends `GOGStorefront` with owned Windows library sync, `gogdl` OAuth token refresh,
/// account display name lookup, and generation-serialized, account-scoped on-disk library
/// caching so offline launches only show fresh titles belonging to the signed-in account.
extension GOGStorefront {
    static let clientID = "46899977096215655"

    private final class SyncHTTPBox: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    var libraryCacheURL: URL {
        toolDir.appendingPathComponent("library-cache.json")
    }

    var libraryCache: AccountScopedLibraryCache<StorefrontGame> {
        GOGLibraryCacheRegistry.shared.cache(for: libraryCacheURL)
    }

    /// Advances and returns a new serialized account/cache generation for an upcoming sync.
    @discardableResult
    func beginLibraryRefreshGeneration() -> UInt64 {
        libraryCache.beginRefreshGeneration()
    }

    /// Invalidates all in-flight GOG cache publications without deleting disk files
    /// (e.g. when switching storage roots or cancelling pending refreshes).
    @discardableResult
    func invalidateLibraryCacheGeneration() -> UInt64 {
        libraryCache.invalidateGeneration()
    }

    /// Atomically invalidates in-flight refreshes and removes the on-disk cached GOG library.
    @discardableResult
    func invalidateLibraryCache() -> UInt64 {
        libraryCache.clearAndInvalidate(at: libraryCacheURL)
    }

    /// Removes the on-disk cached GOG library metadata and invalidates in-flight writes.
    func clearLibraryCache() {
        _ = invalidateLibraryCache()
    }

    /// Atomically advances the cache generation, deletes GOG credentials (`auth.json`),
    /// and deletes `library-cache.json` inside the same critical section as cache publication.
    @discardableResult
    func signOutAndClearCache() -> UInt64 {
        libraryCache.signOutAndClear(at: libraryCacheURL) {
            self.signOut()
        }
    }

    /// Reads the stable GOG account ID (`user_id`) from `auth.json` on disk.
    func currentAccountID() -> String? {
        guard let data = try? Data(contentsOf: authConfigURL) else { return nil }
        return Self.parseAccountID(from: data)
    }

    /// Performs a full GOG account + library sync off the main actor.
    ///
    /// Network fetches never write directly to disk. Publication to `library-cache.json`
    /// is serialized against `signOutAndClearCache()` via `expectedGeneration` and live
    /// `currentAccountID()` validation. Offline fallback requires a matching stable account ID
    /// and an unexpired cache record.
    func syncLibrary(
        expectedGeneration: UInt64,
        ttl: TimeInterval = AccountScopedLibraryCache<StorefrontGame>.defaultTTL,
        now: () -> Date = Date.init
    ) -> GOGLibrarySyncResult {
        guard libraryCache.currentGeneration() == expectedGeneration else { return .stale }
        guard isInstalled else { return .synced(account: nil, games: []) }
        let installed = listInstalled()
        guard isSignedIn else { return .synced(account: nil, games: installed) }

        let startingAccountID = currentAccountID()
        let accountInfo = fetchRemoteAccountInfo()

        guard !Task.isCancelled,
              libraryCache.currentGeneration() == expectedGeneration else {
            return .stale
        }

        do {
            let remote = try fetchOwnedWindowsGames()
            guard !Task.isCancelled,
                  libraryCache.currentGeneration() == expectedGeneration else {
                return .stale
            }

            let liveAccountID = currentAccountID()
            if let startingAccountID, let liveAccountID, startingAccountID != liveAccountID {
                return .stale
            }
            if let remoteAccountID = accountInfo?.accountID, let liveAccountID, remoteAccountID != liveAccountID {
                return .stale
            }

            let merged = Self.mergeLibraryGames(remote, installed: installed)
            if let resolvedAccountID = liveAccountID ?? startingAccountID ?? accountInfo?.accountID,
               !resolvedAccountID.isEmpty {
                _ = libraryCache.publishIfCurrent(
                    expectedGeneration: expectedGeneration,
                    accountID: resolvedAccountID,
                    accountDisplayName: accountInfo?.username,
                    games: merged,
                    to: libraryCacheURL,
                    ttl: ttl,
                    now: now,
                    isCurrentAccount: { self.currentAccountID() }
                )
                guard libraryCache.currentGeneration() == expectedGeneration,
                      self.currentAccountID() == resolvedAccountID else {
                    return .stale
                }
            } else {
                guard libraryCache.currentGeneration() == expectedGeneration,
                      isSignedIn else {
                    return .stale
                }
            }
            return .synced(account: accountInfo?.username, games: merged)
        } catch {
            guard !Task.isCancelled,
                  libraryCache.currentGeneration() == expectedGeneration else {
                return .stale
            }
            let liveAccountID = currentAccountID()
            if let startingAccountID, let liveAccountID, startingAccountID != liveAccountID {
                return .stale
            }
            if let cached = libraryCache.loadValidCacheIfCurrent(
                expectedGeneration: expectedGeneration,
                from: libraryCacheURL,
                expectedAccountID: liveAccountID,
                maxAge: ttl,
                now: now()
            ) {
                let merged = Self.mergeLibraryGames(cached.games, installed: installed)
                return .synced(
                    account: accountInfo?.username ?? cached.accountDisplayName,
                    games: merged
                )
            }
            guard libraryCache.currentGeneration() == expectedGeneration else {
                return .stale
            }
            return .synced(account: accountInfo?.username, games: installed)
        }
    }

    /// Returns the signed-in GOG account's display name without writing to disk,
    /// falling back to the validated account-scoped cache when offline.
    func accountDisplayName(now: Date = Date()) -> String? {
        guard isInstalled, isSignedIn else { return nil }
        if let info = fetchRemoteAccountInfo(), let username = info.username {
            return username
        }
        return loadLibraryCache(now: now)?.accountDisplayName
    }

    /// Lists owned & installed Windows GOG titles without unguarded disk writes,
    /// falling back to the validated account-scoped cache when offline.
    func listGames(includeUninstalled: Bool = true, now: Date = Date()) throws -> [StorefrontGame] {
        guard isInstalled else { return [] }
        let installed = listInstalled()
        if !includeUninstalled || !isSignedIn {
            return installed
        }
        do {
            let remote = try fetchOwnedWindowsGames()
            return Self.mergeLibraryGames(remote, installed: installed)
        } catch {
            if let cached = loadLibraryCache(now: now) {
                return Self.mergeLibraryGames(cached.games, installed: installed)
            }
            throw error
        }
    }

    /// Loads the on-disk library cache only if it matches the currently signed-in account ID
    /// and has not expired.
    func loadLibraryCache(
        maxAge: TimeInterval = AccountScopedLibraryCache<StorefrontGame>.defaultTTL,
        now: Date = Date()
    ) -> AccountScopedLibraryCache<StorefrontGame>.Record? {
        libraryCache.loadValidCache(
            from: libraryCacheURL,
            expectedAccountID: currentAccountID(),
            maxAge: maxAge,
            now: now
        )
    }

    private func fetchRemoteAccountInfo() -> (accountID: String?, username: String?)? {
        guard let url = URL(string: "https://menu.gog.com/v1/account/basic"),
              let data = try? authenticatedGet(url: url) else {
            return nil
        }
        return Self.parseAccountInfo(data)
    }

    /// Reads the current OAuth access token, running `gogdl auth` to refresh when expired or forced.
    private func validAccessToken(forceRefresh: Bool = false) throws -> String {
        guard isInstalled else { throw GamePortError.missing("gogdl is not installed") }
        guard isSignedIn else { throw GamePortError.missing("Sign in to GOG first") }
        if !forceRefresh,
           let data = try? Data(contentsOf: authConfigURL),
           let parsed = Self.parseAuthToken(from: data),
           !parsed.isExpired {
            return parsed.accessToken
        }
        let res = try Shell.run(binaryURL.path, ["--auth-config-path", authConfigURL.path, "auth"])
        if let data = try? Data(contentsOf: authConfigURL),
           let parsed = Self.parseAuthToken(from: data) {
            return parsed.accessToken
        }
        if let parsed = Self.parseAuthToken(from: Data(res.output.utf8)) {
            return parsed.accessToken
        }
        throw GamePortError.invalid("gogdl did not return a valid GOG access token")
    }

    /// Performs an authenticated HTTPS GET, refreshing the OAuth token via `gogdl` once on HTTP 401.
    private func authenticatedGet(url: URL) throws -> Data {
        let token = try validAccessToken(forceRefresh: false)
        let first = try syncHTTPGet(url: url, bearerToken: token)
        if (200..<300).contains(first.statusCode) {
            return first.data
        }
        if first.statusCode == 401 {
            let refreshed = try validAccessToken(forceRefresh: true)
            let retry = try syncHTTPGet(url: url, bearerToken: refreshed)
            if (200..<300).contains(retry.statusCode) {
                return retry.data
            }
            throw GamePortError.invalid("GOG API returned HTTP \(retry.statusCode)")
        }
        throw GamePortError.invalid("GOG API returned HTTP \(first.statusCode)")
    }

    private func syncHTTPGet(url: URL, bearerToken: String) throws -> (data: Data, statusCode: Int) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("\(Brand.displayName)/1", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        let box = SyncHTTPBox()
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            throw GamePortError.invalid("GOG library request timed out")
        }
        if let error = box.error {
            throw error
        }
        guard let http = box.response as? HTTPURLResponse, let data = box.data else {
            throw GamePortError.invalid("GOG API returned an empty response")
        }
        return (data, http.statusCode)
    }

    private func fetchOwnedWindowsGames() throws -> [StorefrontGame] {
        var all: [StorefrontGame] = []
        var page = 1
        var totalPages = 1
        let maxPages = 50
        while page <= totalPages && page <= maxPages {
            guard let url = URL(string: "https://embed.gog.com/account/getFilteredProducts?mediaType=1&page=\(page)&sortBy=title") else {
                break
            }
            let data = try authenticatedGet(url: url)
            let parsed = try Self.parseFilteredProductsPage(data)
            all.append(contentsOf: parsed.games)
            totalPages = parsed.totalPages
            page += 1
        }
        return all
    }

    private static func stringIdentifier(from value: Any?) -> String? {
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            let str = num.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        }
        return nil
    }

    private static func authEntry(from data: Data) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let nested = root[clientID] as? [String: Any] {
            return nested
        }
        if root["access_token"] is String || root["user_id"] != nil || root["userId"] != nil {
            return root
        }
        return root.values.first(where: {
            guard let dict = $0 as? [String: Any] else { return false }
            return dict["access_token"] is String || dict["user_id"] != nil || dict["userId"] != nil
        }) as? [String: Any]
    }

    /// Parses the stable GOG `user_id` from `gogdl`'s `auth.json` or `gogdl auth` stdout.
    static func parseAccountID(from data: Data) -> String? {
        guard let entry = authEntry(from: data) else { return nil }
        return stringIdentifier(from: entry["user_id"])
            ?? stringIdentifier(from: entry["userId"])
            ?? stringIdentifier(from: entry["account_id"])
    }

    /// Parses `access_token` and expiry status from `gogdl`'s `auth.json` or `gogdl auth` stdout.
    static func parseAuthToken(from data: Data, now: Date = Date()) -> (accessToken: String, isExpired: Bool)? {
        guard let entry = authEntry(from: data) else { return nil }
        guard let token = entry["access_token"] as? String, !token.isEmpty else { return nil }
        let loginTime = (entry["loginTime"] as? NSNumber)?.doubleValue
            ?? (entry["loginTime"] as? String).flatMap(Double.init)
        let expiresIn = (entry["expires_in"] as? NSNumber)?.doubleValue
            ?? (entry["expires_in"] as? String).flatMap(Double.init)
        let isExpired: Bool
        if let loginTime, let expiresIn {
            // Refresh 5 minutes before actual expiry to avoid mid-request expiration.
            isExpired = (loginTime + expiresIn - 300) <= now.timeIntervalSince1970
        } else {
            isExpired = true
        }
        return (token, isExpired)
    }

    static func parseAccountInfo(_ data: Data) -> (accountID: String?, username: String?)? {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let username = (dict["username"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let accountID = stringIdentifier(from: dict["userId"])
            ?? stringIdentifier(from: dict["user_id"])
            ?? stringIdentifier(from: dict["galaxyUserId"])
        if accountID == nil && username == nil {
            return nil
        }
        return (accountID, username)
    }

    static func parseAccountJSON(_ data: Data) -> String? {
        parseAccountInfo(data)?.username
    }

    static func normalizeArtworkURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("//") {
            value = "https:" + value
        } else if value.hasPrefix("http://") {
            value = "https://" + value.dropFirst("http://".count)
        }
        let lower = value.lowercased()
        let hasImageExtension = lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
            || lower.hasSuffix(".png") || lower.hasSuffix(".webp")
        if !hasImageExtension {
            value += "_product_tile_256.jpg"
        }
        return URL(string: value)
    }

    static func parseFilteredProductsPage(_ data: Data) throws -> (games: [StorefrontGame], totalPages: Int) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GamePortError.invalid("GOG library response was not a JSON object")
        }
        let totalPages = (root["totalPages"] as? NSNumber)?.intValue ?? 0
        let products = root["products"] as? [[String: Any]] ?? []
        var games: [StorefrontGame] = []
        for product in products {
            if let worksOn = product["worksOn"] as? [String: Any],
               let windows = worksOn["Windows"] as? Bool,
               !windows {
                continue
            }
            let appID: String
            if let num = product["id"] as? NSNumber {
                appID = num.stringValue
            } else if let str = product["id"] as? String, !str.isEmpty {
                appID = str
            } else {
                continue
            }
            let title = ((product["title"] as? String) ?? appID).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawArt = (product["boxArtImage"] as? String)
                ?? (product["coverVertical"] as? String)
                ?? (product["image"] as? String)
            games.append(StorefrontGame(
                store: .gog,
                appID: appID,
                title: title.isEmpty ? appID : title,
                installPath: nil,
                executableRelativePath: nil,
                version: nil,
                artworkURL: normalizeArtworkURL(rawArt),
                sizeBytes: nil
            ))
        }
        return (games, totalPages)
    }

    /// Merges remote owned GOG games with locally installed GOG games, deduplicating by `appID`,
    /// preserving local install paths/executables while attaching remote artwork URLs, and sorting
    /// installed titles first.
    static func mergeLibraryGames(_ remoteGames: [StorefrontGame], installed: [StorefrontGame]) -> [StorefrontGame] {
        let installedByID = Dictionary(installed.map { ($0.appID, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var merged: [StorefrontGame] = []

        for remote in remoteGames {
            guard seen.insert(remote.appID).inserted else { continue }
            if let inst = installedByID[remote.appID] {
                merged.append(StorefrontGame(
                    store: .gog,
                    appID: remote.appID,
                    title: remote.title.isEmpty ? inst.title : remote.title,
                    installPath: inst.installPath,
                    executableRelativePath: inst.executableRelativePath,
                    version: inst.version,
                    artworkURL: remote.artworkURL ?? inst.artworkURL,
                    sizeBytes: inst.sizeBytes
                ))
            } else {
                merged.append(StorefrontGame(
                    store: .gog,
                    appID: remote.appID,
                    title: remote.title,
                    installPath: nil,
                    executableRelativePath: nil,
                    version: nil,
                    artworkURL: remote.artworkURL,
                    sizeBytes: nil
                ))
            }
        }

        for inst in installed where seen.insert(inst.appID).inserted {
            merged.append(inst)
        }

        return merged.sorted {
            if $0.isInstalled != $1.isInstalled { return $0.isInstalled }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }
}
