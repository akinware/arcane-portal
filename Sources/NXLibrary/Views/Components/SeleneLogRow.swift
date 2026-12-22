import SwiftUI
import NXLibraryCore

extension LogLevelColorToken {
    /// Semantic foreground color resolved against the active SeleneTheme palette.
    var color: Color {
        switch self {
        case .info: return SeleneTheme.ink75
        case .step: return SeleneTheme.ink
        case .success: return SeleneTheme.success
        case .warning: return SeleneTheme.untested
        case .error: return SeleneTheme.danger
        }
    }

    /// Muted foreground color for compact embedded log boxes.
    var mutedColor: Color {
        switch self {
        case .info, .step: return SeleneTheme.ink60
        case .success: return SeleneTheme.success
        case .warning: return SeleneTheme.untested.opacity(0.85)
        case .error: return SeleneTheme.danger
        }
    }
}

/// Shared log entry row for Console and Porting logs.
/// Always pairs semantic color with `LogLevel.sfSymbol`, adds a compact severity tag when
/// macOS Differentiate Without Color is enabled, and exposes a combined VoiceOver label.
struct SeleneLogRow: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    let entry: LogEntry
    var showsTimestamp: Bool = true
    var fontSize: CGFloat = 13
    var muted: Bool = false

    private var foreground: Color {
        muted ? entry.level.colorToken.mutedColor : entry.level.colorToken.color
    }

    private var accessibilityText: String {
        if showsTimestamp {
            return "\(entry.formattedTimestamp), \(entry.level.displayName): \(entry.message)"
        }
        return "\(entry.level.displayName): \(entry.message)"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: canvas.u(showsTimestamp ? 12 : 8)) {
            if showsTimestamp {
                Text(entry.formattedTimestamp)
                    .seleneFont(12, .regular, design: .monospaced)
                    .foregroundColor(SeleneTheme.ink60)
                    .frame(width: canvas.u(64), alignment: .leading)
            }
            SeleneDecorativeIcon(entry.level.sfSymbol)
                .seleneFont(max(11, fontSize - 1), .semibold)
                .foregroundColor(foreground)
                .frame(width: canvas.u(15), alignment: .center)
            if differentiateWithoutColor {
                Text(entry.level.shortPrefix)
                    .seleneFont(max(10, fontSize - 2), .semibold, design: .monospaced)
                    .foregroundColor(foreground)
                    .padding(.horizontal, canvas.u(5))
                    .padding(.vertical, canvas.u(1))
                    .overlay(
                        RoundedRectangle(cornerRadius: canvas.u(4), style: .continuous)
                            .strokeBorder(foreground.opacity(0.65), lineWidth: max(1, canvas.u(1)))
                    )
            }
            Text(entry.message)
                .seleneFont(fontSize, !muted && entry.level == .step ? .medium : .regular, design: .monospaced)
                .foregroundColor(foreground)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }
}
