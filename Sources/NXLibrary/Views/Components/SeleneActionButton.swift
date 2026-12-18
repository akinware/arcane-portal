import SwiftUI

/// Plain native Button wrapper for Selene interactive rows, cards, tiles, and footer hints.
/// Preserves exact Selene styling while exposing native button role, label, hint, value,
/// disabled state, and macOS Full Keyboard Access / VoiceOver activation.
struct SeleneActionButton<Label: View>: View {
    let action: () -> Void
    var accessibilityLabel: String? = nil
    var accessibilityHint: String? = nil
    var accessibilityValue: String? = nil
    var disabled: Bool = false
    @ViewBuilder let label: () -> Label

    init(
        accessibilityLabel: String? = nil,
        accessibilityHint: String? = nil,
        accessibilityValue: String? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.action = action
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
        self.accessibilityValue = accessibilityValue
        self.disabled = disabled
        self.label = label
    }

    var body: some View {
        Button(action: action) {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .optionalAccessibilityLabel(accessibilityLabel)
        .optionalAccessibilityHint(accessibilityHint)
        .optionalAccessibilityValue(accessibilityValue)
    }
}

private extension View {
    @ViewBuilder
    func optionalAccessibilityLabel(_ label: String?) -> some View {
        if let label, !label.isEmpty {
            accessibilityLabel(label)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalAccessibilityHint(_ hint: String?) -> some View {
        if let hint, !hint.isEmpty {
            accessibilityHint(hint)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalAccessibilityValue(_ value: String?) -> some View {
        if let value, !value.isEmpty {
            accessibilityValue(value)
        } else {
            self
        }
    }
}
