#!/usr/bin/env python3
"""Verify the real Windows uninstall UI state, copy, and deletion path on disposable data only.

Compiles the real `GamePortConfirmOverlay.uninstallMessage`, the real `WindowsOptionsView`
confirmation/fallback handlers (`PendingConfirmation`, `dismissConfirmation`, `confirmPending`,
`handleConfirmationAction`), and `NXLibraryCore.GamePortUninstallScope` against disposable
temporary directories only. Never opens the app or touches any real library or user saves.
"""
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def declaration(path, signature):
    source = (ROOT / path).read_text()
    start = source.index(signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


def check_static_invariants():
    options = (ROOT / 'Sources/NXLibrary/GamePort/WindowsOptionsView.swift').read_text()
    console = (ROOT / 'Sources/NXLibrary/GamePort/WindowsGamesConsoleView.swift').read_text()
    overlay = (ROOT / 'Sources/NXLibrary/GamePort/GamePortSnapshotListView.swift').read_text()
    model = (ROOT / 'Sources/NXLibrary/GamePort/GamePortConsoleModel.swift').read_text()

    assert '@State private var preserveSavesOnUninstall = true' in options, (
        'WindowsOptionsView must default preserveSavesOnUninstall to true'
    )
    assert '@State private var preserveSavesOnUninstall = true' in console, (
        'WindowsGamesConsoleView must default preserveSavesOnUninstall to true'
    )
    assert 'Keep Windows saves' in overlay, (
        'GamePortConfirmOverlay must expose the Keep Windows saves toggle'
    )
    assert 'GamePortUninstallScope.execute(' in model, (
        'GamePortConsoleModel.uninstallWindowsGame must route through GamePortUninstallScope.execute'
    )
    assert 'ensureProfileStopped' in model, (
        'GamePortConsoleModel must verify profile stop before uninstalling'
    )


def main():
    check_static_invariants()
    from products import BIN

    uninstall_message = declaration(
        'Sources/NXLibrary/GamePort/GamePortSnapshotListView.swift',
        'static func uninstallMessage(',
    )
    pending_enum = declaration(
        'Sources/NXLibrary/GamePort/WindowsOptionsView.swift',
        'private enum PendingConfirmation: Equatable',
    ).replace('private enum', 'enum', 1)
    dismiss_fn = declaration(
        'Sources/NXLibrary/GamePort/WindowsOptionsView.swift',
        'private func dismissConfirmation()',
    ).replace('private func', 'func', 1)
    confirm_fn = (
        declaration(
            'Sources/NXLibrary/GamePort/WindowsOptionsView.swift',
            'private func confirmPending(_ pending: PendingConfirmation)',
        )
        .replace('private func', 'func', 1)
        .replace('confirmFocus = .cancel', 'self.confirmFocus = .cancel')
        .replace('confirmation = .permanentUninstall(', 'self.confirmation = .permanentUninstall(')
        .replace('onClose()', 'self.onClose()')
    )
    gamepad_fn = declaration(
        'Sources/NXLibrary/GamePort/WindowsOptionsView.swift',
        'private func handleConfirmationAction(_ action: GamepadAction)',
    ).replace('private func', 'func', 1)

    host = r'''
import Foundation
@testable import NXLibraryCore

@MainActor var failures = 0
@MainActor func require(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() {
        failures += 1
        fputs("FAIL: \(message)\n", stderr)
    }
}

struct Profile: Equatable {
    let id: String
    let title: String
}

enum GamePortKit {
    struct Snapshot: Equatable {
        let name: String
    }
}

enum SeleneConfirmButton: Equatable {
    case cancel
    case confirm
}

enum GamepadAction {
    case navigateLeft
    case navigateRight
    case confirm
    case cancel
}

@MainActor final class SoundEffectService {
    enum Cue { case click, back, focus }
    static let shared = SoundEffectService()
    func play(_ cue: Cue) {}
}

enum GamePortConfirmOverlay {
__UNINSTALL_MESSAGE__
}

struct DisposableGame {
    let id: UUID
    let steamAppID: Int?
}

@MainActor final class DisposableUninstallBackend {
    let gamePortRoot: URL
    var isVolumeReachable: ((URL) -> Bool)? = nil
    var stopShouldSucceed = true
    var stopCalls = 0
    var trashHandler: ((URL) throws -> URL?)? = nil
    var trashedURLs: [URL] = []
    var lastError: Error?
    var lastResult: GamePortUninstallResult?
    var permanentCalls = 0
    var trashCalls = 0

    init(gamePortRoot: URL) {
        self.gamePortRoot = gamePortRoot
    }

    func deleteSnapshot(_ snapshot: GamePortKit.Snapshot, for profile: Profile, appID: Int?) {}

    func uninstallWindowsGame(
        title: String,
        plan: GamePortUninstallPlan,
        profileID: String?,
        steamAppID: Int?,
        gameID: UUID? = nil,
        mode: GamePortUninstallMode = .trash,
        preserveSaves: Bool = true,
        alreadyPreservedSavesURL: URL? = nil,
        onTrashFailed: (@MainActor (GamePortUninstallPlan, String, URL?) -> Void)? = nil,
        then: (@MainActor () -> Void)? = nil
    ) {
        if mode == .trash { trashCalls += 1 } else { permanentCalls += 1 }
        lastError = nil
        lastResult = nil
        do {
            let result = try GamePortUninstallScope.execute(
                plan,
                within: gamePortRoot,
                mode: mode,
                preserveSaves: preserveSaves,
                alreadyPreservedSavesURL: alreadyPreservedSavesURL,
                isVolumeReachable: isVolumeReachable,
                stopProfile: plan.includesProfile ? {
                    self.stopCalls += 1
                    return self.stopShouldSucceed
                } : nil,
                trashHandler: trashHandler
            )
            lastResult = result
            then?()
        } catch let GamePortUninstallError.trashFailed(remaining, reason, preservedSavesURL) {
            lastError = GamePortUninstallError.trashFailed(
                remaining: remaining,
                reason: reason,
                preservedSavesURL: preservedSavesURL
            )
            if let onTrashFailed, !remaining.isEmpty {
                onTrashFailed(remaining, reason, preservedSavesURL)
            }
        } catch {
            lastError = error
        }
    }
}

@MainActor final class WindowsOptionsUninstallHost {
__PENDING_ENUM__

    let gp: DisposableUninstallBackend
    var current: DisposableGame
    var confirmation: PendingConfirmation?
    var confirmFocus: SeleneConfirmButton = .cancel
    var preserveSavesOnUninstall = true
    var closedCount = 0

    init(gp: DisposableUninstallBackend, current: DisposableGame) {
        self.gp = gp
        self.current = current
    }

    func onClose() { closedCount += 1 }

    func openUninstall(title: String, profileID: String?, steamAppID: Int?, plan: GamePortUninstallPlan) {
        preserveSavesOnUninstall = true
        confirmFocus = .cancel
        confirmation = .uninstall(title: title, profileID: profileID, steamAppID: steamAppID, plan: plan)
    }

__DISMISS_FN__
__CONFIRM_FN__
__GAMEPAD_FN__
}

func makeFile(_ url: URL, content: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url)
}

@MainActor func runAll() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let gpRoot = root.appendingPathComponent("GamePort", isDirectory: true)
    try fm.createDirectory(at: gpRoot, withIntermediateDirectories: true)

    // Seed another title's disposable saves (GamePort + external) that must NEVER be touched across all scenarios.
    let otherProfileSave = gpRoot.appendingPathComponent("profiles/other-title/prefix/drive_c/users/steamuser/Documents/Other/save.dat")
    let otherPreservedSave = gpRoot.appendingPathComponent("preserved-saves/other-title/20261201-000000/users/steamuser/Documents/Other/old.dat")
    let externalSwitchSave = root.appendingPathComponent("nxnative/saves/0100000000000099/save/progress.sav")
    try makeFile(otherProfileSave, content: "other-title-live-save")
    try makeFile(otherPreservedSave, content: "other-title-preserved-save")
    try makeFile(externalSwitchSave, content: "external-switch-save")

    // 1. Default save preservation + real macOS Trash behavior on disposable profile.
    do {
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-trash", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/TestGame/slot1.sav")
        let depotDir = gpRoot.appendingPathComponent("tools/depots/910001", isDirectory: true)
        try makeFile(saveFile, content: "trash-default-save-data")
        try makeFile(depotDir.appendingPathComponent("game.exe"), content: "binary")

        let plan = GamePortUninstallScope.plan(gamePortRoot: gpRoot, profileDirectory: profileDir, depotDirectory: depotDir)
        let defaultCopy = GamePortConfirmOverlay.uninstallMessage(title: "Disposable Trash", plan: plan, preserveSaves: true)
        require(defaultCopy.contains("preserved-saves"), "Default uninstall copy must mention preserved-saves")
        let optOutCopy = GamePortConfirmOverlay.uninstallMessage(title: "Disposable Trash", plan: plan, preserveSaves: false)
        require(optOutCopy.contains("Trash"), "Opt-out uninstall copy must mention Trash")

        let backend = DisposableUninstallBackend(gamePortRoot: gpRoot)
        defer {
            for url in backend.trashedURLs {
                try? fm.removeItem(at: url)
            }
        }
        backend.trashHandler = { url in
            var resulting: NSURL?
            try fm.trashItem(at: url, resultingItemURL: &resulting)
            if let trashed = resulting as URL? {
                backend.trashedURLs.append(trashed)
                return trashed
            }
            return nil
        }
        let host = WindowsOptionsUninstallHost(gp: backend, current: DisposableGame(id: UUID(), steamAppID: 910001))
        host.openUninstall(title: "Disposable Trash", profileID: "disposable-trash", steamAppID: 910001, plan: plan)
        require(host.preserveSavesOnUninstall == true, "preserveSavesOnUninstall must default to true")
        require(host.confirmFocus == .cancel, "Initial confirmation focus must default to Cancel")

        // Move focus right to Confirm and confirm.
        host.handleConfirmationAction(.navigateRight)
        host.handleConfirmationAction(.confirm)

        require(backend.trashCalls == 1 && backend.permanentCalls == 0, "Default uninstall must use Trash only")
        require(host.closedCount == 1, "Successful uninstall must close options")
        require(!fm.fileExists(atPath: profileDir.path), "Trashed profile must be removed from original path")
        require(!fm.fileExists(atPath: depotDir.path), "Trashed depot must be removed from original path")
        require(backend.trashedURLs.count == 2, "Real FileManager.trashItem must produce trashed URLs for both targets")
        if let preserved = backend.lastResult?.preservedSavesURL {
            let data = try? String(contentsOf: preserved.appendingPathComponent("steamuser/Documents/TestGame/slot1.sav"), encoding: .utf8)
            require(data == "trash-default-save-data", "Preserved save must match original disposable save")
        } else {
            require(false, "Default uninstall must preserve Windows saves")
        }
    }

    // 2. Trash failure -> permanent fallback -> canceling permanent fallback leaves remaining files intact.
    do {
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-fallback-cancel", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/Fallback/save.sav")
        let depotDir = gpRoot.appendingPathComponent("tools/depots/910002", isDirectory: true)
        try makeFile(saveFile, content: "cancel-fallback-save")
        try makeFile(depotDir.appendingPathComponent("game.exe"), content: "binary")

        let plan = GamePortUninstallScope.plan(gamePortRoot: gpRoot, profileDirectory: profileDir, depotDirectory: depotDir)
        let backend = DisposableUninstallBackend(gamePortRoot: gpRoot)
        backend.trashHandler = { _ in throw CocoaError(.featureUnsupported) }

        let host = WindowsOptionsUninstallHost(gp: backend, current: DisposableGame(id: UUID(), steamAppID: 910002))
        host.openUninstall(title: "Disposable Fallback", profileID: "disposable-fallback-cancel", steamAppID: 910002, plan: plan)
        host.handleConfirmationAction(.navigateRight)
        host.handleConfirmationAction(.confirm)

        // Permanent fallback must now be presented with focus on Cancel.
        if case .permanentUninstall(_, _, _, let remaining, let reason, let preserveSaves, let preservedURL) = host.confirmation {
            require(remaining.targets.count == 2, "Fallback must list remaining targets")
            require(!reason.isEmpty, "Fallback must carry Trash failure reason")
            require(preserveSaves == true, "Fallback must remember preserveSaves choice")
            require(preservedURL != nil, "Saves should already be preserved before Trash attempt")
            require(host.confirmFocus == .cancel, "Permanent fallback must default focus to Cancel")
            let fallbackCopy = GamePortConfirmOverlay.uninstallMessage(
                title: "Disposable Fallback",
                plan: remaining,
                preserveSaves: preserveSaves,
                permanentReason: reason
            )
            require(fallbackCopy.contains("preserved"), "Permanent fallback copy with save preservation must state saves were preserved")
        } else {
            require(false, "Trash failure must transition UI to .permanentUninstall")
        }

        // Confirming while focus is on Cancel (or pressing Cancel) must cancel permanent deletion.
        host.handleConfirmationAction(.cancel)
        require(host.confirmation == nil, "Canceling permanent fallback must dismiss confirmation")
        require(backend.permanentCalls == 0, "Canceling permanent fallback must never invoke permanent deletion")
        require(host.closedCount == 0, "Canceling permanent fallback must not close options")
        require(fm.fileExists(atPath: profileDir.path), "Remaining profile must stay intact after canceling fallback")
        require(fm.fileExists(atPath: depotDir.path), "Remaining depot must stay intact after canceling fallback")
        require((try? String(contentsOf: saveFile, encoding: .utf8)) == "cancel-fallback-save", "Live save must stay intact after canceling fallback")
    }

    // 3. Missing / disconnected drive aborts cleanly without touching anything.
    do {
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-missing-drive", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/Drive/save.sav")
        try makeFile(saveFile, content: "missing-drive-save")

        let plan = GamePortUninstallScope.plan(gamePortRoot: gpRoot, profileDirectory: profileDir, depotDirectory: nil)
        let backend = DisposableUninstallBackend(gamePortRoot: gpRoot)
        backend.isVolumeReachable = { _ in false }

        let host = WindowsOptionsUninstallHost(gp: backend, current: DisposableGame(id: UUID(), steamAppID: nil))
        host.openUninstall(title: "Disposable Drive", profileID: "disposable-missing-drive", steamAppID: nil, plan: plan)
        host.handleConfirmationAction(.navigateRight)
        host.handleConfirmationAction(.confirm)

        require(backend.lastError as? GamePortUninstallError == .driveUnavailable(gpRoot.path), "Missing drive must report .driveUnavailable")
        require(backend.stopCalls == 0, "Missing drive must abort before attempting stop")
        require(host.confirmation == nil, "Missing drive must not trigger permanent fallback")
        require(host.closedCount == 0, "Missing drive must not close options")
        require(fm.fileExists(atPath: saveFile.path), "Missing drive must leave profile intact")
    }

    // 4. Failed stop aborts cleanly without preserving or deleting anything.
    do {
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-failed-stop", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/Running/save.sav")
        let depotDir = gpRoot.appendingPathComponent("tools/depots/910004", isDirectory: true)
        try makeFile(saveFile, content: "failed-stop-save")
        try makeFile(depotDir.appendingPathComponent("game.exe"), content: "binary")

        let plan = GamePortUninstallScope.plan(gamePortRoot: gpRoot, profileDirectory: profileDir, depotDirectory: depotDir)
        let backend = DisposableUninstallBackend(gamePortRoot: gpRoot)
        backend.stopShouldSucceed = false

        let host = WindowsOptionsUninstallHost(gp: backend, current: DisposableGame(id: UUID(), steamAppID: 910004))
        host.openUninstall(title: "Disposable Running", profileID: "disposable-failed-stop", steamAppID: 910004, plan: plan)
        host.handleConfirmationAction(.navigateRight)
        host.handleConfirmationAction(.confirm)

        require(backend.lastError as? GamePortUninstallError == .profileStillRunning("disposable-failed-stop"), "Failed stop must report .profileStillRunning")
        require(host.confirmation == nil, "Failed stop must not trigger permanent fallback")
        require(host.closedCount == 0, "Failed stop must not close options")
        require(fm.fileExists(atPath: saveFile.path), "Failed stop must leave profile intact")
        require(fm.fileExists(atPath: depotDir.path), "Failed stop must leave depot intact")
        require(!fm.fileExists(atPath: gpRoot.appendingPathComponent("preserved-saves/disposable-failed-stop").path), "Failed stop must not create preserved saves")
    }

    // 5. Regression evidence: no other title's saves were touched across all scenarios.
    require((try? String(contentsOf: otherProfileSave, encoding: .utf8)) == "other-title-live-save", "Other GamePort title's live save was modified")
    require((try? String(contentsOf: otherPreservedSave, encoding: .utf8)) == "other-title-preserved-save", "Other GamePort title's preserved save was modified")
    require((try? String(contentsOf: externalSwitchSave, encoding: .utf8)) == "external-switch-save", "External title's save was modified")

    if failures > 0 {
        exit(1)
    }
    print("Windows uninstall UI checks: PASS (default save preservation, real Trash, cancel fallback, missing drive, failed stop, other-title isolation)")
}

@main struct Runner {
    static func main() async {
        do {
            try await runAll()
        } catch {
            fputs("Windows uninstall UI check threw: \(error)\n", stderr)
            exit(1)
        }
    }
}
'''
    host = (
        host
        .replace('__UNINSTALL_MESSAGE__', uninstall_message)
        .replace('__PENDING_ENUM__', pending_enum)
        .replace('__DISMISS_FN__', dismiss_fn)
        .replace('__CONFIRM_FN__', confirm_fn)
        .replace('__GAMEPAD_FN__', gamepad_fn)
    )

    with tempfile.TemporaryDirectory(prefix='arcane-windows-uninstall-') as scratch:
        scratch = Path(scratch)
        source = scratch / 'main.swift'
        binary = scratch / 'windows-uninstall-check'
        fixture = scratch / 'disposable-root'
        fixture.mkdir()
        source.write_text(host)
        subprocess.run(
            ['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(source), str(BIN / 'NXLibraryCore.o'), '-o', str(binary)],
            cwd=ROOT,
            check=True,
            timeout=60,
        )
        env = dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN))
        result = subprocess.run([str(binary), str(fixture)], check=False, env=env, capture_output=True, text=True, timeout=30)
        if result.returncode != 0:
            raise RuntimeError(f'Windows uninstall check failed (exit {result.returncode}):\n{result.stdout}{result.stderr}')
        print(result.stdout.strip())


if __name__ == '__main__':
    main()
