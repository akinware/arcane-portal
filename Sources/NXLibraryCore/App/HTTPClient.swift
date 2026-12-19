import Foundation

/// Policy-configured HTTP client boundary shared across `NXLibraryCore` and `ArcanePorting`.
public protocol HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func data(for request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse)
}

public extension HTTPClient {
    func data(for request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let (data, http) = try await data(for: request)
        guard data.count <= maxBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return (data, http)
    }
}

/// Redirect handling policy for `URLSessionHTTPClient`.
public enum HTTPRedirectPolicy: Sendable, Equatable {
    /// Follow up to `maxRedirects` HTTP 3xx hops, re-validating every redirect target.
    case follow(maxRedirects: Int)
    /// Never follow redirects; return the raw 3xx `HTTPURLResponse` to the caller.
    case block
}

/// Bounded `URLSession`-backed `HTTPClient` enforcing response size caps, URL validation,
/// and configurable redirect handling through `BoundedDownload`.
public struct URLSessionHTTPClient: HTTPClient, Sendable {
    public static let defaultMaxBytes = 16 * 1024 * 1024
    public static let defaultMaxRedirects = 3

    /// Shared default client enforcing `RemoteMediaURL.isPublicHTTPS`, 16 MiB cap, and 3 redirects.
    public static let shared = URLSessionHTTPClient()

    private let session: URLSession
    private let maxBytes: Int
    private let redirectPolicy: HTTPRedirectPolicy
    private let validateURL: @Sendable (URL) -> Bool
    private let invalidURLError: URLError.Code
    private let requireExactResponseURL: Bool

    public init(session: URLSession = .shared,
                maxBytes: Int = URLSessionHTTPClient.defaultMaxBytes,
                redirectPolicy: HTTPRedirectPolicy = .follow(maxRedirects: URLSessionHTTPClient.defaultMaxRedirects),
                validateURL: @escaping @Sendable (URL) -> Bool = RemoteMediaURL.isPublicHTTPS,
                invalidURLError: URLError.Code = .unsupportedURL,
                requireExactResponseURL: Bool = false) {
        self.session = session
        self.maxBytes = maxBytes
        self.redirectPolicy = redirectPolicy
        self.validateURL = validateURL
        self.invalidURLError = invalidURLError
        self.requireExactResponseURL = requireExactResponseURL
    }

    public init(session: URLSession = .shared,
                maxBytes: Int = URLSessionHTTPClient.defaultMaxBytes,
                maxRedirects: Int,
                validateURL: @escaping @Sendable (URL) -> Bool = RemoteMediaURL.isPublicHTTPS) {
        self.init(
            session: session,
            maxBytes: maxBytes,
            redirectPolicy: .follow(maxRedirects: maxRedirects),
            validateURL: validateURL
        )
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await fetch(for: request, maxBytes: maxBytes)
    }

    public func data(for request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        try await fetch(for: request, maxBytes: maxBytes)
    }

    private func fetch(for request: URLRequest, maxBytes limit: Int) async throws -> (Data, HTTPURLResponse) {
        guard let initialURL = request.url, validateURL(initialURL) else {
            throw URLError(invalidURLError)
        }
        switch redirectPolicy {
        case .follow(let maxRedirects):
            return try await BoundedDownload.data(
                for: request,
                session: session,
                limit: limit,
                maxRedirects: maxRedirects,
                validateURL: validateURL
            )
        case .block:
            let (data, response) = try await BoundedDownload.data(
                for: request,
                session: session,
                limit: limit
            )
            guard let http = response as? HTTPURLResponse,
                  !requireExactResponseURL || http.url == initialURL else {
                throw URLError(.badServerResponse)
            }
            return (data, http)
        }
    }
}
