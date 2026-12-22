import SwiftUI
import AppKit
import Combine
import NXLibraryCore

/// The shell's screen: its layers, overlays and modifiers, split from `body` for the type checker.
extension AppShellView {
    /// The screen plus the overlays that sit on it; split from `body` for the type checker.
    private var layers: some View {
        ZStack {
            let background = sharedBackdrop ?? SeleneBackdropRequest(style: backdropStyle, still: true)
            SeleneBackdrop(baseOpacity: background.baseOpacity, still: background.still, modsTint: background.modsTint)
                .environment(\.seleneBackdropStyle, background.style)
                .environment(\.seleneSharesBackdrop, false)
                .blur(radius: contentBlur)
            content
                // Game options, Add game and the console blur the screen behind instead of darkening it.
                .blur(radius: contentBlur)
                // Keep artwork/tiles drawn and warm, as during Spotlight's entrance, while the full page covers them.
                .opacity(fullScreenCover ? 0.001 : 1)
                .allowsHitTesting(!fullScreenCover && !router.route.isOverlay && !viewModel.isGameOptionsOpen)
            if router.route == .addGame {
                AddGameView(viewModel: viewModel,
                            router: router,
                            artwork: artwork,
                            showsHints: settings.settings.showButtonHints,
                            reviewSelectionID: setupSourceEntryID)
                    .opacity(opacityBelowCover(0.8))
                    .allowsHitTesting(!currentBackdropCover.covers(0.8))
                    .transition(overlayTransition)
                    .zIndex(0.8)
            }
            if router.route == .windowsGames {
                WindowsGamesConsoleView(viewModel: viewModel, router: router, showsHints: settings.settings.showButtonHints)
                    .opacity(opacityBelowCover(0.8))
                    .allowsHitTesting(!currentBackdropCover.covers(0.8))
                    .transition(overlayTransition)
                    .zIndex(0.8)
            }
            if router.route == .console {
                ConsoleView(viewModel: viewModel, router: router,
                            showsHints: settings.settings.showButtonHints)
                    .opacity(opacityBelowCover(0.8))
                    .allowsHitTesting(!currentBackdropCover.covers(0.8))
                    .transition(overlayTransition)
                    .zIndex(0.8)
            }
            if router.isSearchPresented && isHomeRoute {
                FindGameView(router: router, viewModel: viewModel, playSessions: playSessions,
                             artwork: artwork)
                    .opacity(opacityBelowCover(0.5))
                    .allowsHitTesting(!currentBackdropCover.covers(0.5))
                    .transition(.opacity)
                    .zIndex(0.5)
            }
            if viewModel.showSetupCheck {
                Group {
                    if viewModel.firstRunSetup.page == .found {
                        FoundGamesSetupView(viewModel: viewModel,
                                            steamRoot: sources.discoveryRoot,
                                            onOpenLibrary: { importPorted in
                                                finishFromFound(importPorted: importPorted)
                                            },
                                            onOpenWindowsGames: { importPorted in
                                                finishFromFound(importPorted: importPorted, openWindowsGames: true)
                                            })
                    } else if viewModel.firstRunSetup.page == .games {
                        YourGamesSetupView(viewModel: viewModel,
                                           onChooseFiles: { chooseFirstGame(usingFolder: false) },
                                           onChooseFolder: { chooseFirstGame(usingFolder: true) },
                                           onFinish: {
                                               viewModel.completeSetup()
                                               router.navigate(to: .library)
                                           })
                    } else {
                        SetupCheckView(viewModel: viewModel, isFirstRun: !viewModel.setupCompleted)
                    }
                }
                    .transition(.opacity)
                    .zIndex(ShellBackdropCover.setup.priority)
                    .transformPreference(SeleneBackdropRequestKey.self) { $0?.priority = ShellBackdropCover.setup.priority }
            }
            if showsWelcome {
                ArcaneWelcomeView(steamEnabled: sources.configuration.isEnabled,
                                  steamRoot: sources.discoveryRoot,
                                  appsFolder: viewModel.gameAppsFolder,
                                  onAddSteam: {
                                      sources.configure(enabled: true, root: sources.discoveryRoot)
                                  },
                                  onExit: closeWelcome)
                    .opacity(opacityBelowCover(ShellBackdropCover.welcome.priority))
                    .allowsHitTesting(!currentBackdropCover.covers(ShellBackdropCover.welcome.priority))
                    .transition(.opacity)
                    // Below Setup: a Setup check that opens after the welcome owns the input, so it is drawn on top.
                    .zIndex(ShellBackdropCover.welcome.priority)
                    .transformPreference(SeleneBackdropRequestKey.self) { $0?.priority = ShellBackdropCover.welcome.priority }
            }
            if let game = viewModel.gameToClose {
                closeGameOverlay(game)
                    .transition(.opacity)
                    .zIndex(3)
            }
            if let game = viewModel.gameToRemove {
                removeGameOverlay(game)
                    .transition(.opacity)
                    .zIndex(3)
            }
            if showsUpdateOffer {
                updateOfferOverlay()
                    .transition(.opacity)
                    .zIndex(3)
            }
            if showsInstallFailure, let game = viewModel.gameWithInstallFailure {
                installFailureOverlay(game)
                    .transition(.opacity)
                    .zIndex(3)
            }
            if showsSettingsNotice, let notice = viewModel.settingsNotice {
                settingsNoticeOverlay(notice)
                    .transition(.opacity)
                    .zIndex(4)
            }
            if router.isMenuPresented {
                Group {
                    if router.isThemePickerOpen {
                        ThemePickerView(viewModel: viewModel, router: router, settings: settings, games: viewModel.libraryGames)
                            .transition(.opacity)
                            .transformPreference(SeleneBackdropRequestKey.self) { $0?.priority = ShellBackdropCover.themePicker.priority }
                    } else {
                        MenuOverlayView(
                            router: router,
                            onSelect: { runMenuAction($0) },
                            onSelectPower: { runPower($0) }
                        )
                        .transition(.opacity)
                    }
                }
                .opacity(opacityBelowCover(ShellBackdropCover.themePicker.priority))
                .allowsHitTesting(!currentBackdropCover.covers(ShellBackdropCover.themePicker.priority))
                .zIndex(ShellBackdropCover.themePicker.priority)
            }
            if let game = viewModel.gameForSettingsSheet {
                GameOptionsView(
                    viewModel: viewModel,
                    game: game,
                    origin: viewModel.gameOptionsOrigin,
                    onClose: { viewModel.gameForSettingsSheet = nil },
                    onShowBuild: {
                        viewModel.gameForSettingsSheet = nil
                        router.openAddGame()
                    },
                    onMove: {
                        viewModel.gameForSettingsSheet = nil
                        router.requestSpotlightMove(SpotlightItem.game(game.id).key)
                    },
                    opensMods: viewModel.gameOptionsOpensMods
                )
                .opacity(opacityBelowCover(2))
                .allowsHitTesting(!currentBackdropCover.covers(2))
                .transition(overlayTransition)
                .zIndex(2)
            }
            if let game = viewModel.steamOptionsGame {
                SteamOptionsView(
                    viewModel: viewModel,
                    game: game,
                    origin: viewModel.gameOptionsOrigin,
                    onClose: { viewModel.steamOptionsGame = nil },
                    onMove: {
                        viewModel.steamOptionsGame = nil
                        router.requestSpotlightMove(SpotlightItem.game(game.id).key)
                    }
                )
                .opacity(opacityBelowCover(2))
                .allowsHitTesting(!currentBackdropCover.covers(2))
                .id(game.id)
                .transition(overlayTransition)
                .zIndex(2)
            }
            if let game = viewModel.windowsOptionsGame {
                WindowsOptionsView(
                    viewModel: viewModel,
                    game: game,
                    origin: viewModel.gameOptionsOrigin,
                    onClose: { viewModel.windowsOptionsGame = nil },
                    onOpenCatalog: {
                        viewModel.windowsOptionsGame = nil
                        router.openWindowsGames()
                    }
                )
                .opacity(opacityBelowCover(2))
                .allowsHitTesting(!currentBackdropCover.covers(2))
                .id(game.id)
                .transition(overlayTransition)
                .zIndex(2)
            }
            if let game = viewModel.hubArtworkGame {
                ChangeArtworkView(viewModel: viewModel, subject: PersonalizationSubject(hub: game)) {
                    viewModel.hubArtworkGame = nil
                }
                .opacity(opacityBelowCover(2))
                .allowsHitTesting(!currentBackdropCover.covers(2))
                .id(game.id)
                .transition(overlayTransition)
                .zIndex(2)
            }
            SpotlightSteamDownloadOverlay(viewModel: viewModel)
                .zIndex(3)
        }
        .onPreferenceChange(SeleneBackdropRequestKey.self, perform: updateSharedBackdrop)
        .onReceive(NotificationCenter.default.publisher(for: .nxHubChangeArtwork)) { note in
            guard let game = note.object as? UnifiedHubGame, !viewModel.isGameOptionsOpen else { return }
            viewModel.hubArtworkGame = game
        }
    }

