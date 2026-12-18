import Foundation

/// A Selene colour palette (ported from Selene's theme/Palettes, MIT). Colours are 0xRRGGBB.
public struct SelenePalette: Codable, Equatable, Identifiable {
    public enum Mode: String, Codable { case dark, light }

    public struct BaseGradient: Codable, Equatable {
        public enum Kind: String, Codable { case linear, radial }
        public struct Stop: Codable, Equatable {
            public var color: UInt32
            public var location: Double
            public init(color: UInt32, location: Double) {
                self.color = color
                self.location = location
            }
        }
        public var kind: Kind
        public var stops: [Stop]
        public init(kind: Kind, stops: [Stop]) {
            self.kind = kind
            self.stops = stops
        }
    }

    public var id: String
    public var name: String
    public var mode: Mode
    public var focus: UInt32
    public var onFocus: UInt32
    public var ink: UInt32
    public var scrim: UInt32
    public var glass: UInt32
    public var glyph: UInt32
    public var success: UInt32
    public var moonlight: String? = nil
    public var surface: MoonlightSurface { MoonlightSurface(rawValue: moonlight ?? "") ?? .classic }
    public var base: BaseGradient

    /// Built-in Selene palette, used when palettes.json is unavailable.
    public static let fallback = SelenePalette(
        id: "selene", name: AppIdentity.name, mode: .dark,
        focus: 0xFFFFFF, onFocus: 0x111111, ink: 0xFFFFFF, scrim: 0x000000,
        glass: 0x14181F, glyph: 0x9CCBFF, success: 0x3DDC84,
        base: .init(kind: .linear, stops: [
            .init(color: 0x17244A, location: 0),
            .init(color: 0x0C142C, location: 0.45),
            .init(color: 0x05080F, location: 1)
        ])
    )
}

public enum SelenePaletteCatalog {
    /// The theme Arcane starts in, first in the picker.
    public static let defaultID = "selene"

    /// The picker's order: the default first, then the rest by name.
    public static func pickerOrder(_ palettes: [SelenePalette]) -> [SelenePalette] {
        palettes.filter { $0.id == defaultID }
            + palettes.filter { $0.id != defaultID }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func load(from url: URL) throws -> [SelenePalette] {
        try JSONDecoder().decode([SelenePalette].self, from: Data(contentsOf: url))
    }

    public static func resolve(_ id: String, in palettes: [SelenePalette]) -> SelenePalette {
        palettes.first { $0.id == id }
            ?? palettes.first { $0.id == defaultID }
            ?? .fallback
    }
}

/// WCAG 2.2 sRGB relative luminance, alpha compositing, and contrast ratio helpers for 0xRRGGBB colors.
public enum SeleneContrast {
    public struct RGB: Equatable {
        public var r: Double
        public var g: Double
        public var b: Double

        public init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        public init(hex: UInt32) {
            self.r = Double((hex >> 16) & 0xFF) / 255.0
            self.g = Double((hex >> 8) & 0xFF) / 255.0
            self.b = Double(hex & 0xFF) / 255.0
        }
    }

    /// Alpha-composites `foreground` at `alpha` over opaque `background` in sRGB space.
    public static func composite(_ foreground: RGB, alpha: Double, over background: RGB) -> RGB {
        let a = min(max(alpha, 0), 1)
        return RGB(
            r: foreground.r * a + background.r * (1 - a),
            g: foreground.g * a + background.g * (1 - a),
            b: foreground.b * a + background.b * (1 - a)
        )
    }

    /// WCAG 2.2 relative luminance for an sRGB color (0...1).
    public static func relativeLuminance(of color: RGB) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(color.r) + 0.7152 * linearize(color.g) + 0.0722 * linearize(color.b)
    }

    /// WCAG 2.2 relative luminance for a 0xRRGGBB hex color.
    public static func relativeLuminance(of hex: UInt32) -> Double {
        relativeLuminance(of: RGB(hex: hex))
    }

    /// WCAG 2.2 contrast ratio between two opaque sRGB colors (1...21).
    public static func contrastRatio(_ first: RGB, _ second: RGB) -> Double {
        let l1 = relativeLuminance(of: first)
        let l2 = relativeLuminance(of: second)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// WCAG 2.2 contrast ratio between two opaque 0xRRGGBB hex colors.
    public static func contrastRatio(_ first: UInt32, _ second: UInt32) -> Double {
        contrastRatio(RGB(hex: first), RGB(hex: second))
    }

    /// WCAG 2.2 contrast ratio of `foreground` at `alpha` composited over `background`.
    public static func contrastRatio(foreground: RGB, alpha: Double = 1.0, over background: RGB) -> Double {
        contrastRatio(composite(foreground, alpha: alpha, over: background), background)
    }
}
