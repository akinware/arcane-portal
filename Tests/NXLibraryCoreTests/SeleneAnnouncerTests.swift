import XCTest
@testable import NXLibraryCore

@MainActor
private final class RecordingAnnouncementSink: SeleneAnnouncementSink {
    private(set) var delivered: [SeleneAnnouncement] = []

    func deliver(_ announcement: SeleneAnnouncement) {
        delivered.append(announcement)
    }
}

@MainActor
final class SeleneAnnouncerTests: XCTestCase {
    func testDeliversAnnouncementsWithExplicitPriorities() {
        let sink = RecordingAnnouncementSink()
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink)

        dispatcher.announce("3 games found.", priority: .low, key: "search")
        dispatcher.announce("Imported successfully", priority: .medium, key: "notice")
        dispatcher.announce("Save import failed.", priority: .high, key: "error")

        XCTAssertEqual(sink.delivered, [
            SeleneAnnouncement(message: "3 games found.", priority: .low, key: "search"),
            SeleneAnnouncement(message: "Imported successfully", priority: .medium, key: "notice"),
            SeleneAnnouncement(message: "Save import failed.", priority: .high, key: "error"),
        ])
    }

    func testSuppressesAnnouncementsWhenAppIsInactive() {
        let sink = RecordingAnnouncementSink()
        var active = false
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink, isActive: { active })

        dispatcher.announce("Imported successfully", priority: .medium, key: "notice")
        XCTAssertTrue(sink.delivered.isEmpty)

        active = true
        dispatcher.announce("Imported successfully", priority: .medium, key: "notice")
        XCTAssertEqual(sink.delivered.count, 1)
        XCTAssertEqual(sink.delivered.first?.message, "Imported successfully")
    }

    func testIgnoresBlankMessages() {
        let sink = RecordingAnnouncementSink()
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink)

        dispatcher.announce("   \n\t ", priority: .medium, key: "blank")
        XCTAssertTrue(sink.delivered.isEmpty)
    }

    func testDeduplicatesIdenticalConsecutiveMessagesForSameKeyUntilResetOrChanged() {
        let sink = RecordingAnnouncementSink()
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink)

        dispatcher.announce("Starting Steam", priority: .medium, key: "launch.stage")
        dispatcher.announce("Starting Steam", priority: .medium, key: "launch.stage")
        XCTAssertEqual(sink.delivered.count, 1)

        dispatcher.announce("Starting game", priority: .medium, key: "launch.stage")
        XCTAssertEqual(sink.delivered.count, 2)

        dispatcher.reset(key: "launch.stage")
        dispatcher.announce("Starting game", priority: .medium, key: "launch.stage")
        XCTAssertEqual(sink.delivered.count, 3)
    }

    private func waitUntil(
        timeout: TimeInterval = 2.0,
        pollNanoseconds: UInt64 = 10_000_000,
        condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }
    }

    func testDebouncedAnnouncementsCoalesceRapidUpdates() async {
        let sink = RecordingAnnouncementSink()
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink)

        dispatcher.announce("12 games found.", priority: .low, key: "search.findGame", debounce: 0.05)
        dispatcher.announce("4 games found.", priority: .low, key: "search.findGame", debounce: 0.05)
        dispatcher.announce("No games match.", priority: .low, key: "search.findGame", debounce: 0.05)

        XCTAssertTrue(sink.delivered.isEmpty)
        await waitUntil { !sink.delivered.isEmpty }

        XCTAssertEqual(sink.delivered, [
            SeleneAnnouncement(message: "No games match.", priority: .low, key: "search.findGame"),
        ])
    }

    func testCancelPreventsPendingDebouncedAnnouncementFromDelivering() async {
        let sink = RecordingAnnouncementSink()
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink)

        dispatcher.announce("5 settings found.", priority: .low, key: "search.settings", debounce: 0.05)
        dispatcher.cancel(key: "search.settings")

        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(sink.delivered.isEmpty)
    }

    func testHighPriorityAnnouncementCancelsPendingLowPriorityDebouncedAnnouncement() async {
        let sink = RecordingAnnouncementSink()
        let dispatcher = SeleneAnnouncementDispatcher(sink: sink)

        dispatcher.announce("10 lines", priority: .low, key: "console.filter", debounce: 0.05)
        dispatcher.announce("Windows Steam appears stuck.", priority: .high, key: "launch.stuck")

        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(sink.delivered, [
            SeleneAnnouncement(message: "Windows Steam appears stuck.", priority: .high, key: "launch.stuck"),
        ])
    }
}
