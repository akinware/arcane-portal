import SwiftUI
import AppKit
import NXLibraryCore

/// Selection: appearing, filter and library changes, and keeping the selected game in the row.
extension SpotlightView {
    // MARK: - Selection

    func mutate(_ change: (inout SpotlightState) -> Void) {
        var state = viewModel.spotlight
        change(&state)
        if state != viewModel.spotlight { viewModel.spotlight = state }
    }

    func appear() {
        router.isSearchPresented = false
        store.preloadCachedStoreMetadata()
        if !viewModel.spotlight.startingTabApplied {
            mutate { $0.startingTabApplied = true }
            viewModel.librarySelection.query.filter = LibraryFilter(startingTab: settings.settings.startingTab)
            viewModel.librarySelection.query.platform = settings.settings.libraryPlatformFilter
            viewModel.librarySelection.query.sort = settings.settings.librarySortOrder
        }
        hadGames = !viewModel.visibleCatalogGames.isEmpty || !hub.unifiedGames.isEmpty
        reconcile()
        selectionChanged()
        pillFilter = filter
        pillVisible = filter != .all || platform != .all
        consumePendingMove()
        consumePendingSelect()
        consumePendingDetails()
    }

    /// Shows the pill for any non-default filter; returning to All games + All platforms flashes it for 1.2 s.
    func filterChanged(to next: LibraryFilter) {
        pillTask?.cancel()
        pillFilter = next
        pillVisible = true
        guard next == .all && platform == .all else { return }
        pillTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            pillVisible = false
        }
    }

    /// Selects the item whose Move was requested and lifts it.
    func consumePendingMove() {
        guard let key = router.pendingSpotlightMove else { return }
        router.pendingSpotlightMove = nil
        if !items.contains(where: { $0.key == key }) {
            if filter != .all { viewModel.librarySelection.query.filter = .all }
            if platform != .all { setPlatform(.all) }
        }
        let items = self.items
        guard let item = items.first(where: { $0.key == key }) else { return }
        cardMenu = nil
        mutate { state in
            state.cancelLift()
            state.select(item)
            state.beginLift(in: items)
        }
        SoundEffectService.shared.play(.click)
    }

    func gamesChanged() {
        store.preloadCachedStoreMetadata()
        // The whole library, not the filtered row: a filter change never
        // counts as "the library arrived".
        let hasGames = !viewModel.visibleCatalogGames.isEmpty || !hub.unifiedGames.isEmpty
        // The library loads after the first frame: a card picked while it was
        // empty gives way to the restored (or first) game.
        if !hadGames, hasGames, case .card = selectedItem {
            mutate { $0.selectedKey = nil }
        }
        hadGames = hasGames
        reconcile()
        if selectedItem == .card(.mods) { openStore() }
    }

    func reconcile() {
        // The lifted tile vanished (library reload, settings change): put it back.
        if let lifted = viewModel.spotlight.lift?.key, !items.contains(where: { $0.key == lifted }) {
            mutate { $0.cancelLift() }
        }
        let preferred = settings.settings.restoreLastGame ? settings.lastSelectedGameID : nil
        let items = self.items
        mutate { $0.reconcile(with: items, preferredGameID: preferred) }
    }

    func setFilter(_ next: LibraryFilter) {
        guard next != filter else { return }
        viewModel.librarySelection.query.filter = next
        mutate { $0.focus = .row }
        reconcile() // Same frame: the selection is never missing from the row.
        SoundEffectService.shared.play(.tabSwitch)
    }

    func setPlatform(_ next: LibraryPlatformFilter) {
        guard next != platform else { return }
        viewModel.librarySelection.query.platform = next
        if settings.settings.libraryPlatformFilter != next {
            settings.settings.libraryPlatformFilter = next
        }
        mutate { $0.focus = .row }
        reconcile()
        SoundEffectService.shared.play(.tabSwitch)
    }

    func setSort(_ next: LibrarySortOrder) {
        guard next != sort else { return }
        viewModel.librarySelection.query.sort = next
        if settings.settings.librarySortOrder != next {
            settings.settings.librarySortOrder = next
        }
        mutate { $0.focus = .row }
        reconcile()
        SoundEffectService.shared.play(.tabSwitch)
    }

    func selectionChanged() {
        if selectedItem == .card(.mods) { openStore() } else { storeHost.close() }
        updateModsBackdrop()
        // A Steam game is a game too: moving to or from it keeps the art until the next arrives, never the wallpaper.
        artRule.select(viewModel.spotlight.selectedKey, isGame: selectedGame != nil || selectedCatalogGame?.integration == .steam)
        reloadMods()
        startModsOnline(viewModel.spotlight.focus)
        let game = selectedGame
        if let id = game?.id ?? selectedCatalogGame?.id { settings.rememberLastSelectedGame(id) }
        loadAchievements()
        if let game { store.loadStoreMetadata(for: game) }
    }
}
