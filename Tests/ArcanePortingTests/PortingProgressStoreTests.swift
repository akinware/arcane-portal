import XCTest
import Combine
@testable import NXLibraryCore
@testable import ArcanePorting

final class PortingProgressStoreTests: XCTestCase {
    private func sampleGame(id: UUID = UUID()) -> PortedGame {
        PortedGame(
            id: id,
            name: "LumenTale",
            url: URL(fileURLWithPath: "/tmp/LumenTale.app"),
            platform: .macApp,
            sizeBytes: 1,
            modificationDate: Date(timeIntervalSince1970: 0),
            bundleId: "org.nxnative.0100000000010000",
            titleId: "0100000000010000"
        )
    }

    func testStreamsThousandEventsAndMatchesDirectPortingProgressOutputs() {
        let store = PortingProgressStore()
        var direct = PortingProgress()
        var notifications = 0
        let cancellable = store.objectWillChange.sink { _ in notifications += 1 }
        defer { cancellable.cancel() }

        let game = sampleGame()
        store.begin()
        XCTAssertEqual(notifications, 1)

        var events: [BuildEvent] = [
            .stage(k: 1, n: 7, name: "rewrite", step: "checking the inputs"),
            .stageEnd(name: "rewrite", ok: true, elapsed: 12, summary: nil),
            .stage(k: 5, n: 7, name: "Mac shaders", step: nil),
            .step("compiling"),
        ]
        // Interleave 500 shader progress updates with 500 log lines (1,000+ events total).
        for index in 1...500 {
            let fraction = Double(index) / 500.0
            let eta = Double(500 - index)
            events.append(.progress(fraction: fraction, done: Double(index), total: 500, unit: "shaders", eta: eta))
            events.append(.log("compiling shader \(index)"))
        }
        events.append(.stageEnd(name: "Mac shaders", ok: true, elapsed: 240, summary: nil))
        events.append(.stage(k: 6, n: 7, name: "Mac host", step: "building"))
        events.append(.stageEnd(name: "Mac host", ok: true, elapsed: 15, summary: nil))

        for event in events {
            store.apply(event)
            direct.apply(event)
        }

        XCTAssertEqual(store.progress, direct)
        // Log events do not mutate PortingProgress and must not fire redundant objectWillChange emissions.
        XCTAssertLessThan(notifications, events.count)
        XCTAssertEqual(
            PortingTileLook.make(game: game, portingGameID: game.id, progress: store.progress),
            PortingTileLook.make(game: game, portingGameID: game.id, progress: direct)
        )
        XCTAssertEqual(
            store.progress.flatMap { PortingETA.text($0, lastFinishingSeconds: 120) },
            PortingETA.text(direct, lastFinishingSeconds: 120)
        )

        store.finish(success: true)
        direct.finish(success: true)
        XCTAssertEqual(store.progress, direct)
        XCTAssertEqual(store.progress?.phase, .done)

        let countBeforeReset = notifications
        store.reset()
        XCTAssertNil(store.progress)
        XCTAssertEqual(notifications, countBeforeReset + 1)
        // Resetting again when already nil is a no-op.
        store.reset()
        XCTAssertEqual(notifications, countBeforeReset + 1)
    }
}
