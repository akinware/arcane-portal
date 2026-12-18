import NXLibraryCore
import SwiftUI

struct SettingsControllersSection: View {
    @ObservedObject var settings: AppSettingsStore
    let onActions: ([SettingsRowAction]) -> Void
    let onViewControls: () -> Void

    @ObservedObject private var controller = GameControllerService.shared
    @Environment(\.nxAppLocale) private var localization

    var body: some View {
        VStack(spacing: 9) {
            SettingsSubheading(L10n.text("Library controls"))
            SeleneRow("Gamepad",
                      subtitle: controller.isGamepadConnected
                          ? controller.activeControllerName
                          : "Connect a controller and press Detect.") {
                HStack(spacing: 10) {
                    Text(controller.isGamepadConnected ? L10n.text("Connected") : L10n.text("Not connected"))
                        .seleneFont(13, .semibold)
                        .foregroundColor(controller.isGamepadConnected ? SeleneTheme.success : SeleneTheme.ink60)
                    Button(L10n.text("Detect")) { controller.refreshControllers() }
                        .buttonStyle(.plain)
                        .seleneFont(14, .semibold)
                        .foregroundColor(SeleneTheme.glyph)
                }
            }

            SeleneButtonRow("Button layout",
                            subtitle: "Library & game",
                            buttonTitle: "View") {
                onViewControls()
            }

            SeleneRow("Stick navigation deadzone",
                      subtitle: "Library navigation",
                      info: "Adjusts minimum thumbstick deflection needed to trigger menu navigation. Increase if your analog stick has slight drift causing unintended scrolling.") {
                let deadzoneText = String(format: "%.2f", controller.deadzone)
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { Double(controller.deadzone) },
                        set: { controller.deadzone = Float($0) }
                    ), in: 0.10 ... 0.80, step: 0.01)
                        .frame(width: 170)
                        .accessibilityLabel(L10n.text("Stick navigation deadzone", context: localization))
                        .accessibilityValue(deadzoneText)
                    Text(deadzoneText)
                        .seleneFont(13, .semibold, design: .monospaced)
                        .foregroundColor(SeleneTheme.glyph)
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
        .onAppear(perform: publishActions)
        .onChange(of: controller.deadzone) { publishActions() }
    }

    private func publishActions() {
        onActions([
            .init(id: "detect", title: "Gamepad") {
                controller.refreshControllers()
            },
            .init(id: "layout", title: "Button layout") {
                onViewControls()
            },
            .value("deadzone", "Stick navigation deadzone") { step in
                controller.deadzone = min(0.80, max(0.10, controller.deadzone + 0.05 * Float(step)))
            }
        ])
    }
}
