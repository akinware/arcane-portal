import SwiftUI
import AppKit
import NXLibraryCore
import ArcanePorting

/// Collection (spec §5.3, Selene Main.xaml SeleneLibrary, `library.png`): the
/// whole library as one row of portrait covers over the selected game's art.
/// It shares Spotlight's frame (`SeleneHomeChrome`): the top bar, the 80 margin
/// and the hints sit where Spotlight has them. On the stage: top bar 0–100, the
/// logo / stats / genres at x 80 from y 110, the cover band 576–976 (400 high).
/// The art and the row reach the window edges.
struct CollectionView: View {
    @ObservedObject var viewModel: AppViewModel
    /// Collection selection and shared library filter (`LibrarySelectionStore`), isolated from `AppViewModel`.
    @ObservedObject var librarySelection: LibrarySelectionStore
    /// The Nintendo store's data (`StoreMetadataModel`): descriptions, screenshots and names shown here.
    @ObservedObject var store: StoreMetadataModel
    @ObservedObject var router: AppRouter
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var playSessions: PlaySessionStore
    @ObservedObject var artwork: ArtworkStore

    @Environment(\.seleneCanvas) var canvas

    @StateObject var art = SeleneHeroArt()
    /// Art the player picks redraws the hero and logo (their task keys carry its revision).
    @ObservedObject var picks = ArtworkPicks.shared
    /// Steam Play phases drive the A hint.
    @ObservedObject var steamPlayer = SteamPlayCoordinator.shared
    /// GamePort's Windows games, after the library's own (as on Spotlight).
    var hub = GamePortConsoleModel.shared
    /// A pick redraws a Windows game's backdrop.
    @ObservedObject var steamPicks = SteamPersonalizations.shared.artwork
    @State var filterMenu: LibraryFilterMenuState?
    @State var emptyActionFocus: EmptyLibraryAction = .initial

    init(viewModel: AppViewModel, router: AppRouter, settings: AppSettingsStore,
                playSessions: PlaySessionStore, artwork: ArtworkStore) {
        self.viewModel = viewModel
        self.librarySelection = viewModel.librarySelectionStore
        self.store = viewModel.store
        self.router = router
        self.settings = settings
        self.playSessions = playSessions
        self.artwork = artwork
    }

    // MARK: - Model

    /// The filter, platform filter and sort order are shared with Spotlight.
    var filter: LibraryFilter { librarySelection.state.query.filter }
    var platform: LibraryPlatformFilter { librarySelection.state.query.platform }
    var sort: LibrarySortOrder { librarySelection.state.query.sort }

    var games: [CatalogGame] {
        viewModel.filteredCatalogGames(query: librarySelection.state.query, playSessions: playSessions)
    }

    /// The Windows games this tab shows, besides Steam games the library already has.
    var hubGames: [UnifiedHubGame] {
        guard platform == .all || platform == .windows else { return [] }
        return viewModel.filteredHubGames(hub: hub, filter: filter,
                                   uninstalledSteam: settings.settings.showsUninstalledSteamGames)
    }

