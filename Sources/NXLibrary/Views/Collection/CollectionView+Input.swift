import SwiftUI
import AppKit
import NXLibraryCore
import ArcanePorting

/// Collection's controller, keyboard and pointer input.
extension CollectionView {
    func handle(_ action: GamepadAction) {
        if filterMenu != nil { return handleFilterMenu(action) }
        var moved = false
        let ids = rowIDs
        switch action {
        case .navigateLeft, .navigateRight:
            if isEmptyLibrary {
                let next = emptyActionFocus.moved(action == .navigateLeft ? .left : .right)
                moved = next != emptyActionFocus
                emptyActionFocus = next
            } else {
                let before = viewModel.librarySelection.selectedGameID
                viewModel.librarySelection.moveIDs(ids, by: action == .navigateLeft ? -1 : 1)
                moved = viewModel.librarySelection.selectedGameID != before
            }
        case .navigateUp, .navigateDown:
            break
        case .jumpToStart, .jumpToEnd:
            if isEmptyLibrary {
                let next = emptyActionFocus.jumped(toEnd: action == .jumpToEnd)
                moved = next != emptyActionFocus
                emptyActionFocus = next
            } else {
                let before = viewModel.librarySelection.selectedGameID
                viewModel.librarySelection.jumpIDs(ids, toEnd: action == .jumpToEnd)
                moved = viewModel.librarySelection.selectedGameID != before
            }
        case .tabPrevious:
            setFilter(filter.shifted(by: -1))
        case .tabNext:
            setFilter(filter.shifted(by: 1))
        case .rightStickPress:
            filterMenu = LibraryFilterMenuState()
            SoundEffectService.shared.play(.click)
        case .confirm:
            if let id = viewModel.librarySelection.selectedGameID, selectedCatalogGame != nil || selectedHubGame != nil {
                activate(id)
            } else if isEmptyLibrary {
                activateEmptyAction(emptyActionFocus)
            } else if !viewModel.isScanningLibrary, hasAnyGame, hasActiveLibraryFilter {
                clearLibraryFilters()
            }
        case .secondaryAction:
            if let hubGame = selectedHubGame {
                SoundEffectService.shared.play(.click)
                router.openSpotlightDetails(hubGame.id)
            } else if let game = selectedCatalogGame {
                if game.integration == .steam {
                    SoundEffectService.shared.play(.click)
                    router.openSpotlightDetails(game.id)
                } else {
                    router.showDetail(game.id)
                }
            }
        case .contextAction:
            if let hubGame = selectedHubGame {
                SoundEffectService.shared.play(.click)
                viewModel.openWindowsOptions(hubGame, from: .collection)
                return
            }
            if let steam = selectedCatalogGame, steam.integration == .steam {
                SoundEffectService.shared.play(.click)
                viewModel.openSteamOptions(steam, from: .collection)
                return
            }
            if let game = selectedGame { viewModel.openGameOptions(game, from: .collection) }
        case .cancel:
            router.showLibrary() // B goes home, like Selene's library.
        case .view:
            if settings.settings.viewButtonSwitches { router.showLibrary() }
        case .viewHold:
            router.isSearchPresented = true
        case .menu:
            router.isMenuPresented = true
        case .menuHold:
            router.openSettings(.startUp)
        }
        if moved { SoundEffectService.shared.play(.focus) }
    }

    private func handleFilterMenu(_ action: GamepadAction) {
        guard var menu = filterMenu else { return }
        switch action {
        case .navigateUp:
            if menu.moveVertical(by: -1) {
                filterMenu = menu
                SoundEffectService.shared.play(.focus)
            }
        case .navigateDown:
            if menu.moveVertical(by: 1) {
                filterMenu = menu
                SoundEffectService.shared.play(.focus)
            }
        case .navigateLeft, .navigateRight:
            let delta = action == .navigateLeft ? -1 : 1
            switch menu.focusedRow {
            case .platform: setPlatform(platform.shifted(by: delta))
            case .sort: setSort(sort.shifted(by: delta))
            }
        case .confirm:
            switch menu.focusedRow {
            case .platform: setPlatform(platform.cycled())
            case .sort: setSort(sort.cycled())
            }
        case .cancel, .rightStickPress:
            filterMenu = nil
            SoundEffectService.shared.play(.focus)
        default:
            break
        }
    }

    var emptyActionHintTitle: String {
        switch emptyActionFocus {
        case .addGame: return L10n.text("Add game")
        case .importBuilds: return L10n.text("Import existing builds")
        case .windowsGames: return L10n.text("Windows games")
        }
    }

    func moveEmptyAction(to next: EmptyLibraryAction) {
        guard emptyActionFocus != next else { return }
        emptyActionFocus = next
        SoundEffectService.shared.play(.focus)
    }

    func activateEmptyAction(_ action: EmptyLibraryAction) {
        emptyActionFocus = action
        SoundEffectService.shared.play(.click)
        switch action {
        case .addGame:
            router.openAddGame()
        case .importBuilds:
            viewModel.importExistingBuilds()
        case .windowsGames:
            router.openWindowsGames()
        }
    }

    /// A on a cover, or a double click: the library's games play or open Details; a Windows game plays the
    /// way GamePort picks (`HubPlayRoute`), or opens Stores & Setup when nothing can play it yet.
    func activate(_ id: UUID) {
        if let record = games.first(where: { $0.id == id }) {
            activateCatalog(record)
        } else if let hubGame = hubGames.first(where: { $0.id == id }) {
            SoundEffectService.shared.play(.click)
            guard hub.busy == nil, !hub.launchState.isLaunching else { return }
            if hub.playRoute(for: hubGame) == .storesSetup { router.openWindowsGames() }
            else { hub.activateUnifiedGame(hubGame) }
        }
    }

    func activateCatalog(_ record: CatalogGame) {
        if let native = record.nxnativeGame { play(native) }
        else if record.integration == .steam { SoundEffectService.shared.play(.click); SteamPlayCoordinator.shared.press(record) }
        else { SoundEffectService.shared.play(.click); router.showDetail(record.id) }
    }

    /// A on a cover: plays, or opens Details when the game is not built (Spotlight's rule).
    func play(_ game: PortedGame) {
        SoundEffectService.shared.play(.click)
        if game.isPlayableLocally {
            viewModel.launchGame(game)
        } else {
            router.showDetail(game.id)
        }
    }

    // MARK: - Keyboard

    var canHandleCollectionInput: Bool {
        !router.isMenuPresented &&
        !router.isSearchPresented &&
        router.route == .collection &&
        viewModel.allowsScreenInput &&
        !viewModel.isGameOptionsOpen &&
        !router.isScreenshotViewerOpen
    }

    func handleCollectionKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let action = KeyDownActionMapper.action(
            for: event,
            includeKeypadEnter: true,
            includeSecondaryShortcuts: true,
            includeTabShortcuts: true,
            override: { keyCode, mapped in
                if keyCode == 3 { return .rightStickPress } // F (Filter & Sort)
                // Esc falls through to the shell, which opens the Menu, unless the Filter & Sort menu is open.
                switch mapped {
                case .navigateUp, .navigateDown, .cancel:
                    return self.filterMenu != nil ? mapped : nil
                default:
                    return mapped
                }
            }
        ) else { return event }
        handle(action)
        return nil
    }
}
