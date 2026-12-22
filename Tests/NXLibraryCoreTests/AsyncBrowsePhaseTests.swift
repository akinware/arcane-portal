import Foundation
import XCTest
@testable import NXLibraryCore

final class AsyncBrowsePhaseTests: XCTestCase {
    func testPhasePredicatesAndErrorMessage() {
        XCTAssertTrue(AsyncBrowsePhase.idle.isIdle)
        XCTAssertFalse(AsyncBrowsePhase.idle.isLoading)
        XCTAssertNil(AsyncBrowsePhase.idle.errorMessage)

        XCTAssertTrue(AsyncBrowsePhase.loading.isLoading)
        XCTAssertFalse(AsyncBrowsePhase.loading.isFailed)

        XCTAssertTrue(AsyncBrowsePhase.loaded.isLoaded)
        XCTAssertTrue(AsyncBrowsePhase.empty.isEmpty)

        let failed = AsyncBrowsePhase.failed("Network unreachable")
        XCTAssertTrue(failed.isFailed)
        XCTAssertFalse(failed.isEmpty)
        XCTAssertEqual(failed.errorMessage, "Network unreachable")
    }

    func testResolvePrefersLoadedItemsOverTransientFlags() {
        XCTAssertEqual(
            AsyncBrowsePhase.resolve(hasItems: true, isLoading: true, errorMessage: "Timeout", isIdle: true),
            .loaded
        )
    }

    func testResolveTransitionsAcrossIdleLoadingFailedAndEmpty() {
        XCTAssertEqual(
            AsyncBrowsePhase.resolve(hasItems: false, isLoading: false, errorMessage: nil, isIdle: true),
            .idle
        )
        XCTAssertEqual(
            AsyncBrowsePhase.resolve(hasItems: false, isLoading: true, errorMessage: "Old error", isIdle: false),
            .loading
        )
        XCTAssertEqual(
            AsyncBrowsePhase.resolve(hasItems: false, isLoading: false, errorMessage: "Server error", isIdle: false),
            .failed("Server error")
        )
        XCTAssertEqual(
            AsyncBrowsePhase.resolve(hasItems: false, isLoading: false, errorMessage: "   ", isIdle: false),
            .empty
        )
        XCTAssertEqual(
            AsyncBrowsePhase.resolve(hasItems: false, isLoading: false, errorMessage: nil, isIdle: false),
            .empty
        )
    }

    func testUserFacingMessageTranslatesCommonURLErrors() {
        let offline = AsyncBrowsePhase.userFacingMessage(for: URLError(.notConnectedToInternet), fallback: "Fallback")
        XCTAssertEqual(offline, L10n.text("You appear to be offline. Check your internet connection and try again."))

        let timeout = AsyncBrowsePhase.userFacingMessage(for: URLError(.timedOut), fallback: "Fallback")
        XCTAssertEqual(timeout, L10n.text("The request timed out. Check your connection and try again."))

        let host = AsyncBrowsePhase.userFacingMessage(for: URLError(.cannotConnectToHost), fallback: "Fallback")
        XCTAssertEqual(host, L10n.text("Could not reach the server. Try again in a moment."))

        let badResponse = AsyncBrowsePhase.userFacingMessage(for: URLError(.badServerResponse), fallback: "Fallback")
        XCTAssertEqual(badResponse, L10n.text("The service returned an unexpected response. Try again in a moment."))
    }

    func testUserFacingMessageUsesLocalizedDescriptionOrFallback() {
        struct CustomError: LocalizedError {
            let errorDescription: String?
        }

        let detailed = AsyncBrowsePhase.userFacingMessage(
            for: CustomError(errorDescription: "Steam App ID must be positive"),
            fallback: "Fallback"
        )
        XCTAssertEqual(detailed, "Steam App ID must be positive")

        let blank = AsyncBrowsePhase.userFacingMessage(
            for: CustomError(errorDescription: "   "),
            fallback: "Fallback"
        )
        XCTAssertEqual(blank, "Fallback")
    }
}
