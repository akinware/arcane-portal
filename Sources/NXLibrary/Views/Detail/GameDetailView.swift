import SwiftUI
import AppKit
import NXLibraryCore
import ArcanePorting

/// The latest render's model. The key monitor and the input handlers run
/// outside `body`, so they read it from here instead of recomputing it per key.
final class DetailsModelCache {
    var model: GameDetailView.Model?
}

/// The Details page (spec §5.4, Selene GameDetails + DetailsStage). The top
/// block sits on the stage; Down glides the page up into the bands, which
/// are Screenshots (720), Details, Mods (for a game
/// with a title ID) and More like this, one band pitch (230) apart. A band below the one in focus peeks in, blurred, until
/// it is focused. Input lives in GameDetailView+Input.swift.
struct GameDetailView: View {
    @ObservedObject var viewModel: AppViewModel
    /// The Setup (`SetupModel`): Rebuild follows the Metal gate.
    @ObservedObject var setup: SetupModel
    /// The Nintendo store's data (`StoreMetadataModel`): descriptions, screenshots and names shown here.
    @ObservedObject var store: StoreMetadataModel
    @ObservedObject var router: AppRouter
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var playSessions: PlaySessionStore
    @ObservedObject var runningGames: RunningGameMonitor
    @ObservedObject var artwork: ArtworkStore
    let game: PortedGame

    @Environment(\.seleneCanvas) var canvas
    @Environment(\.seleneReduceMotion) var reduceMotion

    @StateObject var art = SeleneHeroArt()
    /// Art the player picks redraws the hero and logo (their task keys carry its revision).
    @ObservedObject var picks = ArtworkPicks.shared
    @State var focus = DetailsFocus()
    /// The open screenshot viewer (the game's titleID, its urls and the paging state).
    @State var viewer: ViewerContext?
    /// "Read more" is open: the description scrolls, and the wheel scrolls it rather than the bands.
    @State var expanded = false
    /// Wikipedia's introduction when the store text is in another language (`WikipediaAbout`).
    @State var wikipediaAbout: WikipediaAbout?
    @State var wheel = DetailsWheel()
    @State var cache = DetailsModelCache()
    /// "Cheats on" under the title, read from the app's files where they can change (`reloadCheats`), never per draw.
    @State var cheatsOn = false
    /// The latest `reloadCheats()`: a newer one cancels it, so a slower answer for the previous game never lands.
    @State var cheatsReload: Task<Void, Never>?
    /// The Mods band: the game's mods (read when the page appears and when Game options or the app comes back),
    /// GameBanana's, and their panels. Shared with Spotlight's page.
    @StateObject var modsHost = ModsBandHost()
    /// Fallback backdrop icon loaded asynchronously off `@MainActor`.
    @State var fallbackIcon: NSImage?
    @State var fallbackIconKey: String?

    struct ViewerContext: Equatable {
        var titleID: String
        var urls: [URL]
        var state: ScreenshotViewerState
    }

    // MARK: - Model

    /// Everything one render needs, computed once per body.
    struct Model {
        let presentation: GameDetailPresentation
        let facts: [DetailsFact]
        let links: [DetailsLink]
        let screenshots: [URL]
        let screenshotsKnown: Bool
        let more: [PortedGame]
        let mods: [LocalMod]?
        let bands: DetailsFocus.Bands
        /// The Metal gate refuses new builds (a known report that does not pass, without the override).
        let buildBlocked: Bool
        /// Play, or Build when it can run; otherwise the pill looks dim.
        let primaryEnabled: Bool
    }

    /// The last render's model (falls back to a fresh one before the first render).
    var currentModel: Model { cache.model ?? model }

    var model: Model {
        let p = presentation
        let urls = Array((metadata?.screenshotURLs ?? []).prefix(SpotlightScreenshotStrip.maxCount))
        let more = moreGames
        let blocked = toolchainBlocked
        let links = DetailsLink.links(app: game.url, store: p.storeURL, hltb: p.hltbURL, viewModel: viewModel)
        let facts = DetailsFacts.switchGame(game, metadata: metadata, folderName: DetailsLink.folderName(of: game.url))
        return Model(presentation: p, facts: facts, links: links, screenshots: urls,
                     screenshotsKnown: screenshotsKnown,
                     more: more,
                     mods: modsHost.localMods,
                     bands: DetailsFocus.Bands(screenshots: urls.count, mods: modsHost.tiles.count,
                                               actions: links.count, more: more.count),
                     buildBlocked: blocked,
                     primaryEnabled: p.canPlay || (p.canRebuild && !blocked))
    }

    var metadata: NintendoStoreMetadata? { store.storeMetadata[game.id] }

    /// Blocked only once the compatibility report is known and does not pass;
    /// before it loads the build is not dimmed (the build path still explains a refusal).
    var toolchainBlocked: Bool {
        setup.compatibilityReport != nil && !setup.canPassToolchainGate
    }

