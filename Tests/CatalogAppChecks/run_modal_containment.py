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
    registry = declaration(modal, '@MainActor\nfinal class SeleneModalFocusRegistry')

    harness = f'''
import Foundation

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
        let first = UUID()
        let second = UUID()
        let third = UUID()

        reg.register(
            id: first,
            onTab: {{ reverse in events.append("first:\\(reverse)") }},
            onRestoreFocus: {{ restored.append("first") }}
        )
        precondition(reg.hasActiveModal, "Registry should report active modal")
        precondition(reg.topModalID == first, "First modal should be topmost")
        precondition(reg.handleTab(reverse: false), "Tab should be handled by first modal")
        precondition(reg.handleTab(reverse: true), "Shift-Tab should be handled by first modal")
        precondition(events == ["first:false", "first:true"], "Unexpected events: \\(events)")

        reg.register(
            id: second,
            onTab: {{ reverse in events.append("second:\\(reverse)") }},
            onRestoreFocus: {{ restored.append("second") }}
        )
        precondition(reg.topModalID == second, "Second modal should be topmost")
        precondition(reg.handleTab(reverse: false), "Topmost modal should receive Tab")
        precondition(events == ["first:false", "first:true", "second:false"], "Unexpected LIFO events: \\(events)")

        reg.register(
            id: third,
            onTab: {{ reverse in events.append("third:\\(reverse)") }},
            onRestoreFocus: {{ restored.append("third") }}
        )
        precondition(reg.topModalID == third, "Third modal should be topmost")

        // Out-of-order dismissal of a lower modal must not steal focus from the active top modal.
        reg.unregister(id: second)
        precondition(reg.topModalID == third, "Third modal should remain topmost after lower modal closes")
        precondition(restored.isEmpty, "Lower modal dismissal should not trigger focus restore: \\(restored)")
        precondition(reg.handleTab(reverse: false), "Third modal should still receive Tab")

        // Dismissing the topmost modal restores focus to the newly exposed underlying modal.
        reg.unregister(id: third)
        precondition(reg.topModalID == first, "First modal should become topmost after third closes")
        precondition(restored == ["first"], "Expected focus restore to first modal, got: \\(restored)")
        precondition(reg.handleTab(reverse: true), "Previous modal should receive Shift-Tab after top closes")
        precondition(
            events == ["first:false", "first:true", "second:false", "third:false", "first:true"],
            "Unexpected restore events: \\(events)"
        )

        reg.unregister(id: first)
        precondition(!reg.hasActiveModal, "Registry should be empty after all modals close")
        precondition(reg.topModalID == nil, "topModalID should be nil when empty")
        precondition(restored == ["first"], "Dismissing last modal should not trigger extra restore: \\(restored)")
        precondition(!reg.handleTab(reverse: false), "Tab should pass through again after dismissal")

        print("Modal containment checks passed: static invariants, LIFO Tab focus registry, and stacked focus restoration.")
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
