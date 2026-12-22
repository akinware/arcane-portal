import CryptoKit
import Foundation

/// Non-secret session descriptor derived from `gogdl`'s `auth.json` credentials.
/// Binds every GOG library fetch to a specific credential fingerprint (and optional `user_id`)
/// so switching accounts on the same GamePort storage root always invalidates earlier refreshes.
public struct GOGAuthSession: Equatable, Sendable {
    public let accessToken: String
    public let userID: String?
    /// Stable, non-secret fingerprint combining optional `userID` and SHA-256 of `accessToken`.
    public let sessionKey: String

    public init(accessToken: String, userID: String? = nil) {
        self.accessToken = accessToken
        let trimmedUserID = userID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUserID = (trimmedUserID?.isEmpty == false) ? trimmedUserID : nil
        self.userID = normalizedUserID
        let digest = SHA256.hash(data: Data(accessToken.utf8))
        let tokenHash = digest.map { String(format: "%02x", $0) }.joined()
        if let normalizedUserID {
            self.sessionKey = "\(normalizedUserID):\(tokenHash)"
        } else {
            self.sessionKey = "token:\(tokenHash)"
        }
    }
}

/// Verified GOG account identity returned by `https://embed.gog.com/userData.json`.
public struct GOGVerifiedAccount: Equatable, Sendable {
    public let userID: String
    public let username: String?

    public init(userID: String, username: String? = nil) {
        self.userID = userID
        self.username = username
    }
}

/// Scope binding a GOG library refresh to both a storage root and a specific account session.
public struct GOGLibraryScope: Equatable, Sendable {
    public let rootKey: String
    public let sessionKey: String
    public let expectedUserID: String?

    public init(rootKey: String, session: GOGAuthSession) {
        self.rootKey = rootKey
        self.sessionKey = session.sessionKey
        self.expectedUserID = session.userID
    }
}

extension GOGAuthTokenReader {
    /// Reads the OAuth access token and optional `user_id` stored by `gogdl` in its `auth.json` file.
    public static func session(from data: Data) -> GOGAuthSession? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let topUserID = parseIdentifier(root["user_id"]) ?? parseIdentifier(root["userId"])

        if let clientDict = root[defaultClientID] as? [String: Any],
           let token = nonEmptyToken(clientDict["access_token"]) {
            let userID = parseIdentifier(clientDict["user_id"]) ?? parseIdentifier(clientDict["userId"]) ?? topUserID
            return GOGAuthSession(accessToken: token, userID: userID)
        }
        if let token = nonEmptyToken(root["access_token"]) {
            return GOGAuthSession(accessToken: token, userID: topUserID)
        }
        for value in root.values {
            if let nested = value as? [String: Any],
               let token = nonEmptyToken(nested["access_token"]) {
                let userID = parseIdentifier(nested["user_id"]) ?? parseIdentifier(nested["userId"]) ?? topUserID
                return GOGAuthSession(accessToken: token, userID: userID)
            }
        }
        return nil
    }

    private static func nonEmptyToken(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseIdentifier(_ raw: Any?) -> String? {
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let intVal = raw as? Int { return String(intVal) }
        if let numVal = raw as? NSNumber { return String(numVal.int64Value) }
        return nil
    }
}

/// Parses `https://embed.gog.com/userData.json` to verify that a Bearer token belongs to a logged-in account.
public enum GOGAccountParser {
    public static func parseUserData(_ data: Data) -> GOGVerifiedAccount? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let isLoggedIn = root["isLoggedIn"] as? Bool, isLoggedIn else {
            return nil
        }
        guard let userID = parseIdentifier(root["userId"])
            ?? parseIdentifier(root["user_id"])
            ?? parseIdentifier(root["galaxyUserId"]) else {
            return nil
        }
        let username: String?
        if let raw = root["username"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            username = trimmed.isEmpty ? nil : trimmed
        } else {
            username = nil
        }
        return GOGVerifiedAccount(userID: userID, username: username)
    }

    private static func parseIdentifier(_ raw: Any?) -> String? {
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let intVal = raw as? Int { return String(intVal) }
        if let numVal = raw as? NSNumber { return String(numVal.int64Value) }
        return nil
    }
}

/// Minimal HTTP response wrapper allowing injectable fake responses in unit tests.
public struct GOGHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

/// Outcome of a verified-account GOG library fetch.
public enum GOGLibraryFetchOutcome: Equatable, Sendable {
    case success(account: GOGVerifiedAccount, entries: [GOGCatalogEntry])
    case sessionExpired(String)
    case unverifiedAccount(String)
    case failure(String)
    case cancelled
}

/// Fetches owned Windows GOG games only after verifying the active account identity via `userData.json`.
public enum GOGLibraryClient {
    public typealias DataLoader = @Sendable (URLRequest) async throws -> GOGHTTPResponse

    public static let userDataURL = URL(string: "https://embed.gog.com/userData.json")!

