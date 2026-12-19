import SwiftUI

/// Tracks active custom modal overlays in LIFO order so keyboard Tab / Shift-Tab
/// stays contained inside the topmost modal instead of escaping to obscured layers.
@MainActor
final class SeleneModalFocusRegistry {
    static let shared = SeleneModalFocusRegistry()

    private struct Entry {
        let id: UUID
        let onTab: (Bool) -> Void
    }

    private var entries: [Entry] = []

    var hasActiveModal: Bool { !entries.isEmpty }

    func register(id: UUID, onTab: @escaping (Bool) -> Void) {
        entries.removeAll { $0.id == id }
        entries.append(Entry(id: id, onTab: onTab))
    }

    func unregister(id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// Routes Tab (`reverse == false`) or Shift-Tab (`reverse == true`) to the topmost modal.
    /// Returns `true` when an active modal handled or trapped the key event.
    @discardableResult
    func handleTab(reverse: Bool) -> Bool {
        guard let top = entries.last else { return false }
        top.onTab(reverse)
        return true
    }
}

/// Shared modal accessibility and focus containment modifier for custom Selene `ZStack` dialogs and overlays.
/// Exposes `.isModal`, contains child elements, moves initial VoiceOver focus into the modal on appear,
/// restores focus on dismissal, and traps Tab / Shift-Tab navigation inside the active modal.
struct SeleneModalContainer: ViewModifier {
    private final class TabHandlerBox {
        var onTab: ((Bool) -> Void)?
    }

    var enabled = true
    var onTabCycle: ((Bool) -> Void)? = nil

    @AccessibilityFocusState private var isModalFocused: Bool
    @State private var modalID = UUID()
    @State private var focusTask: Task<Void, Never>?
    @State private var tabBox = TabHandlerBox()

    func body(content: Content) -> some View {
        if enabled {
            tabBox.onTab = onTabCycle
        }
        return Group {
            if enabled {
                content
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityFocused($isModalFocused)
                    .onAppear {
                        SeleneModalFocusRegistry.shared.register(id: modalID) { [weak tabBox] reverse in
                            tabBox?.onTab?(reverse)
                        }
                        focusTask?.cancel()
                        focusTask = Task { @MainActor in
                            isModalFocused = true
                        }
                    }
                    .onDisappear {
                        focusTask?.cancel()
                        focusTask = nil
                        isModalFocused = false
                        SeleneModalFocusRegistry.shared.unregister(id: modalID)
                    }
            } else {
                content
            }
        }
    }
}

extension View {
    /// Marks a custom `ZStack` modal overlay with `.isModal`, manages initial VoiceOver focus,
    /// and contains keyboard Tab / Shift-Tab cycling inside the modal.
    func seleneModalContainer(enabled: Bool = true, onTabCycle: ((Bool) -> Void)? = nil) -> some View {
        modifier(SeleneModalContainer(enabled: enabled, onTabCycle: onTabCycle))
    }
}
