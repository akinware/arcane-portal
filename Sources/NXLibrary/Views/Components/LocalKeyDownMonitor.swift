import AppKit
import SwiftUI

/// Controls how `LocalKeyDownMonitor` treats key events while an `NSText` first responder is active.
enum LocalKeyDownTextFieldPolicy {
    /// Let AppKit deliver all key-down events to the active text field.
    case ignoreWhileEditing
    /// Invoke the view's handler even while an `NSText` field is editing so the view can handle
    /// custom exit keys (such as Esc, Return, Tab, or Down) and return `event` for normal typing.
    case allowCustomHandler
}

/// Shared AppKit modal, menu-tracking, sheet, text-field, and modifier guards for local event monitors.
enum LocalEventGuard {
    @MainActor
    static func canHandle(
        _ event: NSEvent,
        textFieldPolicy: LocalKeyDownTextFieldPolicy = .ignoreWhileEditing,
        allowSheetWindow: Bool = false
    ) -> Bool {
        canHandle(
            window: event.window,
            textFieldPolicy: textFieldPolicy,
            allowSheetWindow: allowSheetWindow
        )
    }

    @MainActor
    static func canHandle(
        window: NSWindow?,
        isMenuTracking: Bool? = nil,
        hasModalWindow: Bool? = nil,
        textFieldPolicy: LocalKeyDownTextFieldPolicy = .ignoreWhileEditing,
        allowSheetWindow: Bool = false
    ) -> Bool {
        let menuTracking = isMenuTracking ?? NativeMenuCommands.shared.isTracking
        let modalWindow = hasModalWindow ?? (NSApp?.modalWindow != nil)
        guard !menuTracking,
              let window,
              allowSheetWindow || !window.isSheet,
              window.attachedSheet == nil,
              !modalWindow else {
            return false
        }
        if textFieldPolicy == .ignoreWhileEditing, window.firstResponder is NSText {
            return false
        }
        return true
    }

    static func hasDisallowedModifiers(_ event: NSEvent) -> Bool {
        !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    }
}

/// Maps standard macOS virtual key codes to abstract `GamepadAction` values while letting views
/// selectively enable shortcut groups or override/suppress individual keys for fallthrough.
enum KeyDownActionMapper {
    static func action(
        for keyCode: UInt16,
        includeKeypadEnter: Bool = true,
        includeSecondaryShortcuts: Bool = false,
        includeTabShortcuts: Bool = false
    ) -> GamepadAction? {
        switch keyCode {
        case 123: return .navigateLeft
        case 124: return .navigateRight
        case 125: return .navigateDown
        case 126: return .navigateUp
        case 36, 49: return .confirm
        case 76: return includeKeypadEnter ? .confirm : nil
        case 53: return .cancel
        case 12: return includeTabShortcuts ? .tabPrevious : nil
        case 14: return includeTabShortcuts ? .tabNext : nil
        case 7: return includeSecondaryShortcuts ? .secondaryAction : nil
        case 16: return includeSecondaryShortcuts ? .contextAction : nil
        default: return nil
        }
    }

    static func action(
        for event: NSEvent,
        includeKeypadEnter: Bool = true,
        includeSecondaryShortcuts: Bool = false,
        includeTabShortcuts: Bool = false,
        override: ((UInt16, GamepadAction?) -> GamepadAction?)? = nil
    ) -> GamepadAction? {
        let mapped = action(
            for: event.keyCode,
            includeKeypadEnter: includeKeypadEnter,
            includeSecondaryShortcuts: includeSecondaryShortcuts,
            includeTabShortcuts: includeTabShortcuts
        )
        if let override {
            return override(event.keyCode, mapped)
        }
        return mapped
    }
}

private final class LocalEventMonitorBox {
    var token: Any?
    var isEnabled: @MainActor () -> Bool = { true }
    var textFieldPolicy: LocalKeyDownTextFieldPolicy = .ignoreWhileEditing
    var allowModifierKeys: Bool = false
    var allowSheetWindow: Bool = false
    var handler: @MainActor (NSEvent) -> NSEvent? = { $0 }

    deinit {
        remove()
    }

    func remove() {
        if let token {
            NSEvent.removeMonitor(token)
            self.token = nil
        }
    }
}

/// Owns a local `.keyDown` `NSEvent` monitor across `onAppear`/`onDisappear` and enforces
/// default AppKit modal, menu-tracking, sheet, text-field, and modifier-key safety guards.
@MainActor
struct LocalKeyDownMonitor: ViewModifier {
    let isEnabled: @MainActor () -> Bool
    let textFieldPolicy: LocalKeyDownTextFieldPolicy
    let allowModifierKeys: Bool
    let allowSheetWindow: Bool
    let handler: @MainActor (NSEvent) -> NSEvent?

    @State private var box = LocalEventMonitorBox()

    func body(content: Content) -> some View {
        box.isEnabled = isEnabled
        box.textFieldPolicy = textFieldPolicy
        box.allowModifierKeys = allowModifierKeys
        box.allowSheetWindow = allowSheetWindow
        box.handler = handler
        return content
            .onAppear(perform: install)
            .onDisappear(perform: remove)
    }