    public static func defaultLoader() -> DataLoader {
        { request in
            let session = URLSession(configuration: .ephemeral)
            let (data, response) = try await session.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 200
            return GOGHTTPResponse(statusCode: statusCode, data: data)
        }
    }

    public static func fetchOwnedLibrary(
        session: GOGAuthSession,
        maxPages: Int = 25,
        loader: DataLoader = defaultLoader()
    ) async -> GOGLibraryFetchOutcome {
        if Task.isCancelled { return .cancelled }

        var userRequest = URLRequest(url: userDataURL)
        userRequest.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        userRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        userRequest.timeoutInterval = 15

        let verifiedAccount: GOGVerifiedAccount
        do {
            let response = try await loader(userRequest)
            if Task.isCancelled { return .cancelled }
            if response.statusCode == 401 || response.statusCode == 403 {
                return .sessionExpired(L10n.text("Your GOG session expired. Sign in to GOG again to refresh your library."))
            }
            guard (200..<300).contains(response.statusCode) else {
                return .failure(L10n.text("Could not load your GOG library right now. Try refreshing again."))
            }
            guard let account = GOGAccountParser.parseUserData(response.data) else {
                return .unverifiedAccount(L10n.text("Sign in to GOG again to load your library."))
            }
            if let expectedUserID = session.userID, account.userID != expectedUserID {
                return .unverifiedAccount(L10n.text("Sign in to GOG again to load your library."))
            }
            verifiedAccount = account
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            return .failure(L10n.text("Could not load your GOG library right now. Check your internet connection and try again."))
        }

        var allEntries: [GOGCatalogEntry] = []
        var page = 1
        var totalPages = 1

        while page <= totalPages && page <= maxPages {
            if Task.isCancelled { return .cancelled }
            guard let url = URL(string: "https://embed.gog.com/account/getFilteredProducts?mediaType=1&sortBy=title&page=\(page)") else {
                break
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 15

            do {
                let response = try await loader(request)
                if Task.isCancelled { return .cancelled }
                if response.statusCode == 401 || response.statusCode == 403 {
                    return .sessionExpired(L10n.text("Your GOG session expired. Sign in to GOG again to refresh your library."))
                }
                guard (200..<300).contains(response.statusCode) else {
                    return .failure(L10n.text("Could not load your GOG library right now. Try refreshing again."))
                }
                guard let parsed = GOGLibraryParser.parseFilteredProducts(response.data) else {
                    return .failure(L10n.text("Could not read your GOG library response. Try refreshing again."))
                }
                allEntries.append(contentsOf: parsed.entries.filter(\.supportsWindows))
                totalPages = parsed.totalPages
                page += 1
            } catch is CancellationError {
                return .cancelled
            } catch {
                if Task.isCancelled { return .cancelled }
                return .failure(L10n.text("Could not load your GOG library right now. Check your internet connection and try again."))
            }
        }

        if Task.isCancelled { return .cancelled }
        return .success(account: verifiedAccount, entries: allEntries)
    }
}

/// Result returned by a single cancellable GOG library refresh pass.
public enum GOGLibraryRefreshResult<Game: Equatable & Sendable>: Equatable, Sendable {
    case success(account: GOGVerifiedAccount, games: [Game])
    case failure(message: String, fallbackGames: [Game])
    case cancelled
}

/// Immutable context captured for one generation of a GOG library refresh.
public struct GOGLibraryRefreshPass: Sendable {
    public let generation: UInt64
    public let scope: GOGLibraryScope
    public let session: GOGAuthSession

    public init(generation: UInt64, scope: GOGLibraryScope, session: GOGAuthSession) {
        self.generation = generation
        self.scope = scope
        self.session = session
    }
}

/// Coordinates cancellable, monotonic-generation GOG library refreshes scoped to a storage root
/// and verified account session on `@MainActor`.
///
/// Prevents:
/// - spawning duplicate untracked detached tasks on repeated model `refresh()` calls;
/// - publishing a delayed response after sign-out;
/// - publishing Account A's delayed response after switching to Account B on the same storage root;
/// - overwriting a newer refresh with an older out-of-order response.
@MainActor
public final class GOGLibraryRefreshCoordinator<Game: Equatable & Sendable> {
    public private(set) var generation: UInt64 = 0
    public private(set) var activeScope: GOGLibraryScope?
    public private(set) var lastPublishedScope: GOGLibraryScope?
    public private(set) var verifiedAccount: GOGVerifiedAccount?
    public private(set) var isInFlight = false
    public private(set) var startedRefreshes = 0
    public private(set) var completedRefreshes = 0
    public private(set) var publishedRefreshes = 0
    public private(set) var discardedStaleRefreshes = 0

    private let priority: TaskPriority
    private let fetch: @Sendable (GOGLibraryRefreshPass) async -> GOGLibraryRefreshResult<Game>
    private let isStillActive: @MainActor (GOGLibraryScope, GOGVerifiedAccount?) -> Bool
    private let onLoadingChanged: @MainActor (Bool) -> Void
    private let onPublish: @MainActor (GOGVerifiedAccount, [Game]) -> Void
    private let onFailure: @MainActor (String, [Game]) -> Void
    private let onClear: @MainActor () -> Void
    private var activeTask: Task<Void, Never>?
    private var activePassGeneration: UInt64?

