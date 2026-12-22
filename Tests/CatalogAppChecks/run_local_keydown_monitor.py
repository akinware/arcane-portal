#!/usr/bin/env python3
"""Exercise LocalEventGuard, KeyDownActionMapper, and LocalKeyDownMonitor on macOS without a window server.

Verifies Escape/Cancel routing and fallthrough overrides, native menu tracking, sheets/modal windows,
focused NSText fields (.ignoreWhileEditing vs .allowCustomHandler), modifier guards, fullscreen window
routing, and SwiftUI modifier lifecycle.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
monitor_source = ROOT / 'Sources/NXLibrary/Views/Components/LocalKeyDownMonitor.swift'

# Both right-stick hints open Filter & Sort with F, not the E shoulder shortcut.
for screen, hints in [
    ('Spotlight', 'SpotlightView+Hints.swift'),
    ('Collection', 'CollectionView.swift'),
]:
    views = ROOT / 'Sources/NXLibrary/Views' / screen
    if 'if keyCode == 3 { return .rightStickPress }' not in (views / f'{screen}View+Input.swift').read_text():
        raise SystemExit(f'{screen} Filter & Sort route no longer uses F; verify its keyboard hint')
    if 'HintItem(.rs, L10n.text("Filter & Sort"))' not in (views / hints).read_text():
        raise SystemExit(f'{screen} Filter & Sort right-stick hint no longer matches its route')

host = r'''
import AppKit
import SwiftUI

enum GamepadAction: Hashable {
    case navigateUp
    case navigateDown
    case navigateLeft
    case navigateRight
    case confirm
    case cancel
    case secondaryAction
    case contextAction
    case tabPrevious
    case tabNext
    case menu
    case menuHold
    case view
    case viewHold
    case jumpToStart
    case jumpToEnd
    case rightStickPress
}

@MainActor final class NativeMenuCommands {
    static let shared = NativeMenuCommands()
    var isTracking = false
}

final class StubWindow: NSWindow {
    var simulatedSheet = false
    var simulatedAttachedSheet: NSWindow?
    var simulatedFirstResponder: NSResponder?

    override var isSheet: Bool { simulatedSheet }
    override var attachedSheet: NSWindow? { simulatedAttachedSheet }
    override var firstResponder: NSResponder? { simulatedFirstResponder ?? super.firstResponder }
}

struct LifecycleProbeView: View {
    let enabled: Bool
    var body: some View {
        Color.clear
            .frame(width: 100, height: 100)
            .onLocalKeyDown(isEnabled: { enabled }, perform: { $0 })
            .onLocalScrollWheel(isEnabled: { enabled }, perform: { $0 })
            .onLocalEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown], isEnabled: { enabled }, perform: { $0 })
    }
}

enum ProbeScreen {
    case spotlight
    case windowsGames
    case console
}

struct ScreenSwitchProbeView: View {
    let screen: ProbeScreen
    var body: some View {
        ZStack {
            switch screen {
            case .spotlight:
                Color.clear
                    .onLocalEvents(
                        matching: [.keyDown, .scrollWheel, .leftMouseDown],
                        isEnabled: { screen == .spotlight },
                        perform: { $0 }
                    )
            case .windowsGames:
                Color.clear
                    .onLocalKeyDown(
                        isEnabled: { screen == .windowsGames },
                        perform: { $0 }
                    )
            case .console:
                Color.clear
                    .onLocalKeyDown(
                        isEnabled: { screen == .console },
                        textFieldPolicy: .allowCustomHandler,
                        allowModifierKeys: true,
                        perform: { $0 }
                    )
            }
        }
        .frame(width: 100, height: 100)
        .onLocalKeyDown(
            isEnabled: { true },
            textFieldPolicy: .allowCustomHandler,
            allowModifierKeys: true,
            perform: { $0 }
        )
    }
}

@MainActor func makeKeyEvent(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = [],
    windowNumber: Int = 0
) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: windowNumber,
        context: nil,
        characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: false,
        keyCode: keyCode
    )!
}

@main struct Check {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures = 0
        func require(_ ok: Bool, _ message: String) {
            if !ok { failures += 1; print("FAIL: " + message) }
        }

        // 1. Escape / Cancel mapping and fallthrough overrides
        let escEvent = makeKeyEvent(keyCode: 53)
        require(KeyDownActionMapper.action(for: 53) == .cancel,
                "Escape keyCode 53 must map to .cancel")
        require(KeyDownActionMapper.action(for: escEvent) == .cancel,
                "Escape NSEvent must map to .cancel by default")
        let fallthroughEsc = KeyDownActionMapper.action(
            for: escEvent,
            override: { _, mapped in mapped == .cancel ? nil : mapped }
        )
        require(fallthroughEsc == nil,
                "Override returning nil for .cancel must allow Esc fallthrough to the shell")
        require(KeyDownActionMapper.action(for: 36) == .confirm, "Return maps to .confirm")
        require(KeyDownActionMapper.action(for: 49) == .confirm, "Space maps to .confirm")
        require(KeyDownActionMapper.action(for: 76, includeKeypadEnter: true) == .confirm,
                "Keypad Enter maps to .confirm when enabled")
        require(KeyDownActionMapper.action(for: 76, includeKeypadEnter: false) == nil,
                "Keypad Enter is ignored when includeKeypadEnter is false")
        require(KeyDownActionMapper.action(for: 12, includeTabShortcuts: false) == nil,
                "Q is ignored unless includeTabShortcuts is enabled")
        require(KeyDownActionMapper.action(for: 12, includeTabShortcuts: true) == .tabPrevious,
                "Q maps to .tabPrevious when includeTabShortcuts is enabled")
        require(KeyDownActionMapper.action(for: 14, includeTabShortcuts: true) == .tabNext,
                "E maps to .tabNext when includeTabShortcuts is enabled")
        let filterSortF = KeyDownActionMapper.action(
            for: makeKeyEvent(keyCode: 3), includeSecondaryShortcuts: true, includeTabShortcuts: true,
            override: { keyCode, mapped in keyCode == 3 ? .rightStickPress : mapped }
        )
        let nextTabE = KeyDownActionMapper.action(
            for: makeKeyEvent(keyCode: 14), includeSecondaryShortcuts: true, includeTabShortcuts: true,
            override: { keyCode, mapped in keyCode == 3 ? .rightStickPress : mapped }
        )
        require(filterSortF == .rightStickPress, "F opens Filter & Sort in Spotlight and Collection")
        require(nextTabE == .tabNext, "E still cycles the shoulder tab, not Filter & Sort")
        require(KeyDownActionMapper.action(for: 7, includeSecondaryShortcuts: false) == nil,
                "X is ignored unless includeSecondaryShortcuts is enabled")
        require(KeyDownActionMapper.action(for: 7, includeSecondaryShortcuts: true) == .secondaryAction,
                "X maps to .secondaryAction when includeSecondaryShortcuts is enabled")
        require(KeyDownActionMapper.action(for: 16, includeSecondaryShortcuts: true) == .contextAction,
                "Y maps to .contextAction when includeSecondaryShortcuts is enabled")

        // 2. Modifier key guard
        require(!LocalEventGuard.hasDisallowedModifiers(makeKeyEvent(keyCode: 53, modifiers: [])),
                "Plain Escape has no disallowed modifiers")
        require(!LocalEventGuard.hasDisallowedModifiers(makeKeyEvent(keyCode: 53, modifiers: [.shift])),
                "Shift alone is not a disallowed modifier")
        require(LocalEventGuard.hasDisallowedModifiers(makeKeyEvent(keyCode: 3, modifiers: [.command])),
                "Command modifier must be flagged as disallowed by default")
        require(LocalEventGuard.hasDisallowedModifiers(makeKeyEvent(keyCode: 3, modifiers: [.control])),
                "Control modifier must be flagged as disallowed by default")
        require(LocalEventGuard.hasDisallowedModifiers(makeKeyEvent(keyCode: 3, modifiers: [.option])),
                "Option modifier must be flagged as disallowed by default")

        // 3. Nil window guard
        require(!LocalEventGuard.canHandle(makeKeyEvent(keyCode: 53, windowNumber: 0)),
                "Events with nil window must be ignored")
        require(!LocalEventGuard.canHandle(window: nil),
                "Nil window must be rejected by LocalEventGuard")

        // 4. Normal window & native menu tracking guard
        let mainWindow = StubWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        NativeMenuCommands.shared.isTracking = false
        require(LocalEventGuard.canHandle(window: mainWindow),
                "Normal window accepts input when native menus are not tracking")
        NativeMenuCommands.shared.isTracking = true
        require(!LocalEventGuard.canHandle(window: mainWindow),
                "Native menu tracking must block local key monitors")
        require(!LocalEventGuard.canHandle(window: mainWindow, textFieldPolicy: .allowCustomHandler, allowSheetWindow: true),
                "Native menu tracking must block even custom text-field and sheet-allowing monitors")
        NativeMenuCommands.shared.isTracking = false

        // 5. Sheets and modal windows
        let sheetWindow = StubWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheetWindow.simulatedSheet = true
        require(!LocalEventGuard.canHandle(window: sheetWindow),
                "Sheet window must be rejected by default")
        require(LocalEventGuard.canHandle(window: sheetWindow, allowSheetWindow: true),
                "Sheet window is allowed when allowSheetWindow is true")

        mainWindow.simulatedAttachedSheet = sheetWindow
        require(!LocalEventGuard.canHandle(window: mainWindow),
                "Window with an attached sheet must be rejected")
        require(!LocalEventGuard.canHandle(window: mainWindow, allowSheetWindow: true),
                "Window with an attached sheet must still be rejected even when allowSheetWindow is true")
        mainWindow.simulatedAttachedSheet = nil

        require(!LocalEventGuard.canHandle(window: mainWindow, hasModalWindow: true),
                "Active NSApp.modalWindow must block local key monitors")

        // 6. Focused text fields (NSText first responder)
        let textView = NSTextView(frame: .zero)
        mainWindow.simulatedFirstResponder = textView
        require(!LocalEventGuard.canHandle(window: mainWindow, textFieldPolicy: .ignoreWhileEditing),
                "Focused NSText must be ignored under .ignoreWhileEditing")
        require(LocalEventGuard.canHandle(window: mainWindow, textFieldPolicy: .allowCustomHandler),
                "Focused NSText must reach custom handlers under .allowCustomHandler")
        mainWindow.simulatedFirstResponder = NSView(frame: .zero)
        require(LocalEventGuard.canHandle(window: mainWindow, textFieldPolicy: .ignoreWhileEditing),
                "Non-NSText first responder must still be handled under .ignoreWhileEditing")
        mainWindow.simulatedFirstResponder = nil

        // 7. Fullscreen window routing
        let fullscreenWindow = StubWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .fullScreen],
            backing: .buffered,
            defer: false
        )
        require(LocalEventGuard.canHandle(window: fullscreenWindow),
                "Fullscreen window must accept local keyboard routing when no modal/menu/text field owns input")
        NativeMenuCommands.shared.isTracking = true
        require(!LocalEventGuard.canHandle(window: fullscreenWindow),
                "Fullscreen window must still yield while native menus are tracking")
        NativeMenuCommands.shared.isTracking = false
        fullscreenWindow.simulatedAttachedSheet = sheetWindow
        require(!LocalEventGuard.canHandle(window: fullscreenWindow),
                "Fullscreen window must still yield while a sheet is attached")
        fullscreenWindow.simulatedAttachedSheet = nil
        fullscreenWindow.simulatedFirstResponder = textView
        require(!LocalEventGuard.canHandle(window: fullscreenWindow, textFieldPolicy: .ignoreWhileEditing),
                "Fullscreen window must still yield to focused NSText under .ignoreWhileEditing")
        require(LocalEventGuard.canHandle(window: fullscreenWindow, textFieldPolicy: .allowCustomHandler),
                "Fullscreen window must allow custom text-field exit handlers under .allowCustomHandler")

        // 8. SwiftUI modifier mount / teardown lifecycle
        let host = NSHostingView(rootView: LifecycleProbeView(enabled: true))
        host.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        mainWindow.contentView = host
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        mainWindow.contentView = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))

        // 9. Shortcut routing across screen changes (Spotlight -> Windows Games -> Console -> Spotlight)
        let screenHost = NSHostingView(rootView: ScreenSwitchProbeView(screen: .spotlight))
        screenHost.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        mainWindow.contentView = screenHost
        for nextScreen in [ProbeScreen.spotlight, .windowsGames, .console, .spotlight] {
            screenHost.rootView = ScreenSwitchProbeView(screen: nextScreen)
            for _ in 0..<3 {
                screenHost.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            // Shell shortcuts (Tab, Cmd+F, Cmd+,) must pass through per-screen guards after every screen change.
            let tabEvent = makeKeyEvent(keyCode: 48)
            let cmdComma = makeKeyEvent(keyCode: 43, modifiers: [.command])
            let cmdF = makeKeyEvent(keyCode: 3, modifiers: [.command])
            require(KeyDownActionMapper.action(for: tabEvent, includeSecondaryShortcuts: true, includeTabShortcuts: true) == nil,
                    "Tab must pass through KeyDownActionMapper to the shell after screen change")
            require(LocalEventGuard.hasDisallowedModifiers(cmdComma),
                    "Cmd+, must pass through per-screen monitors to the shell after screen change")
            require(LocalEventGuard.hasDisallowedModifiers(cmdF),
                    "Cmd+F must pass through default per-screen monitors after screen change")
            switch nextScreen {
            case .spotlight:
                require(KeyDownActionMapper.action(for: 7, includeSecondaryShortcuts: true, includeTabShortcuts: true) == .secondaryAction,
                        "Spotlight must route X to .secondaryAction")
                require(KeyDownActionMapper.action(for: escEvent, override: { _, mapped in mapped == .cancel ? nil : mapped }) == nil,
                        "Spotlight row must allow Esc fallthrough to the shell")
            case .windowsGames:
                require(KeyDownActionMapper.action(for: 12, includeTabShortcuts: true) == .tabPrevious,
                        "Windows Games must route Q to .tabPrevious after screen change")
                require(KeyDownActionMapper.action(for: 7, includeSecondaryShortcuts: false, includeTabShortcuts: true) == nil,
                        "Windows Games must not consume Spotlight-only X shortcut")
                require(KeyDownActionMapper.action(for: escEvent, includeTabShortcuts: true) == .cancel,
                        "Windows Games must route Esc to .cancel after screen change")
            case .console:
                require(LocalEventGuard.canHandle(window: mainWindow, textFieldPolicy: .allowCustomHandler),
                        "Console custom handler must remain active after screen change")
                require(KeyDownActionMapper.action(for: escEvent) == .cancel,
                        "Console must route Esc to .cancel after screen change")
            }
        }
        mainWindow.contentView = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))

        if failures > 0 { exit(1) }
        print("LocalKeyDownMonitor checks passed: Escape/Cancel, native menus, sheets, modals, NSText, modifiers, fullscreen, screen changes.")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='arcane-local-keydown-') as scratch:
    scratch = Path(scratch)
    swift = scratch / 'check.swift'
    swift.write_text(host)
    executable = scratch / 'local-keydown-check'
    subprocess.run(
        ['xcrun', 'swiftc', '-parse-as-library', str(monitor_source), str(swift), '-o', str(executable)],
        check=True,
    )
    subprocess.run([str(executable)], env=dict(os.environ), check=True)