    private func install() {
        guard box.token == nil else { return }
        box.token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak box] event in
            guard let box,
                  box.isEnabled(),
                  LocalEventGuard.canHandle(
                    event,
                    textFieldPolicy: box.textFieldPolicy,
                    allowSheetWindow: box.allowSheetWindow
                  ) else {
                return event
            }
            if !box.allowModifierKeys, LocalEventGuard.hasDisallowedModifiers(event) {
                return event
            }
            return box.handler(event)
        }
    }

    private func remove() {
        box.remove()
    }
}

/// Owns a local `.scrollWheel` `NSEvent` monitor sharing `LocalEventGuard` modal safety checks.
@MainActor
struct LocalScrollWheelMonitor: ViewModifier {
    let isEnabled: @MainActor () -> Bool
    let textFieldPolicy: LocalKeyDownTextFieldPolicy
    let allowSheetWindow: Bool
    let handler: @MainActor (NSEvent) -> NSEvent?

    @State private var box = LocalEventMonitorBox()

    func body(content: Content) -> some View {
        box.isEnabled = isEnabled
        box.textFieldPolicy = textFieldPolicy
        box.allowSheetWindow = allowSheetWindow
        box.handler = handler
        return content
            .onAppear(perform: install)
            .onDisappear(perform: remove)
    }

    private func install() {
        guard box.token == nil else { return }
        box.token = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak box] event in
            guard let box,
                  box.isEnabled(),
                  LocalEventGuard.canHandle(
                    event,
                    textFieldPolicy: box.textFieldPolicy,
                    allowSheetWindow: box.allowSheetWindow
                  ) else {
                return event
            }
            return box.handler(event)
        }
    }

    private func remove() {
        box.remove()
    }
}

/// Owns a local `NSEvent` monitor for an arbitrary event mask sharing `LocalEventGuard` modal safety checks.
@MainActor
struct LocalEventMonitor: ViewModifier {
    let mask: NSEvent.EventTypeMask
    let isEnabled: @MainActor () -> Bool
    let textFieldPolicy: LocalKeyDownTextFieldPolicy
    let allowModifierKeys: Bool
    let allowSheetWindow: Bool
    let handler: @MainActor (NSEvent) -> NSEvent?

    @State private var box = LocalEventMonitorBox()

    func body(content: Content) -> some View {
        box.isEnabled = isEnabled
        box.textFieldPolicy = textFieldPolicy
        box.allowModifierKeys = allowModifierKeys
        box.allowSheetWindow = allowSheetWindow
        box.handler = handler
        return content
            .onAppear(perform: install)
            .onDisappear(perform: remove)
    }

    private func install() {
        guard box.token == nil else { return }
        box.token = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak box] event in
            guard let box,
                  box.isEnabled(),
                  LocalEventGuard.canHandle(
                    event,
                    textFieldPolicy: box.textFieldPolicy,
                    allowSheetWindow: box.allowSheetWindow
                  ) else {
                return event
            }
            if event.type == .keyDown, !box.allowModifierKeys, LocalEventGuard.hasDisallowedModifiers(event) {
                return event
            }
            return box.handler(event)
        }
    }

    private func remove() {
        box.remove()
    }
}

extension View {
    func onLocalKeyDown(
        isEnabled: @escaping @MainActor () -> Bool = { true },
        textFieldPolicy: LocalKeyDownTextFieldPolicy = .ignoreWhileEditing,
        allowModifierKeys: Bool = false,
        allowSheetWindow: Bool = false,
        perform handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> some View {
        modifier(LocalKeyDownMonitor(
            isEnabled: isEnabled,
            textFieldPolicy: textFieldPolicy,
            allowModifierKeys: allowModifierKeys,
            allowSheetWindow: allowSheetWindow,
            handler: handler
        ))
    }

    func onLocalScrollWheel(
        isEnabled: @escaping @MainActor () -> Bool = { true },
        textFieldPolicy: LocalKeyDownTextFieldPolicy = .ignoreWhileEditing,
        allowSheetWindow: Bool = false,
        perform handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> some View {
        modifier(LocalScrollWheelMonitor(
            isEnabled: isEnabled,
            textFieldPolicy: textFieldPolicy,
            allowSheetWindow: allowSheetWindow,
            handler: handler
        ))
    }

    func onLocalEvents(
        matching mask: NSEvent.EventTypeMask,
        isEnabled: @escaping @MainActor () -> Bool = { true },
        textFieldPolicy: LocalKeyDownTextFieldPolicy = .ignoreWhileEditing,
        allowModifierKeys: Bool = false,
        allowSheetWindow: Bool = false,
        perform handler: @escaping @MainActor (NSEvent) -> NSEvent?
    ) -> some View {
        modifier(LocalEventMonitor(
            mask: mask,
            isEnabled: isEnabled,
            textFieldPolicy: textFieldPolicy,
            allowModifierKeys: allowModifierKeys,
            allowSheetWindow: allowSheetWindow,
            handler: handler
        ))
    }
}