    public init(
        priority: TaskPriority = .utility,
        fetch: @escaping @Sendable (GOGLibraryRefreshPass) async -> GOGLibraryRefreshResult<Game>,
        isStillActive: @escaping @MainActor (GOGLibraryScope, GOGVerifiedAccount?) -> Bool,
        onLoadingChanged: @escaping @MainActor (Bool) -> Void,
        onPublish: @escaping @MainActor (GOGVerifiedAccount, [Game]) -> Void,
        onFailure: @escaping @MainActor (String, [Game]) -> Void,
        onClear: @escaping @MainActor () -> Void
    ) {
        self.priority = priority
        self.fetch = fetch
        self.isStillActive = isStillActive
        self.onLoadingChanged = onLoadingChanged
        self.onPublish = onPublish
        self.onFailure = onFailure
        self.onClear = onClear
    }

    /// Requests a library refresh for `(rootKey, session)`.
    /// When `force` is `false`, overlapping requests for the same active scope coalesce into the
    /// in-flight task and already-published scopes are not re-fetched redundantly on normal refreshes.
    /// Switching accounts or roots cancels any prior task, bumps generation, and clears prior account state.
    @discardableResult
    public func request(
        rootKey: String,
        isSignedIn: Bool,
        session: GOGAuthSession?,
        force: Bool = false
    ) -> UInt64? {
        guard isSignedIn, let session else {
            invalidateAndClear()
            return nil
        }

        let scope = GOGLibraryScope(rootKey: rootKey, session: session)
        if !force {
            if isInFlight && activeScope == scope {
                return activePassGeneration
            }
            if !isInFlight && lastPublishedScope == scope && verifiedAccount != nil {
                return generation
            }
        }

        if activeScope != scope {
            lastPublishedScope = nil
            verifiedAccount = nil
            onClear()
        }

        activeTask?.cancel()
        generation &+= 1
        let passGeneration = generation
        activeScope = scope
        activePassGeneration = passGeneration
        isInFlight = true
        startedRefreshes += 1
        onLoadingChanged(true)

        let pass = GOGLibraryRefreshPass(generation: passGeneration, scope: scope, session: session)
        let fetchClosure = fetch
        activeTask = Task.detached(priority: priority) { [weak self] in
            let result = await fetchClosure(pass)
            await self?.complete(pass: pass, result: result)
        }
        return passGeneration
    }

    /// Cancels any active refresh, invalidates its generation, and clears all account-scoped state.
    /// Call on sign-out, account switch, or storage root switch.
    @discardableResult
    public func invalidateAndClear() -> UInt64 {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activePassGeneration = nil
        activeScope = nil
        lastPublishedScope = nil
        verifiedAccount = nil
        isInFlight = false
        onClear()
        return generation
    }

    /// Cancels any active refresh and invalidates its generation without clearing previously published state
    /// (for example on view dismissal or app termination).
    @discardableResult
    public func cancel() -> UInt64 {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activePassGeneration = nil
        activeScope = nil
        isInFlight = false
        onLoadingChanged(false)
        return generation
    }

    private func complete(
        pass: GOGLibraryRefreshPass,
        result: GOGLibraryRefreshResult<Game>
    ) {
        completedRefreshes += 1
        let isActivePass = activePassGeneration == pass.generation

        if case .cancelled = result {
            discardedStaleRefreshes += 1
            if isActivePass {
                activeTask = nil
                activePassGeneration = nil
                isInFlight = false
                onLoadingChanged(false)
            }
            return
        }

        let resolvedAccount: GOGVerifiedAccount?
        if case .success(let account, _) = result {
            resolvedAccount = account
        } else {
            resolvedAccount = nil
        }

        let accountMatchesExpected: Bool
        if let resolvedAccount, let expectedUserID = pass.scope.expectedUserID {
            accountMatchesExpected = resolvedAccount.userID == expectedUserID
        } else {
            accountMatchesExpected = true
        }

        guard isActivePass,
              pass.generation == generation,
              pass.scope == activeScope,
              accountMatchesExpected,
              isStillActive(pass.scope, resolvedAccount) else {
            discardedStaleRefreshes += 1
            if isActivePass {
                activeTask = nil
                activePassGeneration = nil
                isInFlight = false
                onLoadingChanged(false)
            }
            return
        }

        activeTask = nil
        activePassGeneration = nil
        isInFlight = false
        onLoadingChanged(false)

        switch result {
        case .success(let account, let games):
            lastPublishedScope = pass.scope
            verifiedAccount = account
            publishedRefreshes += 1
            onPublish(account, games)
        case .failure(let message, let fallbackGames):
            onFailure(message, fallbackGames)
        case .cancelled:
            break
        }
    }
}