    /// Merges catalog and Windows games into a single unified order according to `LibraryQuery`.
    func orderedEntries(games: [CatalogGame], hubGames: [UnifiedHubGame]) -> [CollectionCoverRow.Entry] {
        let catalogByID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let hubByID = Dictionary(hubGames.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sortEntries: [LibrarySortEntry] = games.map { game in
            LibrarySortEntry(
                id: game.id,
                name: game.name,
                platform: game.integration == .steam ? .macSteam : .switch,
                lastPlayed: playSessions.lastPlayed(for: game.id),
                playtimeSeconds: playSessions.totalDuration(for: game.id)
            )
        } + hubGames.map { game in
            let sessionLast = playSessions.lastPlayed(for: game.id)
            let lastPlayed: Date?
            switch (game.lastPlayed, sessionLast) {
            case let (a?, b?): lastPlayed = max(a, b)
            case let (a?, nil): lastPlayed = a
            case let (nil, b?): lastPlayed = b
            case (nil, nil): lastPlayed = nil
            }
            let playtime = max(TimeInterval(game.playtimeMinutes * 60), playSessions.totalDuration(for: game.id))
            return LibrarySortEntry(
                id: game.id,
                name: game.title,
                platform: .windows,
                lastPlayed: lastPlayed,
                playtimeSeconds: playtime
            )
        }
        return librarySelection.state.query.orderUnified(sortEntries).compactMap { entry in
            if let game = catalogByID[entry.id] { return .catalog(game) }
            if let hubGame = hubByID[entry.id] { return .hub(hubGame) }
            return nil
        }
    }

    /// Every cover's ID, in unified row order.
    func rowIDs(games: [CatalogGame], hubGames: [UnifiedHubGame]) -> [UUID] {
        orderedEntries(games: games, hubGames: hubGames).map(\.id)
    }

    var rowIDs: [UUID] { rowIDs(games: games, hubGames: hubGames) }

    var hasAnyGame: Bool {
        !viewModel.visibleCatalogGames.isEmpty || !hub.visibleHubGames(besidesSteamAppIDs: []).isEmpty
    }

    var isEmptyLibrary: Bool { !hasAnyGame && !viewModel.isScanningLibrary }

    var selectedHubGame: UnifiedHubGame? {
        guard let id = viewModel.librarySelection.selectedGameID else { return nil }
        return hubGames.first { $0.id == id }
    }

    func selectedGame(in games: [CatalogGame]) -> PortedGame? {
        guard let id = viewModel.librarySelection.selectedGameID else { return nil }
        return games.first { $0.id == id }?.nxnativeGame
    }

    var selectedGame: PortedGame? { selectedGame(in: games) }
    var selectedCatalogGame: CatalogGame? { games.first { $0.id == viewModel.librarySelection.selectedGameID } }

    // MARK: - Body

    // The body is split in steps: one chain of every modifier is more than the type checker can solve in time.
    var body: some View {
        let games = self.games
        let hubGames = self.hubGames
        let entries = orderedEntries(games: games, hubGames: hubGames)
        let game = selectedGame(in: games)
        artTasks(game, on: events(on: libraryChanges(on: lifecycle(on: chrome(entries: entries, game: game)))))
    }

    private func chrome(entries: [CollectionCoverRow.Entry], game: PortedGame?) -> some View {
        SeleneHomeChrome(
            leftHints: leftHints,
            rightHints: contextHints(game),
            hintsHidden: router.overlayHasHints(viewModel),
            backdrop: { backdrop },
            stage: { stage(entries: entries, game: game) })
    }

    private var leftHints: [HintItem] {
        guard filterMenu == nil else { return [] }
        return HintItem.homeGlobals(
            other: "Spotlight",
            onOther: { if settings.settings.viewButtonSwitches { router.showLibrary() } },
            onMenu: { router.isMenuPresented = true }
        )
    }

    private var backdrop: some View {
        SeleneArtBackground(image: art.image, imageKey: art.key,
                            shade: settings.settings.backgroundShade,
                            showsArt: !settings.settings.keepWallpaperOnGames)
    }

    private func lifecycle(on content: some View) -> some View {
        content
            .onAppear(perform: appear)
            // A launch on Collection: Spotlight's entrance belongs to the first home only (`SpotlightView+Entrance`).
            .onAppear { viewModel.homeSeen = true }
            .onDisappear { filterMenu = nil }
            .onLocalKeyDown(isEnabled: { canHandleCollectionInput }, perform: handleCollectionKeyDown)
    }

    private func libraryChanges(on content: some View) -> some View {
        content
            .onChange(of: viewModel.catalogGames) {
                store.preloadCachedStoreMetadata()
                reconcile()
            }
            .onChange(of: viewModel.catalogSourceConfigurations) { reconcile() }
            .onChange(of: filter) { reconcile() }
            .onChange(of: platform) { reconcile() }
            .onChange(of: sort) { reconcile() }
            .onChange(of: hub.unifiedGames.count) { reconcile() }
            .onChange(of: hub.hubHidden) { reconcile() }
            .onChange(of: viewModel.librarySelection.selectedGameID) { selectionChanged() }
            .onChange(of: playSessions.sessions.count) { reconcile() }
            .onChange(of: viewModel.isScanningLibrary) { reconcile() }
    }

    private func events(on content: some View) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .nxCollectionGamepadAction)) { note in
                guard viewModel.alertMessage == nil, viewModel.settingsNotice == nil else { return }
                if let action = note.object as? GamepadAction { handle(action) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .nxFindGameSelect)) { note in
                guard let id = note.object as? UUID else { return }
                // Find a game lands on Collection; a tab or platform filter without the game gives way to All.
                if !rowIDs.contains(id) {
                    setFilter(.all)
                    setPlatform(.all)
                }
                select(id)
            }
    }

    private func artTasks(_ game: PortedGame?, on content: some View) -> some View {
        content
            .task(id: art.heroTaskKey(game, metadata: game.flatMap { store.storeMetadata[$0.id] })) { await loadHero(game) }
            .task(id: art.steamHeroTaskKey(selectedCatalogGame)) {
                await art.loadSteamHero(game: selectedCatalogGame, current: { selectedCatalogGame?.id }, artwork: artwork)
            }
            .task(id: art.logoTaskKey(game, metadata: game.flatMap { store.storeMetadata[$0.id] })) { await loadLogo(game) }
            .task(id: art.hubHeroTaskKey(selectedHubGame)) {
                await art.loadHubHero(game: selectedHubGame, current: { selectedHubGame?.id })
            }
    }

    private func stage(entries: [CollectionCoverRow.Entry], game: PortedGame?) -> some View {
        ZStack(alignment: .topLeading) {
            SpotlightTopBar(filter: filter, platform: platform, sort: sort,
                            showClock: settings.settings.showClock,
                            onSelect: { setFilter($0) },
                            onPlatform: { setPlatform($0) },
                            onSort: { setSort($0) })

            selectedInfo(for: game)

            coverBand(entries: entries)

            filterMenuOverlay
        }
    }

    @ViewBuilder
    private func selectedInfo(for game: PortedGame?) -> some View {
        if let game {
            CollectionInfoView(game: game, logo: art.logo(for: game),
                               presentation: LibraryPresentation(
                                   game: game, metadata: store.storeMetadata[game.id],
                                   totalPlaytime: playSessions.totalDuration(for: game.id),
                                   lastPlayed: playSessions.lastPlayed(for: game.id)))
                .id(game.id)
                // Spotlight's left margin; the logo starts just under the top bar.
                .frame(width: canvas.u(1100), alignment: .topLeading)
                .offset(x: canvas.u(80), y: canvas.u(110))
        } else if let record = selectedCatalogGame, record.integration == .steam {
            CatalogSteamInfo(game: record, totalPlaytime: playSessions.totalDuration(for: record.id),
                             lastPlayed: playSessions.lastPlayed(for: record.id), collection: true)
                .id(record.id)
                .frame(width: canvas.u(1100), alignment: .topLeading)
                .offset(x: canvas.u(80), y: canvas.u(110))
        } else if let hubGame = selectedHubGame {
            UnifiedHubSpotlightInfo(game: hubGame, collection: true, onOpenCatalog: { router.openWindowsGames() })
                .id(hubGame.id)
                .frame(width: canvas.u(1100), alignment: .topLeading)
                .offset(x: canvas.u(80), y: canvas.u(110))
        }
    }

    @ViewBuilder
    private func coverBand(entries: [CollectionCoverRow.Entry]) -> some View {
        if entries.isEmpty {
            emptyState
                .frame(width: canvas.stageSize.width, height: canvas.u(980), alignment: .center)
        } else {
            CollectionCoverRow(
                entries: entries,
                selectedID: librarySelection.state.selectedGameID,
                artwork: artwork,
                boxArt: viewModel.boxArt,
                boxArtIndexVersion: viewModel.boxArtIndexVersion,
                officialName: { store.storeMetadata[$0.id]?.name },
                needsMetadata: { store.loadStoreMetadata(for: $0) },
                portingGameID: viewModel.portingGameID,
                portingProgress: viewModel.portingProgressStore,
                onSelect: { select($0) },
                onActivate: { id in select(id); activate(id) })
                .offset(y: canvas.u(576))
        }
    }

    @ViewBuilder
    private var filterMenuOverlay: some View {
        if let menu = filterMenu {
            LibraryFilterSortOverlay(
                platform: platform,
                sort: sort,
                focusedRow: menu.focusedRow,
                onFocus: { filterMenu?.focusedRow = $0 },
                onPlatform: { setPlatform($0) },
                onSort: { setSort($0) },
                onClose: { filterMenu = nil; SoundEffectService.shared.play(.focus) }
            )
            .transition(.opacity)
            .zIndex(5)
        }
    }

    // MARK: - Empty state

    var hasActiveLibraryFilter: Bool { filter != .all || platform != .all }

    func clearLibraryFilters() {
        guard hasActiveLibraryFilter else { return }
        var state = viewModel.librarySelection
        state.query.filter = .all
        state.query.platform = .all
        viewModel.librarySelection = state
        if settings.settings.libraryPlatformFilter != .all { settings.settings.libraryPlatformFilter = .all }
        reconcile()
        SoundEffectService.shared.play(.tabSwitch)
    }

    /// No games at all: the Add game / Import prompt. A filter with no games: Spotlight's per-filter guidance and recovery action.
    @ViewBuilder
    private var emptyState: some View {
        if viewModel.isScanningLibrary {
            VStack(spacing: canvas.u(14)) {
                ProgressView()
                    .controlSize(.large)
                    .tint(SeleneTheme.ink)
                Text(L10n.text("Scanning game apps…"))
                    .seleneFont(34)
                    .foregroundColor(SeleneTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.text("Looking for existing game apps…"))
                    .seleneFont(19)
                    .foregroundColor(SeleneTheme.ink60)
            }
            .shadow(color: .black.opacity(0.45), radius: canvas.u(6))
        } else if hasAnyGame {
            let guidance = SpotlightRowView.emptyGuidance(for: filter, platform: platform)
            VStack(spacing: canvas.u(14)) {
                Text(guidance.title)
                    .seleneFont(34)
                    .foregroundColor(SeleneTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(guidance.hint)
                    .seleneFont(19)
                    .foregroundColor(SeleneTheme.ink60)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: canvas.u(640))
                if hasActiveLibraryFilter {
                    SelenePillButton(title: L10n.text("Show all games"), minWidth: 0, focused: true) {
                        clearLibraryFilters()
                    }
                    .padding(.top, canvas.u(18))
                }
            }
            .shadow(color: .black.opacity(0.45), radius: canvas.u(6))
        } else {
            VStack(spacing: canvas.u(14)) {
                Text(L10n.text("Add your first game")).seleneFont(34).foregroundColor(SeleneTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.text("Choose game files or find your existing apps."))
                    .seleneFont(19).foregroundColor(SeleneTheme.ink60)
                HStack(spacing: canvas.u(14)) {
                    SelenePillButton(title: L10n.text("Add game"), focused: emptyActionFocus == .addGame) {
                        activateEmptyAction(.addGame)
                    }
                    .onHover { if $0 { moveEmptyAction(to: .addGame) } }
                    SelenePillButton(title: L10n.text("Import existing builds"), minWidth: 0, focused: emptyActionFocus == .importBuilds) {
                        activateEmptyAction(.importBuilds)
                    }
                    .onHover { if $0 { moveEmptyAction(to: .importBuilds) } }
                    SelenePillButton(title: L10n.text("Windows games"), minWidth: 0, focused: emptyActionFocus == .windowsGames) {
                        activateEmptyAction(.windowsGames)
                    }
                    .onHover { if $0 { moveEmptyAction(to: .windowsGames) } }
                }
                .padding(.top, canvas.u(18))
            }
            .shadow(color: .black.opacity(0.45), radius: canvas.u(6))
        }
    }

    // MARK: - Hints

    private func contextHints(_ game: PortedGame?) -> [HintItem] {
        if filterMenu != nil {
            return [HintItem(nil, L10n.text("◂ ▸  Change")), HintItem(.b, L10n.text("Back"))]
        }
        let filterHint = HintItem(.rs, L10n.text("Filter & Sort"))
        if let hubGame = selectedHubGame {
            let play = hub.playRoute(for: hubGame)
            return [HintItem(.a, play.isPlayable ? L10n.text("Play") : play.title),
                    HintItem(.x, L10n.text("Details")),
                    HintItem(.y, L10n.text("Game options")),
                    filterHint]
        }
        if let steam = selectedCatalogGame, steam.integration == .steam {
            return SteamPlayCoordinator.shared.hint(for: steam)
                + [HintItem(.x, L10n.text("Details")),
                   HintItem(.y, L10n.text("Game options")),
                   filterHint]
        }
        guard let game else {
            if viewModel.isScanningLibrary {
                return [HintItem(nil, L10n.text("Scanning game apps…"))]
            }
            if hasAnyGame {
                return hasActiveLibraryFilter
                    ? [HintItem(.a, L10n.text("Show all games")), filterHint]
                    : [filterHint]
            }
            return [HintItem(.a, emptyActionHintTitle)]
        }
        if game.isPlayableLocally {
            return [HintItem(.a, L10n.text("Play")), HintItem(.x, L10n.text("Details")), HintItem(.y, L10n.text("Game options")), filterHint]
        }
        return [HintItem(.a, L10n.text("Details")), HintItem(.y, L10n.text("Game options")), filterHint]
    }

    // MARK: - Selection

    func appear() {
        emptyActionFocus = .initial
        router.isSearchPresented = false
        store.preloadCachedStoreMetadata()
        // The starting tab, platform filter and sort order are applied once per session, on the first visit to either screen.
        if !viewModel.spotlight.startingTabApplied {
            viewModel.spotlight.startingTabApplied = true
            viewModel.librarySelection.query.filter = LibraryFilter(startingTab: settings.settings.startingTab)
            viewModel.librarySelection.query.platform = settings.settings.libraryPlatformFilter
            viewModel.librarySelection.query.sort = settings.settings.librarySortOrder
        }
        reconcile()
        selectionChanged()
    }

    /// Keeps the selection inside the filtered list, in the same frame as any change to it.
    func reconcile() {
        var state = viewModel.librarySelection
        state.reconcileIDs(rowIDs, preferred: settings.settings.restoreLastGame ? settings.lastSelectedGameID : nil)
        if state != viewModel.librarySelection { viewModel.librarySelection = state }
    }

    func setFilter(_ next: LibraryFilter) {
        guard next != filter else { return }
        viewModel.librarySelection.query.filter = next
        reconcile()
        SoundEffectService.shared.play(.tabSwitch)
    }

    func setPlatform(_ next: LibraryPlatformFilter) {
        guard next != platform else { return }
        viewModel.librarySelection.query.platform = next
        if settings.settings.libraryPlatformFilter != next {
            settings.settings.libraryPlatformFilter = next
        }
        reconcile()
        SoundEffectService.shared.play(.tabSwitch)
    }

    func setSort(_ next: LibrarySortOrder) {
        guard next != sort else { return }
        viewModel.librarySelection.query.sort = next
        if settings.settings.librarySortOrder != next {
            settings.settings.librarySortOrder = next
        }
        reconcile()
        SoundEffectService.shared.play(.tabSwitch)
    }

    func select(_ id: UUID) {
        if viewModel.librarySelection.selectedGameID != id { viewModel.librarySelection.selectedGameID = id }
    }

    private func selectionChanged() {
        let game = selectedGame
        if let id = game?.id ?? selectedCatalogGame?.id ?? selectedHubGame?.id { settings.rememberLastSelectedGame(id) }
        if let game { store.loadStoreMetadata(for: game) }
    }

    // MARK: - Art

    private func loadHero(_ game: PortedGame?) async {
        // On a Steam game the nxnative art stays until the Steam hero replaces it, so the change is one crossfade.
        await art.loadHero(game: game, current: { selectedGame?.id },
                           metadata: game.flatMap { store.storeMetadata[$0.id] }, artwork: artwork, personalizations: viewModel.personalizations,
                           keepsWithoutGame: selectedCatalogGame?.integration == .steam || selectedHubGame != nil)
    }

    private func loadLogo(_ game: PortedGame?) async {
        await art.loadLogo(game: game, metadata: game.flatMap { store.storeMetadata[$0.id] },
                           artwork: artwork, personalizations: viewModel.personalizations)
    }
}

