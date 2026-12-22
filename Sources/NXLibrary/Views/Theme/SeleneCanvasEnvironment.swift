import SwiftUI
import NXLibraryCore

private struct SeleneCanvasKey: EnvironmentKey {
    static let defaultValue = SeleneCanvas(size: SeleneCanvas.design)
}

private struct SeleneMinimumFontKey: EnvironmentKey {
    static let defaultValue: CGFloat = SeleneCanvas.defaultMinimumFontSize
}

extension DynamicTypeSize {
    /// Proportional scale factor for Selene typography, supporting up to 200% growth (WCAG 2.2 SC 1.4.4).
    var seleneScaleFactor: CGFloat {
        switch self {
        case .xSmall: return 0.82
        case .small: return 0.88
        case .medium: return 0.94
        case .large: return 1.0
        case .xLarge: return 1.12
        case .xxLarge: return 1.24
        case .xxxLarge: return 1.36
        case .accessibility1: return 1.50
        case .accessibility2: return 1.65
        case .accessibility3: return 1.80
        case .accessibility4: return 1.90
        case .accessibility5: return SeleneCanvas.maxDynamicTypeScale
        @unknown default: return 1.0
        }
    }
}

extension EnvironmentValues {
    var seleneMinimumFont: CGFloat {
        get { self[SeleneMinimumFontKey.self] }
        set { self[SeleneMinimumFontKey.self] = newValue }
    }
    var seleneCanvas: SeleneCanvas {
        get { self[SeleneCanvasKey.self] }
        set { self[SeleneCanvasKey.self] = newValue }
    }
}

private struct SeleneFontModifier: ViewModifier {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneMinimumFont) private var minimum
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let size: CGFloat
    let weight: Font.Weight
    var design: Font.Design = .default

    func body(content: Content) -> some View {
        let resolved = canvas.fontSize(size, dynamicTypeScale: dynamicTypeSize.seleneScaleFactor, minimum: minimum)
        content.font(.system(size: resolved, weight: weight, design: design))
    }
}

private struct SeleneCanvasRoot: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .frame(width: proxy.size.width, height: proxy.size.height)
                .environment(\.seleneCanvas, SeleneCanvas(size: proxy.size))
        }
        // Full bleed under the hidden title bar: windowed looks like full screen.
        .ignoresSafeArea()
    }
}

extension View {
    /// System font sized in Selene canvas units.
    func seleneFont(_ size: CGFloat, _ weight: Font.Weight = .regular,
                    design: Font.Design = .default) -> some View {
        modifier(SeleneFontModifier(size: size, weight: weight, design: design))
    }

    /// Measures the available space and publishes it as `seleneCanvas`.
    func seleneCanvasRoot() -> some View {
        modifier(SeleneCanvasRoot())
    }
}
