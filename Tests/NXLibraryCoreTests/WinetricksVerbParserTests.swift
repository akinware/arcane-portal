import XCTest
@testable import NXLibraryCore

final class WinetricksVerbParserTests: XCTestCase {
    func testParseSplitsWhitespaceAndCommasAndDeduplicates() throws {
        let parsed = try WinetricksVerbParser.parse("  vcrun2022, d3dcompiler_47\nVCRUN2022 , corefonts ")
        XCTAssertEqual(parsed, ["vcrun2022", "d3dcompiler_47", "corefonts"])
    }

    func testParseRejectsEmptyInput() {
        XCTAssertThrowsError(try WinetricksVerbParser.parse("   , \n\t ")) { error in
            XCTAssertEqual(error as? WinetricksVerbValidationError, .empty)
        }
    }

    func testParseRejectsUnsafeVerbsAndFlags() {
        for bad in ["-q", "--force", "../evil", "foo/bar", "vcrun;rm", "a$b", ".hidden"] {
            XCTAssertThrowsError(try WinetricksVerbParser.parse(bad), "Expected \(bad) to fail") { error in
                XCTAssertEqual(error as? WinetricksVerbValidationError, .invalidVerb(bad))
            }
        }
    }

    func testTogglingAddsAndRemovesCaseInsensitively() {
        let added = WinetricksVerbParser.toggling("vcrun2022", in: "d3dcompiler_47")
        XCTAssertEqual(added, "d3dcompiler_47 vcrun2022")

        let removed = WinetricksVerbParser.toggling("VCRUN2022", in: added)
        XCTAssertEqual(removed, "d3dcompiler_47")
    }

    func testMissingBinaryMessageIncludesInstallGuidanceAndPaths() {
        let msg = WinetricksVerbParser.missingBinaryMessage(searchedPaths: ["/opt/homebrew/bin/winetricks"])
        XCTAssertTrue(msg.contains("brew install winetricks"))
        XCTAssertTrue(msg.contains("/opt/homebrew/bin/winetricks"))
    }
}
