#!/usr/bin/env python3
"""Verify SeleneModalContainer static invariants and SeleneModalFocusRegistry Tab routing without windows.

Run after swift test on macOS. Static invariants can also be invoked directly on Linux.
"""
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding='utf-8')


def declaration(source: str, signature: str) -> str:
    start = source.index(signature)
    opening = source.index('{', start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


def check_static_invariants() -> None:
    modal = read('Sources/NXLibrary/Views/Components/SeleneModalContainer.swift')
    for token in (
        'struct SeleneModalContainer: ViewModifier',
        'final class SeleneModalTabHandlerBox',
        'final class SeleneModalFocusRegistry',
        '.accessibilityElement(children: .contain)',
        '.accessibilityAddTraits(.isModal)',
        '@AccessibilityFocusState',
        '.accessibilityFocused($isModalFocused)',
        'onRestoreFocus',
        'func seleneModalContainer(',
    ):
        assert token in modal, f'Missing {token!r} in SeleneModalContainer.swift'

    confirm = read('Sources/NXLibrary/Views/Components/SeleneConfirmDialog.swift')
    assert confirm.count('.seleneModalContainer(') >= 2, (
        'Expected SeleneModalContainer on both SeleneConfirmDialog and SeleneChoiceDialog'
    )

    for rel, expected_count in (
        ('Sources/NXLibrary/Views/Components/IGDBCredentialsDialog.swift', 1),
        ('Sources/NXLibrary/Views/Components/SteamGridDBKeyDialog.swift', 1),
        ('Sources/NXLibrary/Views/Components/ScreenshotViewer.swift', 1),
        ('Sources/NXLibrary/GamePort/GamePortDialogs.swift', 2),
        ('Sources/NXLibrary/GamePort/SteamQRDownloadSheet.swift', 1),
        ('Sources/NXLibrary/GamePort/WindowsOptionsView.swift', 1),
    ):
        src = read(rel)
        count = src.count('.seleneModalContainer(')
        assert count >= expected_count, f'{rel}: expected >= {expected_count} .seleneModalContainer(, found {count}'

    windows_options = read('Sources/NXLibrary/GamePort/WindowsOptionsView.swift')
    assert '.seleneModalContainer(onTabCycle: cycleFocus)' in windows_options, (
        'WindowsOptionsView must provide an explicit onTabCycle handler for its custom focus rows'
    )

    shell = read('Sources/NXLibrary/Views/Shell/AppShellView.swift')
    prop = declaration(shell, '    var hasActiveModalOverlay: Bool')
    for flag in ('gameToClose', 'gameToRemove', 'showsUpdateOffer', 'showsInstallFailure', 'showsSettingsNotice'):
        assert flag in prop, f'hasActiveModalOverlay missing {flag}'

    layers = read('Sources/NXLibrary/Views/Shell/AppShellView+Layers.swift')
    assert layers.count('hasActiveModalOverlay') >= 16, (
        'Expected hasActiveModalOverlay to gate accessibilityHidden and allowsHitTesting across obscured shell layers'
    )
    assert '.accessibilityHidden(fullScreenCover || router.route.isOverlay || viewModel.isGameOptionsOpen || hasActiveModalOverlay)' in layers

    shell_input = read('Sources/NXLibrary/Views/Shell/AppShellView+Input.swift')
    assert 'SeleneModalFocusRegistry.shared.handleTab(' in shell_input, (
        'AppShellView+Input.swift must route Tab / Shift-Tab through SeleneModalFocusRegistry'
    )
    assert 'SeleneModalFocusRegistry.shared.hasActiveModal' in shell_input, (
        'AppShellView+Input.swift must pass plain Tab through natively when a no-handler modal is active'
    )

    for rel in (
        'Sources/NXLibrary/Views/Detail/GameDetailView+Input.swift',
        'Sources/NXLibrary/Views/Spotlight/SpotlightView+Input.swift',
    ):
        viewer_input = read(rel)
        viewer_block = declaration(viewer_input, 'if viewer != nil {\n')
        assert 'switch event.keyCode' in viewer_block, f'{rel}: unexpected viewer key monitor block'
        assert '48' not in viewer_block, f'{rel} must not swallow Tab (keyCode 48) when ScreenshotViewer is open'

    for rel in (
        'Sources/NXLibrary/Views/Settings/SettingsView.swift',
        'Sources/NXLibrary/Views/Detail/GameDetailView.swift',
        'Sources/NXLibrary/Views/Spotlight/SpotlightView.swift',
        'Sources/NXLibrary/GamePort/WindowsGamesConsoleView.swift',
        'Sources/NXLibrary/Views/GameOptions/ChangeArtworkView.swift',
    ):
        src = read(rel)
        assert '.accessibilityHidden(' in src, f'{rel} must hide obscured content from accessibility'
        assert '.allowsHitTesting(' in src, f'{rel} must disable hit-testing on obscured content'


def run_registry_runtime_check() -> None:
    modal = read('Sources/NXLibrary/Views/Components/SeleneModalContainer.swift')
    tab_box = declaration(modal, 'final class SeleneModalTabHandlerBox')
    registry = declaration(modal, '@MainActor\nfinal class SeleneModalFocusRegistry')

    harness = f'''
import Foundation

{tab_box}

{registry}

@main
struct ModalRegistryCheck {{
    @MainActor
    static func main() {{
        let reg = SeleneModalFocusRegistry.shared
        precondition(!reg.hasActiveModal, "Registry should start empty")
        precondition(!reg.handleTab(reverse: false), "Tab should pass through when no modal is active")

        var events: [String] = []
        var restored: [String] = []

        // 1. No-handler variant (direct nil and SeleneModalTabHandlerBox with nil onTab) must not trap Tab.
        let noHandlerDirect = UUID()
        reg.register(
            id: noHandlerDirect,
            onTab: nil,
            onRestoreFocus: {{ restored.append("noHandlerDirect") }}
        )
        precondition(reg.hasActiveModal, "No-handler modal should still register as active")
        precondition(reg.topModalID == noHandlerDirect, "No-handler modal should be topmost")
        precondition(!reg.handleTab(reverse: false), "No-handler modal must not consume Tab")
        precondition(!reg.handleTab(reverse: true), "No-handler modal must not consume Shift-Tab")
        reg.unregister(id: noHandlerDirect)
        precondition(!reg.hasActiveModal, "Registry should be empty after no-handler modal closes")

        let noHandlerBoxModal = UUID()
        let box = SeleneModalTabHandlerBox()
        reg.register(
            id: noHandlerBoxModal,
            onTab: {{ [weak box] reverse in
                box?.handleTab(reverse: reverse) ?? false
            }},
            onRestoreFocus: {{ restored.append("noHandlerBox") }}
        )
        precondition(!reg.handleTab(reverse: false), "No-handler box wrapper must not consume Tab")
        precondition(!reg.handleTab(reverse: true), "No-handler box wrapper must not consume Shift-Tab")
        precondition(events.isEmpty, "No-handler box wrapper must not record focus moves")

        // Dynamically attaching and detaching a handler on the box updates Tab consumption cleanly.
        box.onTab = {{ reverse in events.append("box:\\(reverse)") }}
        precondition(reg.handleTab(reverse: false), "Attached box handler should consume Tab")
        precondition(events == ["box:false"], "Expected box handler move, got: \\(events)")
        box.onTab = nil
        precondition(!reg.handleTab(reverse: true), "Cleared box handler must stop consuming Shift-Tab")
        reg.unregister(id: noHandlerBoxModal)
        events.removeAll()

        // 2. Nested handler + no-handler + restoration cases.
        let first = UUID()
        let nestedNoHandler = UUID()
        let second = UUID()
        let third = UUID()

        reg.register(
            id: first,
            onTab: {{ reverse in
                events.append("first:\\(reverse)")
                return true
            }},
            onRestoreFocus: {{ restored.append("first") }}
        )
        precondition(reg.hasActiveModal, "Registry should report active modal")
        precondition(reg.topModalID == first, "First modal should be topmost")
        precondition(reg.handleTab(reverse: false), "Tab should be handled by first modal")
        precondition(reg.handleTab(reverse: true), "Shift-Tab should be handled by first modal")
        precondition(events == ["first:false", "first:true"], "Unexpected events: \\(events)")

        // Stacking a no-handler modal on top of a handler modal must preserve native Tab without leaking to first.
        let nestedBox = SeleneModalTabHandlerBox()
        reg.register(
            id: nestedNoHandler,
            onTab: {{ [weak nestedBox] reverse in
                nestedBox?.handleTab(reverse: reverse) ?? false
            }},
            onRestoreFocus: {{ restored.append("nestedNoHandler") }}
        )
        precondition(reg.topModalID == nestedNoHandler, "Nested no-handler modal should be topmost")
        precondition(!reg.handleTab(reverse: false), "Top no-handler modal must not consume Tab or leak to lower modal")
        precondition(events == ["first:false", "first:true"], "Lower modal must not receive Tab while obscured: \\(events)")

        // Stacking a handler modal on top of the no-handler modal consumes Tab, then restores to no-handler on close.
        reg.register(
            id: second,
            onTab: {{ reverse in
                events.append("second:\\(reverse)")
                return true
            }},
            onRestoreFocus: {{ restored.append("second") }}
        )
        precondition(reg.topModalID == second, "Second modal should be topmost")
        precondition(reg.handleTab(reverse: false), "Topmost modal should receive Tab")
        precondition(events == ["first:false", "first:true", "second:false"], "Unexpected LIFO events: \\(events)")

        reg.register(
            id: third,
            onTab: {{ reverse in
                events.append("third:\\(reverse)")
                return true
            }},
            onRestoreFocus: {{ restored.append("third") }}
        )
        precondition(reg.topModalID == third, "Third modal should be topmost")

        // Out-of-order dismissal of a lower modal must not steal focus from the active top modal.
        reg.unregister(id: second)
        precondition(reg.topModalID == third, "Third modal should remain topmost after lower modal closes")
        precondition(restored.isEmpty, "Lower modal dismissal should not trigger focus restore: \\(restored)")
        precondition(reg.handleTab(reverse: false), "Third modal should still receive Tab")

        // Dismissing third restores focus to nestedNoHandler; Tab passes through natively again.
        reg.unregister(id: third)
        precondition(reg.topModalID == nestedNoHandler, "nestedNoHandler should become topmost after third closes")
        precondition(restored == ["nestedNoHandler"], "Expected restore to nestedNoHandler, got: \\(restored)")
        precondition(!reg.handleTab(reverse: false), "Restored no-handler modal must not consume Tab")

        // Dismissing nestedNoHandler restores focus to first; first resumes handling Shift-Tab.
        reg.unregister(id: nestedNoHandler)
        precondition(reg.topModalID == first, "First modal should become topmost after nestedNoHandler closes")
        precondition(restored == ["nestedNoHandler", "first"], "Expected focus restore to first modal, got: \\(restored)")
        precondition(reg.handleTab(reverse: true), "Previous modal should receive Shift-Tab after top closes")
        precondition(
            events == ["first:false", "first:true", "second:false", "third:false", "first:true"],
            "Unexpected restore events: \\(events)"
        )

        reg.unregister(id: first)
        precondition(!reg.hasActiveModal, "Registry should be empty after all modals close")
        precondition(reg.topModalID == nil, "topModalID should be nil when empty")
        precondition(restored == ["nestedNoHandler", "first"], "Dismissing last modal should not trigger extra restore: \\(restored)")
        precondition(!reg.handleTab(reverse: false), "Tab should pass through again after dismissal")

        print("Modal containment checks passed: static invariants, no-handler pass-through, LIFO Tab focus registry, and stacked focus restoration.")
    }}
}}
'''
    with tempfile.TemporaryDirectory(prefix='modal-containment-check-') as folder:
        scratch = Path(folder)
        source_file = scratch / 'main.swift'
        source_file.write_text(harness, encoding='utf-8')
        executable = scratch / 'modal-check'
        subprocess.run(
            ['xcrun', 'swiftc', '-parse-as-library', str(source_file), '-o', str(executable)],
            cwd=ROOT,
            check=True,
        )
        subprocess.run([str(executable)], cwd=ROOT, check=True)


if __name__ == '__main__':
    check_static_invariants()
    run_registry_runtime_check()
