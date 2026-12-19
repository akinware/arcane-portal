import AppKit
import Foundation
import GamePortKit
import NXLibraryCore

/// Callback used by Settings-originated GamePort operations to surface errors through `AppViewModel.showSettingsNotice`.
typealias GamePortSettingsErrorHandler = @MainActor (_ title: String, _ message: String, _ retry: (() -> Void)?) -> Void

/// Confirmation payload for moving GamePort's data folder to another drive or back to the internal SSD.
struct PendingStorageMove: Identifiable, Equatable {
    let id = UUID()
    let plan: StorageMovePlan
    let nonAPFSWarning: String?
}

/// Thread-safe cancellation flag polled by `StorageMove.perform`.
final class StorageMoveCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

extension GamePortConsoleModel {
    /// True while a game launch is in progress or a game is currently running.
    var isGameActiveForStorageMove: Bool {
        if launchState.isLaunching { return true }
        switch launchState {
        case .running, .closing:
            return true
        default:
            break
        }
        return macSteamStart != nil
    }

    /// Title shown in the Settings storage progress row while moving files.
    var storageMoveProgressTitle: String {
        let fraction = min(max(storageMoveProgress?.fraction ?? 0, 0), 1)
        let pct = Int((fraction * 100).rounded())
        return "Moving games… \(pct)%"
    }

    /// Subtitle shown in the Settings storage progress row while moving files.
    var storageMoveProgressSubtitle: String {
        guard let progress = storageMoveProgress else { return "Preparing to move files…" }
        let item = progress.currentItem.trimmingCharacters(in: .whitespacesAndNewlines)
        return item.isEmpty ? "Copying files…" : item
    }

    /// Verifies that no game is launching/running, no Steam download is active, and no other job or move is running.
    /// Logs a clear status message with `say(_:)` and surfaces a Settings notice when `onError` is provided.
    @discardableResult
    func canStartStorageMove(onError: GamePortSettingsErrorHandler? = nil) -> Bool {
        if isMovingStorage {
            let message = "GamePort is already moving your data folder. Wait for it to finish or cancel it first."
            say("✗ \(message)")
            onError?("Storage move already in progress", message, nil)
            return false
        }
        if isGameActiveForStorageMove {
            let message = "Close any launching or running Windows game before changing your GamePort folder."
            say("✗ \(message)")
            onError?("Cannot change GamePort folder", message, nil)
            return false
        }
        if let download = downloadQueue.activeEntry {
            let message = "Wait for \(download.title) (\(download.storefront.displayName)) to finish downloading, or pause or cancel it before changing your GamePort folder."
            say("✗ \(message)")
            onError?("Cannot change GamePort folder", message, nil)
            return false
        }
        if let busy {
            let message = "Wait for \(busy) to finish before changing your GamePort folder."
            say("✗ \(message)")
            onError?("GamePort is busy", message, nil)
            return false
        }
        return true
    }

    /// Opens a folder picker and plans a move of the GamePort data folder to the chosen drive/folder.
    func chooseStorageMoveDestination(onError: GamePortSettingsErrorHandler? = nil) {
        guard canStartStorageMove(onError: onError) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose a folder on an APFS drive (e.g. External SSD) to move your GamePort games, engines and Windows copies into."
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        planStorageMove(to: chosen, onError: onError)
    }

    /// Plans a move of the GamePort data folder back to the internal SSD (`StoragePreference.anchorDirectory`).
    func planMoveToInternalStorage(onError: GamePortSettingsErrorHandler? = nil) {
        planStorageMove(to: StoragePreference.anchorDirectory, onError: onError)
    }

    /// Calls `StorageMove.plan(to:)` and presents the confirmation sheet, or reports the failure via `onError`.
    func planStorageMove(to destination: URL, onError: GamePortSettingsErrorHandler? = nil) {
        guard canStartStorageMove(onError: onError) else { return }
        do {
            let plan = try StorageMove.plan(to: destination)
            let warning = plan.destinationIsAPFS
                ? nil
                : StorageInfo.inspect(plan.destination, isCustom: true).warning
            pendingStorageMove = PendingStorageMove(plan: plan, nonAPFSWarning: warning)
        } catch {
            say("✗ \(error)")
            let message = GamePortErrorPresentation.message(
                for: error,
                fallback: "GamePort could not prepare to move your files to the chosen folder. Check the drive and available space, then try again."
            )
            onError?(
                "Could not plan storage move",
                message,
                { [weak self] in self?.planStorageMove(to: destination, onError: onError) }
            )
        }
    }

    /// Dismisses the pending storage move confirmation without moving anything.
    func cancelPendingStorageMove() {
        pendingStorageMove = nil
    }

