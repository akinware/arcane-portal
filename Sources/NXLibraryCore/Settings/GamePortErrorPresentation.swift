import Foundation

/// Identifies the specific Windows game or GamePort profile that owns a Spotlight error banner.
public enum GamePortGameErrorKey: Hashable, Sendable {
    case game(UUID)
    case profile(String)
}

/// Resolved outcome of a GamePort storage move so cancellation is always classified before thrown errors.
public enum GamePortStorageMoveOutcome: Equatable, Sendable {
    case moved(URL)
    case cancelled
    case failed(String)

    public static func resolve(
        movedTo destination: URL?,
        error: Error?,
        wasCancelled: Bool,
        fallback: String = "GamePort could not finish moving your games. Your existing files were kept in place."
    ) -> GamePortStorageMoveOutcome {
        if let destination {
            return .moved(destination)
        }
        if wasCancelled {
            return .cancelled
        }
        if let error {
            return .failed(GamePortErrorPresentation.message(for: error, fallback: fallback))
        }
        return .failed(fallback)
    }
}

/// Translates raw Swift, Foundation, POSIX, and process errors into plain user-facing copy for Settings notices
/// and per-game Spotlight alerts while keeping technical error types out of primary UI text.
public enum GamePortErrorPresentation {
    public static func message(for error: Error, fallback: String) -> String {
        if let urlError = error as? URLError {
            return message(forURLErrorCode: urlError.code, fallback: fallback)
        }
        if let cocoaError = error as? CocoaError {
            if let mapped = message(forCocoaErrorCode: cocoaError.code) {
                return mapped
            }
        }
        if let posixError = error as? POSIXError {
            if let mapped = message(forPOSIXErrorCode: posixError.code) {
                return mapped
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return message(forURLErrorCode: URLError.Code(rawValue: nsError.code), fallback: fallback)
        }
        if nsError.domain == NSCocoaErrorDomain,
           let mapped = message(forCocoaErrorCode: CocoaError.Code(rawValue: nsError.code)) {
            return mapped
        }
        if nsError.domain == NSPOSIXErrorDomain,
           let code = POSIXErrorCode(rawValue: Int32(nsError.code)),
           let mapped = message(forPOSIXErrorCode: code) {
            return mapped
        }

        return message(forRawDescription: error.localizedDescription, fallback: fallback)
    }

    public static func message(forRawDescription raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let lowered = trimmed.lowercased()
        if lowered.contains("permission denied") || lowered.contains("operation not permitted") {
            return "macOS denied permission to access the required files. Check folder permissions and try again."
        }
        if lowered.contains("no space left on device") || lowered.contains("not enough space")
            || lowered.contains("insufficient space") {
            return "There is not enough free disk space on the destination drive. Free up space and try again."
        }
        if lowered.contains("read-only file system") {
            return "The selected drive is read-only. Choose a writable APFS drive and try again."
        }
        if lowered.contains("timed out") || lowered.contains("timeout") {
            return "The operation timed out. Check your connection and try again."
        }
        if lowered.contains("not connected to the internet") || lowered.contains("offline")
            || lowered.contains("could not resolve host") || lowered.contains("connection refused") {
            return "Could not reach the server. Check your internet connection and try again."
        }
        if lowered.contains("the operation couldn't be completed")
            || lowered.contains("the operation couldn\u{2019}t be completed")
            || lowered.contains("error domain=")
            || lowered.hasPrefix("gameporterror.")
            || lowered.contains("process(\"") {
            return fallback
        }

        return trimmed
    }

    private static func message(forURLErrorCode code: URLError.Code, fallback: String) -> String {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "You appear to be offline. Check your internet connection and try again."
        case .timedOut:
            return "The download or request timed out. Check your connection and try again."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "Could not connect to the server. Check your internet connection and try again."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            return "A secure connection to the server could not be established. Try again later."
        case .cancelled:
            return "The operation was cancelled."
        default:
            return fallback
        }
    }

    private static func message(forCocoaErrorCode code: CocoaError.Code) -> String? {
        switch code {
        case .fileReadNoPermission, .fileWriteNoPermission:
            return "macOS denied permission to access the required files. Check folder permissions and try again."
        case .fileWriteOutOfSpace:
            return "There is not enough free disk space to complete this action. Free up space and try again."
        case .fileWriteVolumeReadOnly:
            return "The destination drive is read-only. Choose a writable drive and try again."
        case .fileNoSuchFile, .fileReadNoSuchFile:
            return "A required file or folder could not be found. Check that the drive is connected and try again."
        default:
            return nil
        }
    }

    private static func message(forPOSIXErrorCode code: POSIXErrorCode) -> String? {
        switch code {
        case .EACCES, .EPERM:
            return "macOS denied permission to access the required files. Check folder permissions and try again."
        case .ENOSPC:
            return "There is not enough free disk space to complete this action. Free up space and try again."
        case .EROFS:
            return "The destination drive is read-only. Choose a writable drive and try again."
        case .ENOENT:
            return "A required file or folder could not be found. Check that the drive is connected and try again."
        case .ETIMEDOUT:
            return "The operation timed out. Check your connection and try again."
        case .ECONNREFUSED, .ENETDOWN, .ENETUNREACH:
            return "Could not connect to the server. Check your internet connection and try again."
        default:
            return nil
        }
    }
}
