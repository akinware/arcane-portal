import XCTest
@testable import NXLibraryCore

final class FindGameSearchStateTests: XCTestCase {
    func testBlankInputSkipsSearchAndNeverShowsEmptyMatchMessage() {
        for query in ["", " ", "\t", "\n", "\r\n", " \n\t ", "\u{00A0}"] {
            XCTAssertTrue(FindGameSearchState.isBlank(query), String(reflecting: query))
            XCTAssertEqual(FindGameSearchState.presentation(query: query, resultCount: 0), .idle)
            XCTAssertEqual(FindGameSearchState.presentation(query: query, resultCount: 12), .idle)
        }
    }

    func testTypingClearingAndReenteringSearchTransitions() {
        let transitions: [(String, Int, FindGameSearchState)] = [
            ("", 0, .idle),
            (" \t", 0, .idle),
            ("  Café Racer ", 3, .matches(3)),
            ("  no match ", 0, .noMatches),
            ("\n", 12, .idle),
            (" \t", 0, .idle),
            ("  Café Racer ", 3, .matches(3)),
            ("", 0, .idle)
        ]
        for (query, count, expected) in transitions {
            XCTAssertEqual(FindGameSearchState.presentation(query: query, resultCount: count), expected)
        }
    }

    func testNonBlankInputIncludingInternalWhitespaceRemainsSearchable() {
        for query in ["  Café Racer ", "Café\nRacer", "  12345", "ゲーム"] {
            XCTAssertFalse(FindGameSearchState.isBlank(query))
            XCTAssertEqual(FindGameSearchState.presentation(query: query, resultCount: 0), .noMatches)
            XCTAssertEqual(FindGameSearchState.presentation(query: query, resultCount: 12), .matches(12))
        }
    }
}
