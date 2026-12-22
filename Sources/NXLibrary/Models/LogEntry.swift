import Foundation
import NXLibraryCore

enum LogLevelColorToken: Equatable {
    case info
    case step
    case success
    case warning
    case error
}

enum LogLevel: CaseIterable, Equatable {
    case info
    case step
    case success
    case warning
    case error

    var sfSymbol: String {
        switch self {
        case .info: return "info.circle.fill"
        case .step: return "gearshape.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    var displayName: String {
        switch self {
        case .info: return L10n.text("Info")
        case .step: return L10n.text("Step")
        case .success: return L10n.text("Success")
        case .warning: return L10n.text("Warning")
        case .error: return L10n.text("Error")
        }
    }

    var shortPrefix: String {
        switch self {
        case .info: return "INFO"
        case .step: return "STEP"
        case .success: return "OK"
        case .warning: return "WARN"
        case .error: return "ERR"
        }
    }

    var colorToken: LogLevelColorToken {
        switch self {
        case .info: return .info
        case .step: return .step
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let level: LogLevel
    let message: String

    init(level: LogLevel = .info, message: String) {
        self.timestamp = Date()
        self.level = level
        self.message = message
    }

    var formattedTimestamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: timestamp)
    }
}
