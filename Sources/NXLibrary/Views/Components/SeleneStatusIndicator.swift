import SwiftUI
import NXLibraryCore

enum SeleneStatusTone: Equatable {
    case success
    case warning
    case danger
    case neutral
    case muted

    var color: Color {
        switch self {
        case .success: return SeleneTheme.success
        case .warning: return SeleneTheme.untested
        case .danger: return SeleneTheme.danger
        case .neutral: return SeleneTheme.ink
        case .muted: return SeleneTheme.ink60
        }
    }
}

enum SeleneStatusAccessibilityMode: Equatable {
    /// Exposes `label` as `.accessibilityLabel` and `stateText` as `.accessibilityValue`.
    case value
    /// Exposes `"\(label), \(stateText)"` as a combined `.accessibilityLabel`.
    case combinedLabel
}

/// Shared status indicator pairing a semantic color with an SF Symbol and VoiceOver state text.
/// Scales with `seleneCanvas` by default (or accepts explicit point sizes for compact tile badges)
/// and adds explicit state text or stronger borders when macOS Differentiate Without Color is active.
struct SeleneStatusIndicator: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    let symbol: String
    let label: String
    let stateText: String
    let tone: SeleneStatusTone
    var labelColor: Color? = nil
    var labelWeight: Font.Weight = .regular
    var fontSize: CGFloat = 15
    var iconSize: CGFloat = 14
    var spacing: CGFloat = 6
    var explicitFontSize: CGFloat? = nil
    var explicitIconSize: CGFloat? = nil
    var explicitSpacing: CGFloat? = nil
    var showsStateTextWhenDifferentiating: Bool = true
    var accessibilityMode: SeleneStatusAccessibilityMode = .value

    private var resolvedSpacing: CGFloat {
        explicitSpacing ?? canvas.u(spacing)
    }

    private var resolvedIconFontSize: CGFloat {
        explicitIconSize ?? canvas.u(iconSize)
    }

    private var resolvedLabelFontSize: CGFloat {
        explicitFontSize ?? canvas.u(fontSize)
    }

    private var resolvedLabelColor: Color {
        labelColor ?? SeleneTheme.ink
    }

    var body: some View {
        HStack(spacing: resolvedSpacing) {
            Image(systemName: symbol)
                .font(.system(size: resolvedIconFontSize, weight: .semibold))
                .foregroundColor(tone.color)
                .accessibilityHidden(true)
            Text(label)
                .font(.system(size: resolvedLabelFontSize, weight: labelWeight))
                .foregroundColor(resolvedLabelColor)
                .lineLimit(1)
            if differentiateWithoutColor && showsStateTextWhenDifferentiating && !stateText.isEmpty {
                Text(stateText)
                    .font(.system(size: max(9, resolvedLabelFontSize - 2), weight: .semibold))
                    .foregroundColor(tone.color)
                    .lineLimit(1)
                    .padding(.horizontal, max(4, resolvedSpacing * 0.75))
                    .padding(.vertical, 1)
                    .overlay(
                        Capsule()
                            .strokeBorder(tone.color.opacity(0.75), lineWidth: 1)
                    )
            }
        }
        .accessibilityElement(children: .combine)
        .modifier(SeleneStatusAccessibilityModifier(
            label: label,
            stateText: stateText,
            mode: accessibilityMode
        ))
    }
}

private struct SeleneStatusAccessibilityModifier: ViewModifier {
    let label: String
    let stateText: String
    let mode: SeleneStatusAccessibilityMode

    func body(content: Content) -> some View {
        switch mode {
        case .value:
            content
                .accessibilityLabel(label)
                .accessibilityValue(stateText)
        case .combinedLabel:
            content
                .accessibilityLabel("\(label), \(stateText)")
        }
    }
}
