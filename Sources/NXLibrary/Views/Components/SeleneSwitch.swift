import SwiftUI
import NXLibraryCore

struct SeleneSwitch: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.nxAppLocale) private var localization
    @Binding var isOn: Bool
    var label: String? = nil

    var body: some View {
        let control = Button {
            isOn.toggle()
            SoundEffectService.shared.play(.key)
        } label: {
            Capsule()
                .fill(isOn ? SeleneTheme.focus : SeleneTheme.ink.opacity(0.13))
                .overlay {
                    Capsule()
                        .strokeBorder(isOn ? Color.clear : SeleneTheme.ink60, lineWidth: canvas.u(1.5))
                }
                .frame(width: canvas.u(56), height: canvas.u(30))
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? SeleneTheme.onFocus : SeleneTheme.ink)
                        .frame(width: canvas.u(22), height: canvas.u(22))
                        .padding(canvas.u(4))
                }
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .seleneAnimation(SeleneTheme.quick, value: isOn)
        .accessibilityValue(isOn ? L10n.text("On", context: localization) : L10n.text("Off", context: localization))
        .accessibilityAddTraits(.isButton)

        if let label, !label.isEmpty {
            control.accessibilityLabel(label)
        } else {
            control
        }
    }
}
