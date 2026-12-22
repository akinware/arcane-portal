import SwiftUI
import NXLibraryCore

enum SeleneStepState: Equatable {
    case completed
    case active
    case pending

    var sfSymbol: String {
        switch self {
        case .completed: return "checkmark.circle.fill"
        case .active: return "record.circle"
        case .pending: return "circle"
        }
    }

    var accessibilityStateLabel: String {
        switch self {
        case .completed: return L10n.text("Completed")
        case .active: return L10n.text("Current")
        case .pending: return L10n.text("Pending")
        }
    }
}

struct SeleneStepItem: Identifiable, Equatable {
    let id: String
    let title: String
    let state: SeleneStepState
}

/// Shared ordered stage progress indicator with distinct shapes for completed, active, and
/// pending steps, Differentiate Without Color emphasis, and per-step VoiceOver state labels.
struct SeleneStepProgressView: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    let steps: [SeleneStepItem]

    var body: some View {
        HStack(spacing: canvas.u(6)) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepView(step)
                if index < steps.count - 1 {
                    connector(completed: step.state == .completed)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func stepView(_ step: SeleneStepItem) -> some View {
        HStack(spacing: canvas.u(5)) {
            SeleneDecorativeIcon(step.state.sfSymbol)
                .seleneFont(12, step.state == .active ? .bold : .semibold)
                .foregroundColor(iconColor(for: step.state))
            Text(step.title)
                .seleneFont(12, step.state == .active ? .bold : .regular)
                .foregroundColor(textColor(for: step.state))
        }
        .padding(.horizontal, differentiateWithoutColor && step.state == .active ? canvas.u(6) : 0)
        .padding(.vertical, differentiateWithoutColor && step.state == .active ? canvas.u(2) : 0)
        .overlay {
            if differentiateWithoutColor && step.state == .active {
                Capsule()
                    .strokeBorder(SeleneTheme.focus, lineWidth: max(1, canvas.u(1.5)))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(step.title)
        .accessibilityValue(step.state.accessibilityStateLabel)
    }

    @ViewBuilder
    private func connector(completed: Bool) -> some View {
        if completed {
            Rectangle()
                .fill(SeleneTheme.success.opacity(0.75))
                .frame(width: canvas.u(18), height: max(2, canvas.u(2)))
        } else {
            HStack(spacing: canvas.u(3)) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle()
                        .fill(SeleneTheme.ink25)
                        .frame(width: canvas.u(4), height: max(1, canvas.u(1.25)))
                }
            }
            .frame(width: canvas.u(18))
        }
    }

    private func iconColor(for state: SeleneStepState) -> Color {
        switch state {
        case .completed: return SeleneTheme.success
        case .active: return SeleneTheme.focus
        case .pending: return SeleneTheme.ink60
        }
    }

    private func textColor(for state: SeleneStepState) -> Color {
        switch state {
        case .completed: return SeleneTheme.ink75
        case .active: return SeleneTheme.ink
        case .pending: return SeleneTheme.ink60
        }
    }
}
