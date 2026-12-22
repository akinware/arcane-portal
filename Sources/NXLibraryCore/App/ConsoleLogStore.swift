import Foundation
import Combine

public enum LogLevelColorToken: Equatable, Sendable {
    case info
    case step
    case success
    case warning
    case error
}

public enum LogLevel: CaseIterable, Equatable, Sendable {
    case info
    case step
    case success
    case warning
    case error

    public var sfSymbol: String {
        switch self {
        case .info: return "info.circle.fill"
        case .step: return "gearshape.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    public var displayName: String {
        switch self {
        case .info: return L10n.text("Info")
        case .step: return L10n.text("Step")
        case .success: return L10n.text("Success")
        case .warning: return L10n.text("Warning")
        case .error: return L10n.text("Error")
        }
    }

    public var shortPrefix: String {
        switch self {
        case .info: return "INFO"
        case .step: return "STEP"
        case .success: return "OK"
        case .warning: return "WARN"
        case .error: return "ERR"
        }
    }

    public var colorToken: LogLevelColorToken {
        switch self {
        case .info: return .info
        case .step: return .step
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }
}

public struct LogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let message: String

    private static let formatterLock = NSLock()
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    public init(id: UUID = UUID(), timestamp: Date = Date(), level: LogLevel = .info, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }

    public var formattedTimestamp: String {
        Self.formatterLock.lock()
        defer { Self.formatterLock.unlock() }
        return Self.timestampFormatter.string(from: timestamp)
    }
}

/// Bounded in-memory console log store with an incremental error count.
/// Trimming or clearing only drops retained in-memory entries and never modifies log files on disk.
public final class ConsoleLogStore: ObservableObject {
    public static let defaultCapacity = 5_000

    public let capacity: Int
    public private(set) var entries: [LogEntry] = []
    public private(set) var errorCount: Int = 0
    /// Monotonically incremented on every append or clear so views can follow new lines even at capacity.
    public private(set) var version: UInt64 = 0

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var last: LogEntry? { entries.last }

    public init(capacity: Int = ConsoleLogStore.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public func append(_ entry: LogEntry) {
        objectWillChange.send()
        if entries.count >= capacity {
            let overflow = entries.count - capacity + 1
            for index in 0..<overflow where entries[index].level == .error {
                errorCount -= 1
            }
            entries.removeFirst(overflow)
        }
        entries.append(entry)
        if entry.level == .error {
            errorCount += 1
        }
        version &+= 1
    }

    public func removeAll() {
        guard !entries.isEmpty || errorCount != 0 else { return }
        objectWillChange.send()
        entries.removeAll(keepingCapacity: false)
        errorCount = 0
        version &+= 1
    }
}
