import Foundation
import XCTest
@testable import NXLibraryCore

final class GamePortErrorPresentationTests: XCTestCase {
    private struct RawError: LocalizedError {
        let errorDescription: String?
    }

    func testTranslatesNetworkErrorsIntoPlainCopy() {
        let offline = GamePortErrorPresentation.message(
            for: URLError(.notConnectedToInternet),
            fallback: "Fallback"
        )
        XCTAssertTrue(offline.localizedCaseInsensitiveContains("offline"))

        let timeout = GamePortErrorPresentation.message(
            for: URLError(.timedOut),
            fallback: "Fallback"
        )
        XCTAssertTrue(timeout.localizedCaseInsensitiveContains("timed out"))
    }

    func testTranslatesFileSystemAndPermissionErrors() {
        let permission = GamePortErrorPresentation.message(
            for: CocoaError(.fileWriteNoPermission),
            fallback: "Fallback"
        )
        XCTAssertTrue(permission.localizedCaseInsensitiveContains("permission"))

        let outOfSpace = GamePortErrorPresentation.message(
            for: POSIXError(.ENOSPC),
            fallback: "Fallback"
        )
        XCTAssertTrue(outOfSpace.localizedCaseInsensitiveContains("disk space"))

        let readOnly = GamePortErrorPresentation.message(
            for: CocoaError(.fileWriteVolumeReadOnly),
            fallback: "Fallback"
        )
        XCTAssertTrue(readOnly.localizedCaseInsensitiveContains("read-only"))
    }

    func testFallsBackForRawSwiftAndProcessDescriptions() {
        let fallback = "GamePort could not complete the self-test. Try again."
        let processErr = RawError(errorDescription: "GamePortError.process(\"Bridge probe\", 1)")
        XCTAssertEqual(GamePortErrorPresentation.message(for: processErr, fallback: fallback), fallback)

        let domainErr = RawError(errorDescription: "The operation couldn’t be completed. (GamePortKit.GamePortError error 3.)")
        XCTAssertEqual(GamePortErrorPresentation.message(for: domainErr, fallback: fallback), fallback)
    }

    func testPreservesReadableLocalizedErrorMessages() {
        let readable = RawError(errorDescription: "Steam is not signed in on this Mac.")
        XCTAssertEqual(
            GamePortErrorPresentation.message(for: readable, fallback: "Fallback"),
            "Steam is not signed in on this Mac."
        )
    }

    func testStorageMoveOutcomePrioritizesCancellationOverThrownError() {
        let thrown = POSIXError(.ECANCELED)
        let outcome = GamePortStorageMoveOutcome.resolve(
            movedTo: nil,
            error: thrown,
            wasCancelled: true
        )
        XCTAssertEqual(outcome, .cancelled)
    }

    func testStorageMoveOutcomeReportsRealErrorWhenNotCancelled() {
        let outcome = GamePortStorageMoveOutcome.resolve(
            movedTo: nil,
            error: POSIXError(.ENOSPC),
            wasCancelled: false
        )
        if case .failed(let message) = outcome {
            XCTAssertTrue(message.localizedCaseInsensitiveContains("disk space"))
        } else {
            XCTFail("Expected .failed outcome, got \(outcome)")
        }
    }

    func testStorageMoveOutcomeReportsDestinationOnSuccess() {
        let url = URL(fileURLWithPath: "/Volumes/SSD/GamePort")
        let outcome = GamePortStorageMoveOutcome.resolve(
            movedTo: url,
            error: nil,
            wasCancelled: false
        )
        XCTAssertEqual(outcome, .moved(url))
    }

    func testGameErrorKeysScopeGamesAndProfilesIndependently() {
        let gameA = UUID()
        let gameB = UUID()
        var errors: [GamePortGameErrorKey: String] = [:]
        errors[.game(gameA)] = "Game A failed"
        errors[.profile("profile-1")] = "Profile 1 failed"

        XCTAssertEqual(errors[.game(gameA)], "Game A failed")
        XCTAssertNil(errors[.game(gameB)])
        XCTAssertEqual(errors[.profile("profile-1")], "Profile 1 failed")
        XCTAssertNil(errors[.profile("profile-2")])
    }
}
