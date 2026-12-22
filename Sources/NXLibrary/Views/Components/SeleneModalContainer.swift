import SwiftUI

/// Holds the latest Tab-cycle callback for a `SeleneModalContainer` instance.
/// Returns `false` when no callback is attached so native Tab / Shift-Tab navigation is preserved.
final class SeleneModalTabHandlerBox {
    var onTab: ((Bool) -> Void)?

    func handleTab(reverse: Bool) -> Bool {
        guard let onTab else { return false }
        onTab(reverse)
        return true
    }
}

/// Tracks active custom modal overlays in LIFO order so keyboard Tab / Shift-Tab
/// stays contained inside the topmost modal instead of escaping to obscured layers.
@MainActor
final class SeleneModalFocusRegistry {
    static let shared = SeleneModalFocusRegistry()

    private struct Entry {
        let id: UUID
        let onTab: ((Bool) -> Bool)?
        let onRestoreFocus: (() -> Void)?
    }

    private var entries: [Entry] = []

    var hasActiveModal: Bool { !entries.isEmpty }
    var topModalID: UUID? { entries.last?.id }

    func register(
        id: UUID,
        onTab: ((Bool) -> Bool)? = nil,
        onRestoreFocus: (() -> Void)? = nil
    ) {
        entries.removeAll { $0.id == id }
        entries.append(Entry(id: id, onTab: onTab, onRestoreFocus: onRestoreFocus))
    }

    func unregister(id: UUID) {
        let wasTop = entries.last?.id == id
        entries.removeAll { $0.id == id }
        if wasTop {
            entries.last?.onRestoreFocus?()
        }
    }

    /// Routes Tab (`reverse == false`) or Shift-Tab (`reverse == true`) to the topmost modal.
    /// Returns `true` only when the topmost modal defines a Tab handler and consumes the key event;
    /// returns `false` when no modal is active or the topmost modal uses native focus navigation.
    @discardableResult
    func handleTab(reverse: Bool) -> Bool {
        guard let top = entries.last, let onTab = top.onTab else { return false }
        return onTab(reverse)
    }
}

/// Shared modal accessibility and focus containment modifier for custom Selene `ZStack` dialogs and overlays.
/// Exposes `.isModal`, contains child elements, moves initial VoiceOver focus into the modal on appear,
/// restores focus on dismissal, and routes Tab / Shift-Tab to `onTabCycle` when provided (or preserves
/// native focus navigation inside the modal container when `onTabCycle` is `nil`).
struct SeleneModalContainer: ViewModifier {
    var enabled = true
    var onTabCycle: ((Bool) -> Void)? = nil

    @AccessibilityFocusState private var isModalFocused: Bool
    @State private var modalID = UUID()
    @State private var focusTask: Task<Void, Never>?
    @State private var tabBox = SeleneModalTabHandlerBox()

    private func scheduleModalFocus(yieldFirst: Bool = false) {
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            if yieldFirst {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            isModalFocused = true
        }
    }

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
                        SeleneModalFocusRegistry.shared.register(
                            id: modalID,
                            onTab: { [weak tabBox] reverse in
                                tabBox?.handleTab(reverse: reverse) ?? false
                            },
                            onRestoreFocus: {
                                scheduleModalFocus(yieldFirst: true)
                            }
                        )
                        scheduleModalFocus()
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
