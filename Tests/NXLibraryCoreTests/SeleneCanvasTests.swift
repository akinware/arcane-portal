import XCTest
import CoreGraphics
@testable import NXLibraryCore

final class SeleneCanvasTests: XCTestCase {
    func testScaleIsMinOfAxes() {
        XCTAssertEqual(SeleneCanvas(size: CGSize(width: 1920, height: 1080)).scale, 1)
        XCTAssertEqual(SeleneCanvas(size: CGSize(width: 1440, height: 900)).scale, 0.75)
        XCTAssertEqual(SeleneCanvas(size: CGSize(width: 3440, height: 1440)).scale, 1440.0 / 1080.0, accuracy: 0.0001)
    }

    func testUnitsScale() {
        XCTAssertEqual(SeleneCanvas(size: CGSize(width: 1440, height: 900)).u(19), 14.25, accuracy: 0.0001)
    }

    func testStageIsCentered16by9() {
        let c = SeleneCanvas(size: CGSize(width: 3440, height: 1440))
        XCTAssertEqual(c.stageSize.width, 2560, accuracy: 0.01)
        XCTAssertEqual(c.stageSize.height, 1440, accuracy: 0.01)
        XCTAssertEqual(c.stageOrigin.x, 440, accuracy: 0.01)
        XCTAssertEqual(c.stageOrigin.y, 0, accuracy: 0.01)
    }

    func testMinimumWindowAndZero() {
        XCTAssertEqual(SeleneCanvas(size: CGSize(width: 1100, height: 700)).scale, 1100.0 / 1920.0, accuracy: 0.0001)
        XCTAssertEqual(SeleneCanvas(size: .zero).scale, 0)
    }

    func testFontSizePreservesDesignAtDefaultDynamicType() {
        let canvas = SeleneCanvas(size: SeleneCanvas.design)
        XCTAssertEqual(canvas.fontSize(15, dynamicTypeScale: 1.0), 15, accuracy: 0.0001)
        XCTAssertEqual(canvas.fontSize(24, dynamicTypeScale: 1.0), 24, accuracy: 0.0001)
    }

    func testFontSizeScalesUpTo200PercentAndClamps() {
        let canvas = SeleneCanvas(size: SeleneCanvas.design)
        XCTAssertEqual(canvas.fontSize(15, dynamicTypeScale: 2.0), 30, accuracy: 0.0001)
        XCTAssertEqual(canvas.fontSize(15, dynamicTypeScale: 3.5), 30, accuracy: 0.0001)
        XCTAssertEqual(canvas.fontSize(15, dynamicTypeScale: 0.1), 15 * SeleneCanvas.minDynamicTypeScale, accuracy: 0.0001)
        XCTAssertEqual(canvas.fontSize(15, dynamicTypeScale: .nan), 15, accuracy: 0.0001)
    }

    func testFontSizeRespectsDefault11ptFloorOnSmallWindow() {
        let small = SeleneCanvas(size: CGSize(width: 1100, height: 700))
        XCTAssertEqual(SeleneCanvas.defaultMinimumFontSize, 11)
        XCTAssertEqual(small.fontSize(15, dynamicTypeScale: 1.0), 11, accuracy: 0.0001)
        XCTAssertEqual(SeleneCanvas(size: .zero).fontSize(15, dynamicTypeScale: 1.0), 11, accuracy: 0.0001)
        XCTAssertEqual(small.fontSize(15, dynamicTypeScale: 1.0, minimum: 12), 12, accuracy: 0.0001)
        // At 200% Dynamic Type on a small window, scaled size rises above the floor.
        XCTAssertGreaterThan(small.fontSize(15, dynamicTypeScale: 2.0), 11)
    }

    func testMinimumHitTargetIs24Points() {
        XCTAssertEqual(SeleneCanvas.minimumHitTarget, 24)
    }

    func testSeleneMotionResolvesNilWhenReduceMotionEnabled() {
        XCTAssertEqual(SeleneMotion.resolve("quick", reduceMotion: false), "quick")
        XCTAssertNil(SeleneMotion.resolve("quick", reduceMotion: true))
        XCTAssertNil(SeleneMotion.resolve(String?.none, reduceMotion: false))
    }
}
