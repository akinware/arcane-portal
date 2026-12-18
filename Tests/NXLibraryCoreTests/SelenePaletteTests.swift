import XCTest
@testable import NXLibraryCore

final class SelenePaletteTests: XCTestCase {
    private var paletteURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Selene/palettes.json")
    }

    func testLoadsAll25Palettes() throws {
        let all = try SelenePaletteCatalog.load(from: paletteURL)
        XCTAssertEqual(all.count, 25)
        let ids = Set(all.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["selene", "white", "catppuccin-latte"]))
    }

    /// The picker: Selene, the default, first; then the rest by name.
    func testPickerOrderPutsTheDefaultFirstThenAlphabetical() throws {
        let ordered = SelenePaletteCatalog.pickerOrder(try SelenePaletteCatalog.load(from: paletteURL))
        XCTAssertEqual(ordered.first?.id, SelenePaletteCatalog.defaultID)
        XCTAssertEqual(SelenePaletteCatalog.defaultID, "selene")
        let rest = ordered.dropFirst().map(\.name)
        XCTAssertEqual(rest, rest.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        XCTAssertEqual(Array(rest.prefix(3)), ["Arcane Crystal", "Arcane Flow", "Catppuccin"])
        XCTAssertEqual(ordered.count, 25)
    }

    func testSelenePaletteValues() throws {
        let all = try SelenePaletteCatalog.load(from: paletteURL)
        let p = SelenePaletteCatalog.resolve("selene", in: all)
        XCTAssertEqual(p.name, AppIdentity.name)
        XCTAssertEqual(p.focus, 0xFFFFFF)
        XCTAssertEqual(p.onFocus, 0x111111)
        XCTAssertEqual(p.glass, 0x14181F)
        XCTAssertEqual(p.glyph, 0x9CCBFF)
        XCTAssertEqual(p.success, 0x3DDC84)
        XCTAssertEqual(p.base.kind, .radial)
        XCTAssertEqual(p.base.stops, [.init(color: 0x102A5C, location: 0), .init(color: 0x03081A, location: 1)])
    }

    func testBothArcaneSurfacesAreSelectableAndOldPalettesStayClassic() throws {
        let all = try SelenePaletteCatalog.load(from: paletteURL)
        XCTAssertEqual(SelenePaletteCatalog.resolve("selene", in: all).surface, .classic)
        XCTAssertEqual(SelenePaletteCatalog.resolve("arcane-crystal", in: all).surface, .arcane)
        XCTAssertEqual(SelenePaletteCatalog.resolve("arcane-flow", in: all).surface, .flow)
        XCTAssertEqual(SelenePaletteCatalog.resolve("white", in: all).surface, .classic)
        var settings = AppSettings()
        settings.colorThemeID = "arcane-flow"
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).colorThemeID, "arcane-flow")
    }

    func testUnknownIdFallsBackToSelene() throws {
        let all = try SelenePaletteCatalog.load(from: paletteURL)
        XCTAssertEqual(SelenePaletteCatalog.resolve("nope", in: all).id, "selene")
    }

    func testMissingFileUsesFallback() {
        XCTAssertThrowsError(try SelenePaletteCatalog.load(from: URL(fileURLWithPath: "/nonexistent/palettes.json")))
        XCTAssertEqual(SelenePaletteCatalog.resolve("selene", in: []), .fallback)
        XCTAssertEqual(SelenePalette.fallback.surface, .classic)
        XCTAssertEqual(SelenePalette.fallback.base.kind, .linear)
        XCTAssertEqual(SelenePalette.fallback.base.stops, [
            .init(color: 0x17244A, location: 0), .init(color: 0x0C142C, location: 0.45),
            .init(color: 0x05080F, location: 1)
        ])
    }

    func testSettingsDecodeWithoutColorTheme() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(settings.colorThemeID, "selene")
        XCTAssertEqual(SelenePaletteCatalog.resolve(settings.colorThemeID, in: []).surface, .classic)
    }

    func testContrastMathSanity() {
        XCTAssertEqual(SeleneContrast.relativeLuminance(of: 0x000000), 0.0, accuracy: 0.0001)
        XCTAssertEqual(SeleneContrast.relativeLuminance(of: 0xFFFFFF), 1.0, accuracy: 0.0001)
        XCTAssertEqual(SeleneContrast.contrastRatio(0xFFFFFF, 0x000000), 21.0, accuracy: 0.01)
        XCTAssertEqual(SeleneContrast.contrastRatio(0x7F7F7F, 0x7F7F7F), 1.0, accuracy: 0.0001)
        let half = SeleneContrast.composite(SeleneContrast.RGB(hex: 0xFFFFFF), alpha: 0.5, over: SeleneContrast.RGB(hex: 0x000000))
        XCTAssertEqual(half.r, 0.5, accuracy: 0.0001)
        XCTAssertEqual(half.g, 0.5, accuracy: 0.0001)
        XCTAssertEqual(half.b, 0.5, accuracy: 0.0001)
    }

    func testAll25PalettesMeetWCAG22Contrast() throws {
        let all = try SelenePaletteCatalog.load(from: paletteURL)
        XCTAssertEqual(all.count, 25)

        let textMinimum = 4.5
        let uiMinimum = 3.0

        for palette in all {
            let scrim = SeleneContrast.RGB(hex: palette.scrim)
            let glassRaw = SeleneContrast.RGB(hex: palette.glass)
            let ink = SeleneContrast.RGB(hex: palette.ink)
            let focus = SeleneContrast.RGB(hex: palette.focus)
            let onFocus = SeleneContrast.RGB(hex: palette.onFocus)
            let glyph = SeleneContrast.RGB(hex: palette.glyph)
            let success = SeleneContrast.RGB(hex: palette.success)

            XCTAssertFalse(palette.base.stops.isEmpty, "\(palette.id): base gradient must have stops")

            let onFocusRatio = SeleneContrast.contrastRatio(onFocus, focus)
            XCTAssertGreaterThanOrEqual(
                onFocusRatio, textMinimum,
                "\(palette.id): onFocus on focus contrast \(String(format: "%.2f", onFocusRatio)):1 < 4.5:1"
            )

            for (index, stop) in palette.base.stops.enumerated() {
                // SeleneBackdrop composites baseGradient at 0.6 opacity over scrim.
                let backdrop = SeleneContrast.composite(SeleneContrast.RGB(hex: stop.color), alpha: 0.6, over: scrim)
                let glass = SeleneContrast.composite(glassRaw, alpha: 0.75, over: backdrop)
                let glassLight = SeleneContrast.composite(glassRaw, alpha: 0.45, over: backdrop)
                let segmentedUnselectedBg = SeleneContrast.composite(ink, alpha: 0.055, over: glass)

                let inkOnBackdrop = SeleneContrast.contrastRatio(foreground: ink, over: backdrop)
                XCTAssertGreaterThanOrEqual(
                    inkOnBackdrop, textMinimum,
                    "\(palette.id) stop \(index): ink on backdrop \(String(format: "%.2f", inkOnBackdrop)):1 < 4.5:1"
                )

                let inkOnGlass = SeleneContrast.contrastRatio(foreground: ink, over: glass)
                XCTAssertGreaterThanOrEqual(
                    inkOnGlass, textMinimum,
                    "\(palette.id) stop \(index): ink on glass \(String(format: "%.2f", inkOnGlass)):1 < 4.5:1"
                )

                let ink60OnBackdrop = SeleneContrast.contrastRatio(foreground: ink, alpha: 0.60, over: backdrop)
                XCTAssertGreaterThanOrEqual(
                    ink60OnBackdrop, textMinimum,
                    "\(palette.id) stop \(index): ink60 on backdrop \(String(format: "%.2f", ink60OnBackdrop)):1 < 4.5:1"
                )

                let ink60OnGlass = SeleneContrast.contrastRatio(foreground: ink, alpha: 0.60, over: glass)
                XCTAssertGreaterThanOrEqual(
                    ink60OnGlass, textMinimum,
                    "\(palette.id) stop \(index): ink60 on glass \(String(format: "%.2f", ink60OnGlass)):1 < 4.5:1"
                )

                let ink60OnGlassLight = SeleneContrast.contrastRatio(foreground: ink, alpha: 0.60, over: glassLight)
                XCTAssertGreaterThanOrEqual(
                    ink60OnGlassLight, textMinimum,
                    "\(palette.id) stop \(index): ink60 on glassLight \(String(format: "%.2f", ink60OnGlassLight)):1 < 4.5:1"
                )

                let ink75OnSegmented = SeleneContrast.contrastRatio(foreground: ink, alpha: 0.75, over: segmentedUnselectedBg)
                XCTAssertGreaterThanOrEqual(
                    ink75OnSegmented, textMinimum,
                    "\(palette.id) stop \(index): ink75 on SeleneSegmented \(String(format: "%.2f", ink75OnSegmented)):1 < 4.5:1"
                )

                let focusOnBackdrop = SeleneContrast.contrastRatio(foreground: focus, over: backdrop)
                XCTAssertGreaterThanOrEqual(
                    focusOnBackdrop, uiMinimum,
                    "\(palette.id) stop \(index): focus on backdrop \(String(format: "%.2f", focusOnBackdrop)):1 < 3.0:1"
                )

                let focusOnGlass = SeleneContrast.contrastRatio(foreground: focus, over: glass)
                XCTAssertGreaterThanOrEqual(
                    focusOnGlass, uiMinimum,
                    "\(palette.id) stop \(index): focus on glass \(String(format: "%.2f", focusOnGlass)):1 < 3.0:1"
                )

                let glyphOnBackdrop = SeleneContrast.contrastRatio(foreground: glyph, over: backdrop)
                XCTAssertGreaterThanOrEqual(
                    glyphOnBackdrop, uiMinimum,
                    "\(palette.id) stop \(index): glyph on backdrop \(String(format: "%.2f", glyphOnBackdrop)):1 < 3.0:1"
                )

                let glyphOnGlass = SeleneContrast.contrastRatio(foreground: glyph, over: glass)
                XCTAssertGreaterThanOrEqual(
                    glyphOnGlass, uiMinimum,
                    "\(palette.id) stop \(index): glyph on glass \(String(format: "%.2f", glyphOnGlass)):1 < 3.0:1"
                )

                let successOnBackdrop = SeleneContrast.contrastRatio(foreground: success, over: backdrop)
                XCTAssertGreaterThanOrEqual(
                    successOnBackdrop, uiMinimum,
                    "\(palette.id) stop \(index): success on backdrop \(String(format: "%.2f", successOnBackdrop)):1 < 3.0:1"
                )

                let successOnGlass = SeleneContrast.contrastRatio(foreground: success, over: glass)
                XCTAssertGreaterThanOrEqual(
                    successOnGlass, uiMinimum,
                    "\(palette.id) stop \(index): success on glass \(String(format: "%.2f", successOnGlass)):1 < 3.0:1"
                )
            }
        }
    }
}
