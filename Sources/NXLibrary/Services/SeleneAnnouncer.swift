import AppKit
import Foundation
import NXLibraryCore

/// Posts `SeleneAnnouncement` values to macOS VoiceOver through `NSAccessibility`.
@MainActor
final class NSAccessibilityAnnouncementSink: SeleneAnnouncementSink {
    func deliver(_ announcement: SeleneAnnouncement) {
        guard let app = NSApp else { return }
        let element: Any = app.mainWindow ?? app
        let level = SeleneAnnouncer.priorityLevel(for: announcement.priority)
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement.message,
                .priority: level.rawValue,
            ]
        )
    }
}

/// Shared VoiceOver status announcer for Arcane Portal.
/// Wraps `NSAccessibility.post(element:notification:userInfo:)` with semantic priorities,
/// per-key deduplication, debouncing, and `NSApp.isActive` gating without moving focus.
@MainActor
final class SeleneAnnouncer {
    typealias Priority = SeleneAnnouncementPriority

    static let shared = SeleneAnnouncer()

    /// Default debounce window for live search and filter count announcements.
    static let searchDebounce: TimeInterval = 0.45

    private let dispatcher: SeleneAnnouncementDispatcher

    init(
        sink: SeleneAnnouncementSink? = nil,
        isActive: (() -> Bool)? = nil
    ) {
        let resolvedSink = sink ?? NSAccessibilityAnnouncementSink()
        let activeCheck = isActive ?? { NSApp?.isActive == true }
        self.dispatcher = SeleneAnnouncementDispatcher(sink: resolvedSink, isActive: activeCheck)
    }

    /// Maps semantic announcement urgency to AppKit's `NSAccessibilityPriorityLevel`.
    static func priorityLevel(for priority: SeleneAnnouncementPriority) -> NSAccessibilityPriorityLevel {
        switch priority {
        case .low: return .low
        case .medium: return .medium
        case .high: return .high
        }
    }

    /// Posts a status message to VoiceOver immediately or after `debounce` seconds.
    func announce(
        _ message: String,
        priority: SeleneAnnouncementPriority = .medium,
        key: String? = nil,
        debounce: TimeInterval = 0
    ) {
        dispatcher.announce(message, priority: priority, key: key, debounce: debounce)
    }

    /// Cancels a pending debounced announcement for `key`.
    func cancel(key: String) {
        dispatcher.cancel(key: key)
    }

    /// Clears deduplication history for `key` when a notice or error dismisses.
    func reset(key: String) {
        dispatcher.reset(key: key)
    }

    /// Cancels every pending debounced announcement.
    func cancelAllPending() {
        dispatcher.cancelAllPending()
    }
}