    /// Runs `StorageMove.perform` on a background task with live progress and cancellation support.
    func confirmStorageMove(onError: GamePortSettingsErrorHandler? = nil) {
        guard let pending = pendingStorageMove else { return }
        pendingStorageMove = nil
        guard canStartStorageMove(onError: onError) else { return }

        let plan = pending.plan
        let destination = plan.destination
        let cancelBox = StorageMoveCancellationBox()
        storageMoveCancellation = cancelBox
        storageMoveErrorHandler = onError
        storageMoveCancelRequested = false
        storageMoveProgress = nil
        isMovingStorage = true
        busy = "Moving games (0%)"
        say("▶ Moving games to \(destination.path)")

        Task.detached(priority: .userInitiated) {
            do {
                let info = try StorageMove.perform(
                    plan,
                    progress: { prog in
                        Task { @MainActor in
                            let model = GamePortConsoleModel.shared
                            guard model.isMovingStorage else { return }
                            if model.storageMoveProgress != prog {
                                model.storageMoveProgress = prog
                            }
                            let pct = Int((min(max(prog.fraction, 0), 1) * 100).rounded())
                            let busyLabel = "Moving games (\(pct)%)"
                            if model.busy != busyLabel {
                                model.busy = busyLabel
                            }
                        }
                    },
                    isCancelled: {
                        cancelBox.isCancelled
                    }
                )
                await MainActor.run {
                    self.finishStorageMove(movedTo: info.root, error: nil, wasCancelled: false, plannedDestination: destination)
                }
            } catch {
                let cancelled = cancelBox.isCancelled
                await MainActor.run {
                    self.finishStorageMove(movedTo: nil, error: error, wasCancelled: cancelled, plannedDestination: destination)
                }
            }
        }
    }

    /// Requests cancellation of the active storage move.
    func cancelStorageMove() {
        guard isMovingStorage else { return }
        storageMoveCancelRequested = true
        storageMoveCancellation?.cancel()
    }

    private func finishStorageMove(movedTo destination: URL?, error: Error?, wasCancelled: Bool, plannedDestination: URL) {
        let onError = storageMoveErrorHandler
        storageMoveErrorHandler = nil
        isMovingStorage = false
        storageMoveProgress = nil
        storageMoveCancelRequested = false
        storageMoveCancellation = nil
        busy = nil

        switch GamePortStorageMoveOutcome.resolve(
            movedTo: destination,
            error: error,
            wasCancelled: wasCancelled,
            fallback: "GamePort could not finish moving your games. Your existing files were kept in place."
        ) {
        case .moved(let movedDestination):
            reloadStorage()
            say("✓ Moved your games to \(movedDestination.path)")
        case .cancelled:
            reloadStorage()
            say("Cancelled moving your games. Your files were left where they were.")
        case .failed(let message):
            reloadStorage()
            if let error { say("✗ \(error)") } else { say("✗ \(message)") }
            onError?(
                "Could not move GamePort folder",
                message,
                { [weak self] in self?.planStorageMove(to: plannedDestination, onError: onError) }
            )
        }
    }

    /// Switches to another folder without moving any existing games or engines.
    func chooseUseAnotherStorageFolder(onError: GamePortSettingsErrorHandler? = nil) {
        guard canStartStorageMove(onError: onError) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose a folder on an APFS drive (e.g. External SSD) for GamePort games and engines. Nothing is moved."
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        useStorageFolder(chosen, onError: onError)
    }

    private func useStorageFolder(_ chosen: URL, onError: GamePortSettingsErrorHandler?) {
        do {
            let info = try StorageInfo.setCustomRoot(chosen)
            reloadStorage()
            say(info.warning.map { "✗ \($0)" } ?? "✓ GamePort now keeps games in \(info.root.path)")
        } catch {
            reloadStorage()
            say("✗ Could not use that folder: \(error)")
            let message = GamePortErrorPresentation.message(
                for: error,
                fallback: "GamePort could not switch to the selected folder. Check folder permissions and try again."
            )
            onError?(
                "Could not use selected folder",
                message,
                { [weak self] in self?.useStorageFolder(chosen, onError: onError) }
            )
        }
    }

    /// Switches back to the internal SSD folder without moving any files from the external drive.
    func useInternalStorageWithoutMoving(onError: GamePortSettingsErrorHandler? = nil) {
        guard canStartStorageMove(onError: onError) else { return }
        do {
            _ = try StorageInfo.resetToDefault()
            reloadStorage()
            say("✓ GamePort now keeps games on the internal SSD.")
        } catch {
            reloadStorage()
            say("✗ \(error)")
            let message = GamePortErrorPresentation.message(
                for: error,
                fallback: "GamePort could not switch back to the internal SSD folder. Try again."
            )
            onError?(
                "Could not switch to internal SSD",
                message,
                { [weak self] in self?.useInternalStorageWithoutMoving(onError: onError) }
            )
        }
    }
}
