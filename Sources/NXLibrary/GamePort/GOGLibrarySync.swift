import Foundation
import GamePortKit

/// Extends `GOGStorefront` with owned Windows library sync, `gogdl` OAuth token refresh,
/// account display name lookup, and on-disk library metadata caching so offline launches
/// still show previously synced titles.
extension GOGStorefront {
    static let clientID = "46899977096215655"

    private struct CachedLibrary: Codable, Sendable {
        let account: String?
        let games: [StorefrontGame]
        let updatedAt: Date
    }

    private final class SyncHTTPBox: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    var libraryCacheURL: URL {
        toolDir.appendingPathComponent("library-cache.json")
    }

    /// Removes the on-disk cached GOG library metadata (called alongside `signOut()`).
    func clearLibraryCache() {
        try? FileManager.default.removeItem(at: libraryCacheURL)
    }

    /// Returns the signed-in GOG account's display name, refreshing expired OAuth tokens via `gogdl`
    /// and falling back to the cached account name when offline.
    func accountDisplayName() -> String? {
        guard isInstalled, isSignedIn else { return nil }
        if let url = URL(string: "https://menu.gog.com/v1/account/basic"),
           let data = try? authenticatedGet(url: url),
           let username = Self.parseAccountJSON(data) {
            if let cached = loadLibraryCache() {
                saveLibraryCache(games: cached.games, account: username)
            } else {
                saveLibraryCache(games: listInstalled(), account: username)
            }
            return username
        }
        return loadLibraryCache()?.account
    }

    /// Lists owned & installed Windows GOG titles, matching `EpicStorefront.listGames(includeUninstalled:)`.
    /// Refreshes expired OAuth tokens through `gogdl` and caches library metadata on disk for offline launches.
    func listGames(includeUninstalled: Bool = true) throws -> [StorefrontGame] {
        guard isInstalled else { return [] }
        let installed = listInstalled()
        if !includeUninstalled || !isSignedIn {
            return installed
        }
        do {
            let remote = try fetchOwnedWindowsGames()
            let merged = Self.mergeLibraryGames(remote, installed: installed)
            saveLibraryCache(games: merged, account: loadLibraryCache()?.account)
            return merged
        } catch {
            if let cached = loadLibraryCache() {
                return Self.mergeLibraryGames(cached.games, installed: installed)
            }
            throw error
        }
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

    func loadLibraryCache() -> (games: [StorefrontGame], account: String?)? {
        guard let data = try? Data(contentsOf: libraryCacheURL),
              let cached = try? JSONDecoder().decode(CachedLibrary.self, from: data) else {
            return nil
        }
        return (cached.games, cached.account)
    }

    func saveLibraryCache(games: [StorefrontGame], account: String?) {
        do {
            try paths.ensure(toolDir)
            let payload = CachedLibrary(account: account, games: games, updatedAt: Date())
            let data = try JSONEncoder().encode(payload)
            try data.write(to: libraryCacheURL, options: .atomic)
        } catch {
            // Caching is best-effort; never fail a live sync if disk write fails.
        }
    }

    /// Parses `access_token` and expiry status from `gogdl`'s `auth.json` or `gogdl auth` stdout.
    static func parseAuthToken(from data: Data, now: Date = Date()) -> (accessToken: String, isExpired: Bool)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let entry: [String: Any]
        if let nested = root[clientID] as? [String: Any] {
            entry = nested
        } else if root["access_token"] is String {
            entry = root
        } else if let firstNested = root.values.first(where: { ($0 as? [String: Any])?["access_token"] is String }) as? [String: Any] {
            entry = firstNested
        } else {
            return nil
        }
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

    static func parseAccountJSON(_ data: Data) -> String? {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let name = (dict["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return nil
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