/// The selected game's logo, stats and genres, left aligned like Spotlight's
/// info: a 250 high logo area (logo up to 700 × 240, Spotlight's size, bottom
/// left; else the name at 56), stats 28 below, Spotlight's genre chips 20 below.
/// The column arrives together on each game change: hold 0.12 s, fade in to
/// 0.42 s while sliding from x −24 (0.3 s cubic out).
struct CollectionInfoView: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    let game: PortedGame
    let logo: NSImage?
    let presentation: LibraryPresentation

    @State private var shown = true
    @State private var slid = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            logoArea
            if let reason = GameResourceState.unavailableReason(for: game) {
                Text(reason.title)
                    .seleneFont(19, .semibold)
                    .foregroundColor(SeleneTheme.ink75)
                    .padding(.top, canvas.u(20))
                Text(reason.detail)
                    .seleneFont(15)
                    .foregroundColor(SeleneTheme.ink60)
                    .padding(.top, canvas.u(6))
            } else if !game.isPlayableLocally, game.status != .building, game.portingFailure == nil {
                Text(L10n.text("Not built yet"))
                    .seleneFont(17)
                    .foregroundColor(SeleneTheme.ink75)
                    .padding(.top, canvas.u(20))
            }
            SeleneStatsRow(presentation: presentation)
                .padding(.top, canvas.u(28))
            if !presentation.genres.isEmpty {
                SpotlightGenreChips(genres: presentation.genres)
                    .padding(.top, canvas.u(20))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .opacity(shown ? 1 : 0)
        .offset(x: slid ? 0 : canvas.u(Self.slideDistance))
        .onAppear { reveal() }
    }

    private var logoArea: some View {
        GameLogoArea(title: game.name, logo: logo, collection: true)
    }

    /// The whole column's fade and slide after a change. A Steam game's column uses the same.
    /// Quicker than Spotlight's head (a grid is browsed fast) but with its curve, easing out like `logoFade`.
    static let fade = Animation.easeOut(duration: 0.3).delay(0.12)
    static let slide = SeleneTheme.cubicOut(0.3).delay(0.12)
    static let slideDistance: CGFloat = -24

    /// The fade always runs; the slide is movement and drops under reduce motion.
    private func reveal() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            shown = false
            slid = reduceMotion
        }
        DispatchQueue.main.async {
            withAnimation(Self.fade) { shown = true }
            if !reduceMotion {
                withAnimation(Self.slide) { slid = true }
            }
        }
    }
}