    /// Layers with environment, sheets and lifecycle; split from `body` for the type checker.
    private var styled: some View {
        layers
        .allowsHitTesting(!nativeMenus.isTracking)
        .background(FullscreenCursorView())
        .background(StartupWindowView(fullscreen: settings.settings.startInFullscreen) {
            viewModel.isWindowSettling = false
        })
        .modifier(NativeMenuAvailabilityModifier(
            spotlightSelection: viewModel.spotlightStore,
            librarySelection: viewModel.librarySelectionStore,
            availability: { nativeMenuAvailability }
        ))
        .overlay {
            SessionCardLayer(presenter: sessionCard, game: playedGame,
                             metadata: store.storeMetadata, artwork: artwork)
        }
        .background { launchCover }
        .modifier(SoundCueHooks(router: router, viewModel: viewModel))
        // Inside the canvas root so the sheet inherits the window's canvas units.
        .seleneCanvasRoot()
        .seleneAnimation(SeleneTheme.screen, value: viewModel.optionsGameID)
        .seleneAnimation(SeleneTheme.quick, value: router.isMenuPresented)
        .seleneAnimation(SeleneTheme.screen, value: router.isThemePickerOpen)
        .seleneAnimation(SeleneTheme.quick, value: router.isSearchPresented)
        .seleneAnimation(SeleneTheme.screen, value: viewModel.showSetupCheck)
        .seleneAnimation(SeleneTheme.screen, value: viewModel.firstRunSetup.page)
        .seleneAnimation(SeleneTheme.screen, value: router.route == .addGame)
        .seleneAnimation(SeleneTheme.screen, value: router.route == .windowsGames)
        .seleneAnimation(SeleneTheme.screen, value: router.route == .console)
        .seleneAnimation(SeleneTheme.quick, value: viewModel.gameToClose?.id)
        .seleneAnimation(SeleneTheme.quick, value: viewModel.gameToRemove?.id)
        .seleneAnimation(SeleneTheme.quick, value: viewModel.gameWithInstallFailure?.id)
        .seleneAnimation(SeleneTheme.quick, value: viewModel.settingsNotice?.id)
        .seleneAnimation(SeleneTheme.quick, value: showsUpdateOffer)
        .environment(\.seleneReduceMotion, reduceMotion)
        .environment(\.seleneBackdropStyle, backdropStyle)
        .environment(\.seleneSharesBackdrop, true)
        .environment(\.seleneShowButtonHints, settings.settings.showButtonHints)
        .environment(\.seleneButtonNames, settings.settings.buttonNames)
        .environmentObject(updater)
        .environmentObject(sources)
        .onAppear { [sources] in
            steamWatcher.onChange = { [weak sources] in sources?.steamFilesChanged() }
            sources.startIfEnabled()
        }
        .onReceive(sources.$libraryRoots) { roots in steamWatcher.watch(roots, root: sources.configuration.rootURL) }
        .preferredColorScheme(.dark)
        .frame(minWidth: 1100, minHeight: 700)
        .onAppear(perform: startRuntime)
        .onLocalKeyDown(
            isEnabled: { !nativeDialogOwnsInput },
            textFieldPolicy: .allowCustomHandler,
            allowModifierKeys: true,
            perform: handleGestureKeyDown
        )
        .onReceive(settings.$loadError) { error in
            guard error != nil else { return }
            let writing = settings.errorKind == .writing
            viewModel.showSettingsNotice(
                title: writing ? L10n.text("Settings not saved") : L10n.text("Settings unavailable"),
                message: writing ? L10n.text("Your changes could not be saved. Try again.")
                    : L10n.text("Defaults are in use. Your previous settings file has been kept."),
                retry: writing ? { _ = settings.save() } : nil)
            viewModel.settingsNotice?.onDismiss = { settings.dismissError() }
        }
        .onDisappear {
            runningGames.stop()
            SteamPlayCoordinator.shared.stop()
            SteamPlaytimeCoordinator.shared.stop()
            SteamAchievementsStore.shared.stop()
            steamWatcher.stop()
        }
        .onChange(of: viewModel.libraryGames) { _, games in
            runningGames.setGames(games)
        }
        .onChange(of: viewModel.catalogGames) { _, games in
            SteamPlayCoordinator.shared.setGames(games, sources: viewModel.catalogSourceConfigurations)
            SteamPlaytimeCoordinator.shared.setGames(games, sources: viewModel.catalogSourceConfigurations)
        }
        .onChange(of: viewModel.catalogSourceConfigurations) { _, sources in
            SteamPlayCoordinator.shared.setGames(viewModel.catalogGames, sources: sources)
            SteamPlaytimeCoordinator.shared.setGames(viewModel.catalogGames, sources: sources)
            SteamAchievementsStore.shared.setSources(sources)
        }
        .onReceive(playSessions.starts) { gameID in
            // A game that starts leads the Spotlight row, as on a console's home; a move in progress is left alone.
            guard viewModel.spotlight.lift == nil else { return }
            let order = SpotlightRow.playing(gameID, previousOrder: settings.settings.spotlightOrder)
            if order != settings.settings.spotlightOrder { settings.settings.spotlightOrder = order }
        }
        .onReceive(runningGames.$endedSession) { summary in
            sessionCard.ended(summary, enabled: settings.settings.showsSessionCard)
        }
        .onReceive(SteamPlayCoordinator.shared.$endedSession) { summary in
            sessionCard.ended(summary, enabled: settings.settings.showsSessionCard)
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxHubPlayStarted)) { note in
            guard let start = note.object as? HubPlayStart else { return }
            startWindowsLaunch(start)
        }
        .onReceive(SteamPlayCoordinator.shared.$launchScreen) { screen in
            // A Steam game's launch screen is the nxnative one: shown on Play, leaving when the coordinator says.
            guard let screen else { return }
            if viewModel.launchOverlay?.game.id == screen.gameID {
                if screen.ready { viewModel.launchOverlay?.isReady = true }
            } else if !screen.ready, viewModel.launchOverlay == nil, let game = playedGame(screen.gameID) {
                viewModel.launchOverlay = LaunchOverlayState(game: game)
                SoundEffectService.shared.play(.launch)
            } else {
                // Not on screen (another launch is) or already over: there is no wait to hold the front for.
                SteamPlayCoordinator.shared.launchScreenClosed(screen.gameID)
            }
        }
        .onChange(of: viewModel.launchOverlay?.game.id) { _, shown in
            // The screen faded, the player dismissed it or another game's took its place: Arcane stops holding
            // the front for the Steam game.
            if let screen = SteamPlayCoordinator.shared.launchScreen, shown != screen.gameID {
                SteamPlayCoordinator.shared.launchScreenClosed(screen.gameID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            sessionCard.becameActive()
            SteamPlaytimeCoordinator.shared.refresh()
        }
        .onChange(of: settings.settings.steamInBackground, initial: true) { _, on in
            GamePortConsoleModel.shared.keepsSteamInBackground = on
        }
        .onChange(of: settings.settings.showsSessionCard) { _, on in
            if !on { sessionCard.clear() }
        }
        .onChange(of: showsUpdateOffer) { viewModel.isUpdateOfferOpen = $1 }
        // Closing clears it once the fade has ended (`closeWelcome`), so nothing under it moves or takes input before.
        .onChange(of: showsWelcome) { if $1 { viewModel.isWelcomeOpen = true } }
        .onChange(of: router.route) { _, route in
            recordLastHome(route)
            switch route {
            case .addGame:
                viewModel.porting.addGameDidBecomeVisible(
                    defaults: settings.settings.gameDefaults,
                    returningFromBack: router.isReturningFromBack,
                    preservingSelection: setupSourceEntryID != nil
                )
            case .library, .collection, .detail:
                setupSourceEntryID = nil
                viewModel.porting.addGameDidLeave()
            default:
                break
            }
        }
    }

    var nativeGameCommands: some View {
        styled
        .environment(\.locale, localization.context.formatLocale)
        .environment(\.nxAppLocale, localization.context)
        .environment(\.catalogPersonalizations, viewModel.personalizations)
        .onChange(of: settings.settings.appLanguage) { updateLocale() }
        .onChange(of: settings.settings.appRegion) { updateLocale() }
        .onReceive(NotificationCenter.default.publisher(for: .nxLibraryPlayFocused)) { _ in
            guard !router.isMenuPresented,
                  nativeMenuAvailability.play,
                  !viewModel.isGameOptionsOpen,
                  !isCloseGameOpen,
                  let focused = viewModel.currentFocusedPlayedGame else { return }
            switch focused {
            case .nxnative(let game):
                viewModel.launchGame(game)
            case .steam(let game):
                SteamPlayCoordinator.shared.press(game)
            case .windows(let game):
                let hub = GamePortConsoleModel.shared
                guard hub.busy == nil, !hub.launchState.isLaunching else { return }
                if hub.playRoute(for: game) == .storesSetup { router.openWindowsGames() }
                else { hub.activateUnifiedGame(game) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxLibraryOpenDetails)) { _ in
            guard !router.isMenuPresented,
                  nativeMenuAvailability.details,
                  !viewModel.isGameOptionsOpen,
                  !isCloseGameOpen,
                  isHomeRoute,
                  let focused = viewModel.currentFocusedPlayedGame else { return }
            if router.route == .library {
                viewModel.spotlight.showGameDetails()
            } else {
                switch focused {
                case .nxnative(let game):
                    router.showDetail(game.id)
                case .steam(let game):
                    router.openSpotlightDetails(game.id)
                case .windows(let game):
                    router.openSpotlightDetails(game.id)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxLibraryOpenGameOptions)) { _ in
            guard nativeMenuAvailability.options else { return }
            switch router.route {
            case .library, .collection:
                let origin: GameOptionsOrigin = router.route == .library ? .spotlight : .collection
                switch viewModel.currentFocusedPlayedGame {
                case .nxnative(let game):
                    viewModel.openGameOptions(game, from: origin)
                case .steam(let game):
                    viewModel.openSteamOptions(game, from: origin)
                case .windows(let game):
                    viewModel.openWindowsOptions(game, from: origin)
                case nil:
                    break
                }
            case .detail(let id):
                if let game = viewModel.libraryGames.first(where: { $0.id == id }) {
                    viewModel.openGameOptions(game, from: .details)
                }
            default:
                break
            }
        }
    }

    // MARK: - Windows games

    /// A Windows game Play started: the launch screen covers the wait, as for Arcane's own games, and leaves when
    /// the game is up or the start failed; the session card follows when it quits (`HubPlayWatch`).
    func startWindowsLaunch(_ start: HubPlayStart) {
        // Another game's screen already up keeps the screen; this game is still followed for its session card.
        if viewModel.launchOverlay == nil {
            viewModel.launchOverlay = LaunchOverlayState(game: .windows(start.game))
        }
        HubPlayWatch.shared.watch(start, model: GamePortConsoleModel.shared, sessions: playSessions) { event in
            switch event {
            case .ready(let gameID):
                guard viewModel.launchOverlay?.game.id == gameID else { return }
                SoundEffectService.shared.play(.gameReady)
                viewModel.launchOverlay?.isReady = true
            case .failed(let gameID):
                if viewModel.launchOverlay?.game.id == gameID { viewModel.dismissLaunchOverlay() }
            case .ended(let summary):
                sessionCard.ended(summary, enabled: settings.settings.showsSessionCard)
            }
        }
    }
}

/// Observes selection stores locally so native menu availability updates on cursor moves
/// without forcing `AppShellView` to subscribe to `spotlightStore` or `librarySelectionStore`.
private struct NativeMenuAvailabilityModifier: ViewModifier {
    @ObservedObject var spotlightSelection: SpotlightSelectionStore
    @ObservedObject var librarySelection: LibrarySelectionStore
    let availability: () -> NativeMenuAvailability

    func body(content: Content) -> some View {
        let _ = spotlightSelection.state
        let _ = librarySelection.state
        content.focusedSceneValue(\.nxMenuAvailability, availability())
    }
}
