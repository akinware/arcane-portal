import CoreGraphics

/// Selene's 1920x1080 design canvas. Lengths are written in canvas units and
/// multiplied by `scale`, which follows the smaller window axis.
public struct SeleneCanvas: Equatable {
    public static let design = CGSize(width: 1920, height: 1080)

    public let size: CGSize

    public init(size: CGSize) {
        self.size = CGSize(width: max(size.width, 0), height: max(size.height, 0))
    }

    public var scale: CGFloat {
        min(size.width / Self.design.width, size.height / Self.design.height)
    }

    /// The 16:9 stage, `design` scaled uniformly, centred inside `size`.
    public var stageSize: CGSize {
        CGSize(width: Self.design.width * scale, height: Self.design.height * scale)
    }

    public var stageOrigin: CGPoint {
        let stage = stageSize
        return CGPoint(x: (size.width - stage.width) / 2, y: (size.height - stage.height) / 2)
    }

    public func u(_ value: CGFloat) -> CGFloat {
        value * scale
    }

    /// Default minimum readable font size (in points) for `.seleneFont` text.
    public static let defaultMinimumFontSize: CGFloat = 11
    /// Minimum and maximum Dynamic Type multipliers applied to Selene typography.
    public static let minDynamicTypeScale: CGFloat = 0.82
    public static let maxDynamicTypeScale: CGFloat = 2.0
    /// WCAG 2.2 SC 2.5.8 minimum pointer target size in points.
    public static let minimumHitTarget: CGFloat = 24

    /// Clamps a Dynamic Type multiplier to `[minDynamicTypeScale, maxDynamicTypeScale]`.
    public static func clampedDynamicTypeScale(_ factor: CGFloat) -> CGFloat {
        guard factor.isFinite else { return 1 }
        return min(maxDynamicTypeScale, max(minDynamicTypeScale, factor))
    }

    /// Font size in points for a Selene canvas font size, scaled by Dynamic Type (up to 200%)
    /// and floored at `minimum` (default 11pt).
    public func fontSize(_ value: CGFloat,
                         dynamicTypeScale: CGFloat = 1,
                         minimum: CGFloat = Self.defaultMinimumFontSize) -> CGFloat {
        max(minimum, u(value) * Self.clampedDynamicTypeScale(dynamicTypeScale))
    }
}

/// Centralized reduce-motion gating helper for Selene animations.
public enum SeleneMotion {
    /// Resolves `animation` to `nil` when `reduceMotion` is enabled.
    public static func resolve<T>(_ animation: T?, reduceMotion: Bool) -> T? {
        reduceMotion ? nil : animation
    }
}
