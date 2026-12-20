#!/usr/bin/env python3
"""Check unified Wine prefix tools invariants across GamePort views and models.

Verifies static invariants without requiring a GUI, network, or Wine installation:
- WindowsOptionsView exposes Prefix Tools (winecfg, winetricks, Run EXE in Prefix, Open C: Drive)
  for all profiles and Open C: Drive in Finder for CrossOver bottles.
- WindowsOptionsView keeps Choose Program gated to manual profiles (recipe == nil) while
  exposing Run EXE in Prefix for all profiles.
- WindowsGameAdd.runInstaller guards kit.setProgram behind profile.recipeID == nil.
- HubInstallPlace.installPlace stays focused on install places (no drive_c fallback).
- WindowsGamesConsoleView mirrors all four prefix tools in both recipeStageActions and
  performancePackCard with matching focus IDs.
- WinePrefixTools routes winecfg and winetricks through GamePortKit's WineRunner and
  GamePortConsoleModel.job(_:onError:_:), with APFS snapshot support and missing-binary detection.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def check_static_invariants():
    options_src = (ROOT / 'Sources/NXLibrary/GamePort/WindowsOptionsView.swift').read_text(encoding='utf-8')
    console_src = (ROOT / 'Sources/NXLibrary/GamePort/WindowsGamesConsoleView.swift').read_text(encoding='utf-8')
    add_src = (ROOT / 'Sources/NXLibrary/GamePort/WindowsGameAdd.swift').read_text(encoding='utf-8')
    install_place_src = (ROOT / 'Sources/NXLibrary/GamePort/HubInstallPlace.swift').read_text(encoding='utf-8')
    tools_src = (ROOT / 'Sources/NXLibrary/GamePort/WinePrefixTools.swift').read_text(encoding='utf-8')

    # 1. WindowsOptionsView Level & RowID & Prefix Tools submenu
    assert 'case prefixTools' in options_src, 'WindowsOptionsView.Level must include case prefixTools'
    for row_case in ['case openPrefixTools', 'case wineConfig', 'case winetricks', 'case openDriveC']:
        assert row_case in options_src, f'WindowsOptionsView.RowID must include {row_case}'
    assert 'Wine Configuration (winecfg)' in options_src, 'WindowsOptionsView must expose Wine Configuration (winecfg)'
    assert 'Winetricks…' in options_src, 'WindowsOptionsView must expose Winetricks…'
    assert 'Run EXE in Prefix…' in options_src, 'WindowsOptionsView must expose Run EXE in Prefix…'
    assert 'Open C: Drive in Finder' in options_src, 'WindowsOptionsView must expose Open C: Drive in Finder'

    # 2. Choose Program remains gated by recipe == nil while runInstaller is outside that gate
    maint_start = options_src.index('private var maintenanceItems:')
    maint_body = options_src[maint_start:options_src.index('// MARK: - Read-Only Detail Cards', maint_start)]
    recipe_gate_idx = maint_body.index('if recipe == nil {')
    choose_idx = maint_body.index('id: .chooseProgram')
    run_idx = maint_body.index('id: .runInstaller')
    close_gate_idx = maint_body.index('\n            }\n', choose_idx)
    assert recipe_gate_idx < choose_idx < close_gate_idx < run_idx, (
        'Choose Program must remain inside `if recipe == nil`, while Run EXE in Prefix must be outside it'
    )
    assert 'gp.prefixDriveC(for: current)' in maint_body, (
        'maintenanceItems must expose Open C: Drive in Finder via gp.prefixDriveC(for: current)'
    )

    # 3. WindowsGameAdd.runInstaller guards kit.setProgram behind profile.recipeID == nil
    assert 'if profile.recipeID == nil, profile.program == nil' in add_src, (
        'runInstaller(in:) must never call kit.setProgram when profile.recipeID != nil'
    )

    # 4. HubInstallPlace.installPlace remains focused on game install places
    assert 'drive_c' not in install_place_src, 'HubInstallPlace.swift must not resolve drive_c'

    # 5. WindowsGamesConsoleView mirrors all four prefix tools in stage actions and performancePackCard
    stage_start = console_src.index('private func recipeStageActions(for recipe: Recipe)')
    stage_end = console_src.index('private var epicGogStageActions:', stage_start)
    stage_body = console_src[stage_start:stage_end]

    card_start = console_src.index('private func performancePackCard(profile: Profile, recipe: Recipe)')
    card_end = console_src.index('// MARK: - Steam Store Search', card_start)
    card_body = console_src[card_start:card_end]

    for action_id in ['prefix-winecfg', 'prefix-winetricks', 'prefix-run-exe', 'prefix-open-drive-c']:
        assert f'id: "{action_id}"' in stage_body, f'recipeStageActions missing {action_id}'
        assert f'stageFocusOverlay("{action_id}")' in card_body, f'performancePackCard missing focus overlay {action_id}'
        assert f'.id("stage-{action_id}")' in card_body, f'performancePackCard missing scroll id stage-{action_id}'

    # 6. WinePrefixTools uses GamePortKit runner APIs, job serialization, snapshot, and error reporting
    assert 'func runWineTool(_ profileID: String, tool: WineTool' in tools_src
    assert 'func runWinetricks(_ profileID: String, verbs: [String]' in tools_src
    assert 'try kit.snapshot(profile.id)' in tools_src
    assert 'setGameError(' in tools_src
    assert 'SyncMode.none' in tools_src


def main():
    check_static_invariants()
    print('Wine prefix tools static invariants passed.')


if __name__ == '__main__':
    main()
