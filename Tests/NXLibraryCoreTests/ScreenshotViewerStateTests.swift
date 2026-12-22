import XCTest
@testable import NXLibraryCore

final class ScreenshotViewerStateTests: XCTestCase {
    func testStartIsClamped() {
        XCTAssertEqual(ScreenshotViewerState(count: 6, start: 9).index, 5)
        XCTAssertEqual(ScreenshotViewerState(count: 6, start: -2).index, 0)
        XCTAssertEqual(ScreenshotViewerState(count: 0, start: 3).index, 0)
    }

    func testPagingClampsAtEnds() {
        var state = ScreenshotViewerState(count: 3)
        XCTAssertFalse(state.previous())
        XCTAssertEqual(state.index, 0)
        XCTAssertTrue(state.next())
        XCTAssertTrue(state.next())
        XCTAssertFalse(state.next())
        XCTAssertEqual(state.index, 2)
    }

    func testLabelIsOneBased() {
        XCTAssertEqual(ScreenshotViewerState(count: 6, start: 2).label, "3 / 6")
        XCTAssertEqual(ScreenshotViewerState(count: 0).label, "")
    }

    func testEmptyNeverMoves() {
        var state = ScreenshotViewerState(count: 0)
        XCTAssertFalse(state.next())
        XCTAssertFalse(state.previous())
    }

    func testRetryRequestDoesNotMoveOrWrapViewer() {
        var state = ScreenshotViewerState(count: 3, start: 1)
        state.requestRetry()
        XCTAssertEqual(state.retryRevision, 1)
        XCTAssertEqual(state.index, 1)
        XCTAssertEqual(state.label, "2 / 3")
        XCTAssertTrue(state.next())
        XCTAssertFalse(state.next())
        XCTAssertEqual(state.retryRevision, 1)
    }

    func testScreenshotFailureIsVisibleAndExplicitRetryRecovers() {
        var loads = ScreenshotLoadTracker()
        let original = loads.begin(index: 1)
        XCTAssertEqual(loads.presentation(index: 1, shown: 0), .loading(previous: 0))
        XCTAssertTrue(loads.recordFailure(index: 1, for: original, cancelled: false))
        XCTAssertEqual(loads.presentation(index: 1, shown: 0), .failed)
        XCTAssertTrue(loads.retry(index: 1))
        XCTAssertFalse(loads.retry(index: 1), "repeated press while retrying is ignored")
        XCTAssertFalse(loads.accepts(original, for: 1, cancelled: false))
        XCTAssertEqual(loads.presentation(index: 1, shown: nil), .loading(previous: nil))
        let retry = loads.begin(index: 1)
        XCTAssertTrue(loads.accepts(retry, for: 1, cancelled: false))
        // A decoded synthetic replacement completes the selected request.
        XCTAssertEqual(loads.presentation(index: 1, shown: 1), .ready)
        XCTAssertFalse(loads.retry(index: 1), "ready screenshot is never fetched just because Confirm is pressed")
    }

    func testStaleCancelledOrWrongIndexRequestCannotMarkCurrentImageFailed() {
        var loads = ScreenshotLoadTracker()
        let old = loads.begin(index: 2)
        let current = loads.begin(index: 4)
        XCTAssertFalse(loads.recordFailure(index: 2, for: old, cancelled: false))
        XCTAssertFalse(loads.accepts(old, for: 2, cancelled: false))
        XCTAssertFalse(loads.recordFailure(index: 4, for: current, cancelled: true))
        XCTAssertFalse(loads.accepts(current, for: 4, cancelled: true))
        XCTAssertFalse(loads.recordFailure(index: 0, for: current, cancelled: false))
        XCTAssertTrue(loads.failed.isEmpty)
        XCTAssertEqual(loads.presentation(index: 4, shown: 2), .loading(previous: 2))
        XCTAssertTrue(loads.accepts(current, for: 4, cancelled: false))
    }

    func testNeighbourFailureDoesNotReplaceCurrentAndOnlySelectedFailureCanRetry() {
        var loads = ScreenshotLoadTracker()
        let first = loads.begin(index: 2)
        XCTAssertTrue(loads.recordFailure(index: 3, for: first, cancelled: false))
        XCTAssertEqual(loads.presentation(index: 2, shown: 2), .ready)
        XCTAssertFalse(loads.retry(index: 3), "cannot refresh a different index while neighbour is not selected")
        let second = loads.begin(index: 3)
        XCTAssertEqual(loads.presentation(index: 3, shown: 2), .failed)
        XCTAssertTrue(loads.retry(index: 3))
        XCTAssertFalse(loads.accepts(second, for: 3, cancelled: false))
        XCTAssertFalse(loads.recordFailure(index: 1, for: first, cancelled: false))
        XCTAssertTrue(loads.failed.isEmpty)
    }
}
