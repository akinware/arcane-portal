import Foundation

/// Shared async browse/load lifecycle for discovery grids and search panels.
public enum AsyncBrowsePhase: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case empty
    case failed(String)

    public var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }

    public var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    /// Derives the canonical browse phase from item presence, loading, error, and idle flags.
    public static func resolve(
        hasItems: Bool,
        isLoading: Bool,
        errorMessage: String?,
        isIdle: Bool = false
    ) -> AsyncBrowsePhase {
        if hasItems { return .loaded }
        if isIdle { return .idle }
        if isLoading { return .loading }
        if let errorMessage, !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failed(errorMessage)
        }
        return .empty
    }

    /// Maps network and service errors into a concise, plain-language message for inline display.
    public static func userFacingMessage(for error: Error, fallback: String) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return L10n.text("You appear to be offline. Check your internet connection and try again.")
            case .timedOut:
                return L10n.text("The request timed out. Check your connection and try again.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost:
                return L10n.text("Could not reach the server. Try again in a moment.")
            case .badServerResponse:
                return L10n.text("The service returned an unexpected response. Try again in a moment.")
            default:
                break
            }
        }
        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !localized.isEmpty {
            return localized
        }
        return fallback
    }
}
