import Foundation

/// Semantic urgency for VoiceOver status announcements (WCAG 2.2 SC 4.1.3).
public enum SeleneAnnouncementPriority: Int, Equatable, Comparable, Sendable {
    /// Debounced search counts and log updates (Situations A & C, ARIA22 / ARIA23).
    case low = 0
    /// Completion notices and launch stage changes (Situations A & C, ARIA22).
    case medium = 1
    /// Errors, conflicts, and stuck launch alerts (Situation B, ARIA19).
    case high = 2

    public static func < (lhs: SeleneAnnouncementPriority, rhs: SeleneAnnouncementPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A single spoken status message emitted by `SeleneAnnouncementDispatcher`.
public struct SeleneAnnouncement: Equatable, Sendable {
    public let message: String
    public let priority: SeleneAnnouncementPriority
    public let key: String?

    public init(message: String, priority: SeleneAnnouncementPriority, key: String? = nil) {
        self.message = message
        self.priority = priority
        self.key = key
    }
}

/// Destination for spoken announcements; AppKit posts to `NSAccessibility`, tests record values.
@MainActor
public protocol SeleneAnnouncementSink: AnyObject {
    func deliver(_ announcement: SeleneAnnouncement)
}

/// Coordinates priority, deduplication, and debouncing for VoiceOver status announcements.
/// Kept in `NXLibraryCore` so scheduling and cancellation rules are covered by XCTest without AppKit windows.
@MainActor
public final class SeleneAnnouncementDispatcher {
    private struct PendingTask {
        let priority: SeleneAnnouncementPriority
        let task: Task<Void, Never>
    }

    private let sink: SeleneAnnouncementSink
    private let isActive: () -> Bool
    private let sleep: @Sendable (UInt64) async throws -> Void
    private var lastDeliveredByKey: [String: String] = [:]
    private var pendingByKey: [String: PendingTask] = [:]

    public init(
        sink: SeleneAnnouncementSink,
        isActive: @escaping () -> Bool = { true },
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.sink = sink
        self.isActive = isActive
        self.sleep = sleep
    }

    /// Posts a status message immediately or after `debounce` seconds.
    /// Identical consecutive messages for the same `key` are suppressed until the key changes or is reset.
    public func announce(
        _ message: String,
        priority: SeleneAnnouncementPriority = .medium,
        key: String? = nil,
        debounce: TimeInterval = 0
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if priority == .high {
            cancelPending(below: .high)
        }

        if let key {
            pendingByKey[key]?.task.cancel()
            pendingByKey[key] = nil
        }

        if debounce > 0 {
            let taskKey = key ?? "__debounce.\(UUID().uuidString)"
            let delay = UInt64(max(0, debounce) * 1_000_000_000)
            let sleep = self.sleep
            let task = Task { @MainActor [weak self] in
                do {
                    try await sleep(delay)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.pendingByKey[taskKey] = nil
                self.deliverIfEligible(trimmed, priority: priority, key: key)
            }
            pendingByKey[taskKey] = PendingTask(priority: priority, task: task)
        } else {
            deliverIfEligible(trimmed, priority: priority, key: key)
        }
    }

    /// Cancels any pending debounced announcement for `key`.
    public func cancel(key: String) {
        pendingByKey[key]?.task.cancel()
        pendingByKey[key] = nil
    }

    /// Clears deduplication memory for `key` so a future identical message will be spoken again.
    public func reset(key: String) {
        lastDeliveredByKey[key] = nil
    }

    /// Cancels every pending debounced announcement.
    public func cancelAllPending() {
        for entry in pendingByKey.values {
            entry.task.cancel()
        }
        pendingByKey.removeAll()
    }

    private func cancelPending(below threshold: SeleneAnnouncementPriority) {
        let keysToCancel = pendingByKey.compactMap { key, entry in
            entry.priority < threshold ? key : nil
        }
        for key in keysToCancel {
            pendingByKey[key]?.task.cancel()
            pendingByKey[key] = nil
        }
    }

    private func deliverIfEligible(_ message: String, priority: SeleneAnnouncementPriority, key: String?) {
        guard isActive() else { return }
        if let key, lastDeliveredByKey[key] == message {
            return
        }
        if let key {
            lastDeliveredByKey[key] = message
        }
        sink.deliver(SeleneAnnouncement(message: message, priority: priority, key: key))
    }
}