    var presentation: GameDetailPresentation {
        let library = viewModel.libraryGames
        let playtimes = Dictionary(library.map { ($0.id, playSessions.totalDuration(for: $0.id)) },
                                   uniquingKeysWith: { first, _ in first })
        return GameDetailPresentation(
            game: game,
            metadata: metadata,
            totalPlaytime: playSessions.totalDuration(for: game.id),
            lastPlayed: playSessions.lastPlayed(for: game.id),
            sessions: playSessions.sessions,
            libraryGames: library,
            playtimeByGame: playtimes
        )
    }

    /// Other games from the library, most alike first (`MoreLikeThis`); nothing without metadata.
    var moreGames: [PortedGame] {
        let ids = MoreLikeThis.pick(for: game, in: viewModel.libraryGames,
                                    metadata: { store.storeMetadata[$0] }, limit: 6)
        let byID = Dictionary(viewModel.libraryGames.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// "No screenshots" only once the answer is final: not before the first request
    /// starts, nor while a stale empty cache entry is being refetched.
    var screenshotsKnown: Bool {
        if store.storeMetadataLoading.contains(game.id) || store.screenshotLookups.contains(game.id) { return false }
        guard let titleId = game.titleId, !titleId.isEmpty else { return true }
        return metadata != nil || store.storeMetadataErrors[game.id] != nil
    }

    private var fallbackIconTaskKey: String {
        "\(game.id)|\(game.url.path)|\(game.workspacePath ?? "")|\(picks.revision)|\(GameIconProvider.generation(for: game))"
    }

    private var resolvedFallbackIcon: NSImage? {
        GameIconProvider.cachedIcon(for: game) ?? (fallbackIconKey == fallbackIconTaskKey ? fallbackIcon : nil)
    }

    // MARK: - Body

    var body: some View {
        let model = self.model
        cache.model = model
        return ZStack(alignment: .topLeading) {
            DetailsBackground(image: art.image, imageKey: art.key,
                              fallback: resolvedFallbackIcon,
                              shade: settings.settings.backgroundShade)
            SeleneBottomScrim()
            stage(model)
                .frame(width: canvas.stageSize.width, height: canvas.stageSize.height, alignment: .topLeading)
                .clipped()
                .offset(x: canvas.stageOrigin.x, y: canvas.stageOrigin.y)
                .frame(width: canvas.size.width, height: canvas.size.height, alignment: .topLeading)
                .mask { pageMask }
                .contentShape(Path(CGRect(x: 0, y: 0, width: canvas.size.width,
                                          height: max(0, canvas.size.height - canvas.u(SeleneBottomScrim.contentClearance)))))
            // Anchor to the window, like Settings and Home, rather than the centred 16:9 stage.
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                SeleneHintsBar(left: [HintItem(.b, L10n.text("Back"), action: { router.back() })],
                               right: [HintItem(.y, L10n.text("Options")), HintItem(.a, L10n.text("Select"))],
                               bottom: SeleneBottomScrim.hintsBottom, leftInset: 18)
            }
            .seleneOverlaidHints(router.overlayHasHints(viewModel))
        }
        .overlay(viewerOverlay)
        .overlay(ModsBandOverlay(host: modsHost, find: modsHost.find, game: game))
        .animation(.easeOut(duration: 0.2), value: viewer != nil)
        .frame(width: canvas.size.width, height: canvas.size.height, alignment: .topLeading)
        .clipped()
        .onAppear(perform: appear)
        .onAppear { focus.setPillLimit(viewModel.portingPills(game).count) }
        .onChange(of: viewModel.portingPills(game).count) { focus.setPillLimit($1) }
        .onDisappear {
            modsHost.stop()
            router.isScreenshotViewerOpen = false
        }
        .onLocalKeyDown(isEnabled: { canHandleDetailInput }, perform: handleDetailKeyDown)
        .onLocalScrollWheel(isEnabled: { canHandleDetailInput }, perform: handleWheel)
        .onChange(of: viewer != nil) { router.isScreenshotViewerOpen = $1 }
        .onChange(of: model.bands) { settleFocus(model.bands) }
        // Game options (its Mods or Cheats panel) closing, or Arcane coming back from Finder, re-reads mods and cheats.
        .onChange(of: !viewModel.isGameOptionsOpen) { _, closed in if closed { reloadMods(); reloadCheats() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadMods()
            reloadCheats()
        }
        .onChange(of: game) {
            reloadMods()
            reloadCheats()
            startGameBanana()
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxDetailGamepadAction)) { note in
            guard viewModel.alertMessage == nil, viewModel.settingsNotice == nil else { return }
            if let action = note.object as? GamepadAction { handle(action) }
        }
        .task(id: art.heroTaskKey(game, metadata: metadata)) {
            await art.loadHero(game: game, current: { game.id }, metadata: metadata, artwork: artwork, personalizations: viewModel.personalizations)
        }
        .task(id: art.logoTaskKey(game, metadata: metadata)) {
            await art.loadLogo(game: game, metadata: metadata, artwork: artwork, personalizations: viewModel.personalizations)
        }
        .task(id: fallbackIconTaskKey) {
            let taskKey = fallbackIconTaskKey
            let expectedGeneration = GameIconProvider.generation(for: game)
            let loaded = await GameIconProvider.loadIcon(for: game)
            guard !Task.isCancelled,
                  GameIconProvider.generation(for: game) == expectedGeneration,
                  let loaded else { return }
            fallbackIcon = loaded
            fallbackIconKey = taskKey
        }
    }

    // MARK: - Stage

    private func stage(_ model: Model) -> some View {
        page(model)
            // Art arriving during the glide rides it with the rest (`GlideGroup`).
            .modifier(GlideGroup())
            .offset(y: canvas.u(pageShift))
            // The glide is movement: reduce motion makes it instant.
            .animation(reduceMotion ? nil : SeleneTheme.cubicOut(0.32), value: pageShift)
    }

    private var pageMask: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: canvas.u(16))
            Color.clear.frame(height: canvas.u(SeleneBottomScrim.contentClearance))
        }
    }

    /// Selene's band pitch (230), and 100 more for the tall last band so its covers clear the hints. The Mods band,
    /// when there is one, sits between Details and More like this and pushes More like this one pitch down,
    /// plus one tile row for each row of its grid after the first; focused, it rises by those rows too, so its last
    /// row rests where a one-row band would.
    var pageShift: CGFloat {
        let mods = modsBandShift
        // These fixed band positions were laid out for a 16-unit footer inset. Move a focused band up
        // by the same amount as the hints, retaining its gap above them and the spacing between bands.
        let footerLift = max(0, SeleneBottomScrim.hintsBottom - 16)
        switch focus.zone {
        case DetailsFocus.screenshotsZone: return -footerLift
        case DetailsFocus.actionsZone: return -230 - footerLift
        case DetailsFocus.modsZone: return -460 - modsGridExtra - footerLift
        case DetailsFocus.moreZone: return -560 - mods - footerLift
        default: return 0
        }
    }

    var modsBandShift: CGFloat { currentModel.mods == nil ? 0 : 230 + modsGridExtra }

    var modsGridExtra: CGFloat {
        currentModel.mods == nil ? 0 : DetailsModsBand.extraHeight(tileCount: modsHost.tiles.count)
    }

    private func aboutLookup(_ model: Model) -> WikipediaAboutLookup? {
        WikipediaAboutLookup(presentation: model.presentation, query: CriticRatingQuery(game: game, name: metadata?.name))
    }

    private func page(_ model: Model) -> some View {
        ZStack(alignment: .topLeading) {
            DetailsTopBlock(game: game, logo: art.logo(for: game),
                            presentation: model.presentation,
                            isRunning: runningGames.isRunning(game),
                            cheatsOn: cheatsOn,
                            focusedPill: focus.zone == DetailsFocus.topZone ? focus.pill : nil,
                            primaryEnabled: model.primaryEnabled,
                            expanded: $expanded,
                            wikipedia: wikipediaAbout?.matching(aboutLookup(model)),
                            onPrimary: { pressPill(0) },
                            onSecondary: { pressPill(1) },
                            onFavorite: { pressPill(2) },
                            onHoverPill: { hoverPill($0) },
                            pillSet: viewModel.portingPills(game),
                            portingProgress: viewModel.portingProgressStore,
                            isBuilding: viewModel.isBuilding,
                            lastPortingFinishSeconds: viewModel.porting.lastPortingFinishSeconds,
                            onPill: { pressPill($0) },
                            onOpenLog: { viewModel.revealLog(for: game) })
                .offset(x: canvas.u(110), y: canvas.u(96))
                .task(id: aboutLookup(model)) {
                    guard let lookup = aboutLookup(model), let found = await lookup.load() else { return }
                    wikipediaAbout = WikipediaAbout(lookup: lookup, description: found)
                }

            band(zone: DetailsFocus.screenshotsZone) {
                DetailsScreenshotsBand(
                    titleID: viewModel.personalizationKey(for: game),
                    urls: model.screenshots,
                    source: metadata?.screenshotSource,
                    known: model.screenshotsKnown,
                    focusedIndex: focus.zone == DetailsFocus.screenshotsZone ? focus.shot : nil,
                    artwork: artwork,
                    onFocus: { focusPointer(zone: DetailsFocus.screenshotsZone, index: $0, bands: model.bands) },
                    onOpen: { index in
                        focusPointer(zone: DetailsFocus.screenshotsZone, index: index, bands: model.bands)
                        openViewer(at: index)
                    })
            }
            .offset(x: canvas.u(110), y: canvas.u(740))

            if let mods = model.mods {
                band(zone: DetailsFocus.modsZone) {
                    DetailsModsBand(
                        mods: mods,
                        records: modsHost.records,
                        gameBanana: modsHost.gameBanana,
                        focusedIndex: focus.zone == DetailsFocus.modsZone ? focus.mod : nil,
                        onFocus: { focusPointer(zone: DetailsFocus.modsZone, index: $0, bands: model.bands) },
                        onOpen: { index in
                            focusPointer(zone: DetailsFocus.modsZone, index: index, bands: model.bands)
                            activateModsTile(index)
                        })
                }
                .offset(x: canvas.u(110), y: canvas.u(1200))
            }

            band(zone: DetailsFocus.actionsZone) {
                HStack(alignment: .top, spacing: 0) {
                    DetailsPanel(
                        facts: model.facts,
                        links: model.links,
                        focusedLink: focus.zone == DetailsFocus.actionsZone ? focus.action : nil,
                        onHoverLink: { hoverRow($0) },
                        onPressLink: { pressRow($0) },
                        width: DetailsPanel.wideWidth,
                        ratingQuery: CriticRatingQuery(game: game, name: metadata?.name))
                    Spacer(minLength: 0)
                }
                .frame(width: canvas.u(1700), alignment: .topLeading)
            }
            .offset(x: canvas.u(110), y: canvas.u(970))

            if !model.more.isEmpty {
                band(zone: DetailsFocus.moreZone) {
                    DetailsMoreBand(
                        games: model.more.map(CatalogGame.init(nxnative:)),
                        focusedIndex: focus.zone == DetailsFocus.moreZone ? focus.more : nil,
                        artwork: artwork,
                        boxArt: viewModel.boxArt,
                        boxArtIndexVersion: viewModel.boxArtIndexVersion,
                        officialName: { store.storeMetadata[$0.id]?.name },
                        onFocus: { focusPointer(zone: DetailsFocus.moreZone, index: $0, bands: model.bands) },
                        onOpen: { index in
                            focusPointer(zone: DetailsFocus.moreZone, index: index, bands: model.bands)
                            selectOnSpotlight(model.more[index])
                        })
                }
                .offset(x: canvas.u(110), y: canvas.u(1200 + modsBandShift))
            }
        }
    }

    /// A band's look (Selene's DetailsStage.Blur): the band in focus, and the
    /// first band while the top block has focus, are sharp; every band below
    /// that one peeks, blurred and faded. Bands above keep full opacity.
    private func band<Content: View>(zone: Int, @ViewBuilder _ content: () -> Content) -> some View {
        let shown = max(focus.zone, DetailsFocus.screenshotsZone)
        let below = zone > shown
        return content()
            .blur(radius: below ? canvas.u(12) : 0)
            .opacity(below ? 0.55 : 1)
            .animation(SeleneTheme.cubicOut(0.32), value: shown)
    }

    // MARK: - Viewer

    @ViewBuilder
    private var viewerOverlay: some View {
        if let viewer {
            ScreenshotViewer(titleID: viewer.titleID, urls: viewer.urls, state: viewer.state,
                             artwork: artwork,
                             onPrevious: { handleViewer(.navigateLeft) },
                             onNext: { handleViewer(.navigateRight) },
                             onClose: closeViewer)
                .transition(.opacity)
        }
    }

    // MARK: - Lifecycle

    private func appear() {
        router.isSearchPresented = false
        store.loadStoreMetadata(for: game)
        reloadMods()
        reloadCheats()
        startGameBanana()
        focus = DetailsFocus()
        settleFocus(model.bands)
    }

    func settleFocus(_ bands: DetailsFocus.Bands) {
        var next = focus
        next.settle(in: bands)
        if next != focus { focus = next }
    }
}

/// Wheel steps for the bands: one step per 0.4 s of scrolling, so a flick moves a band, not three.
struct DetailsWheel: Equatable {
    private var accumulated: CGFloat = 0
    private var lastEvent: TimeInterval = 0
    private var lastStep: TimeInterval = 0

    /// Scroll down (content up) is Down. A gap of 0.25 s starts a new gesture.
    /// `threshold` is how far a gesture must travel: small for line-based mouse wheels, large for trackpads.
    mutating func feed(_ delta: CGFloat, at time: TimeInterval, threshold: CGFloat) -> GamepadAction? {
        if time - lastEvent > 0.25 { accumulated = 0 }
        lastEvent = time
        accumulated += delta
        guard abs(accumulated) >= threshold, time - lastStep >= 0.4 else { return nil }
        accumulated = 0
        lastStep = time
        return delta < 0 ? .navigateDown : .navigateUp
    }
}
