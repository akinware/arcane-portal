import SwiftUI
import AppKit
import NXLibraryCore
import ArcanePorting

/// Collection's controller, keyboard and pointer input.
extension CollectionView {
    func handle(_ action: GamepadAction) {
        var moved = false
        let ids = rowIDs
        switch action {
        case .navigateLeft, .navigateRight:
            if ids.isEmpty, !hasAnyGame, !viewModel.isScanningLibrary {
                let next: EmptyLibraryAction = action == .navigateLeft ? .addGame : .importBuilds
                if emptyLibraryAction != next {
                    emptyLibraryAction = next
                    moved = true
                }
            } else {
                let before = viewModel.librarySelection.selectedGameID
                viewModel.librarySelection.moveIDs(ids, by: action == .navigateLeft ? -1 : 1)
                moved = viewModel.librarySelection.selectedGameID != before
            }
        case .navigateUp, .navigateDown:
            break
        case .jumpToStart, .jumpToEnd:
            if ids.isEmpty, !hasAnyGame, !viewModel.isScanningLibrary {
                let next: EmptyLibraryAction = action == .jumpToStart ? .addGame : .importBuilds
                if emptyLibraryAction != next {
                    emptyLibraryAction = next
                    moved = true
                }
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
            setFilter(filter.cycled())
        case .confirm:
            if let id = viewModel.librarySelection.selectedGameID, selectedCatalogGame != nil || selectedHubGame != nil {
                activate(id)
            } else if !viewModel.isScanningLibrary {
                if hasAnyGame {
                    if filter != .all { setFilter(.all) }
                } else {
                    SoundEffectService.shared.play(.click)
                    switch emptyLibraryAction {
                    case .addGame: router.openAddGame()
                    case .importBuilds: viewModel.importExistingBuilds()
                    }
                }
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

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // An alert or sheet owns Return and Esc; consuming them here would
            // replay the action that raised the alert.
            guard !router.isMenuPresented,
                  !NativeMenuCommands.shared.isTracking,
                  !router.isSearchPresented,
                  router.route == .collection,
                  viewModel.allowsScreenInput,
                  !viewModel.isGameOptionsOpen,
                  !router.isScreenshotViewerOpen,
                  let window = event.window,
                  !window.isSheet,
                  window.attachedSheet == nil,
                  NSApp.modalWindow == nil,
                  !(window.firstResponder is NSText) else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            guard modifiers.isEmpty else { return event }
            let action: GamepadAction
            switch event.keyCode {
            case 123: action = .navigateLeft
            case 124: action = .navigateRight
            case 36, 49: action = .confirm
            case 7: action = .secondaryAction   // X
            case 16: action = .contextAction    // Y
            case 12: action = .tabPrevious      // Q
            case 14: action = .tabNext          // E
            default: return event               // Esc falls through to the shell, which opens the Menu.
            }
            handle(action)
            return nil
        }
    }

    func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}
