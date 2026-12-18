@testable import NXLibraryCore
import XCTest

final class SmokeTests: XCTestCase {
    func testCoreVersion() {
        XCTAssertEqual(NXLibraryCore.version, "0.1.0")
    }
}
