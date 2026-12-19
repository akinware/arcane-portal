import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// A Windows/PC game's head on Spotlight, in the same Selene layout as Arcane's own games: the logo,
/// one Play pill (GamePort picks the way, `HubPlayRoute`), Options and favorite, the stats line, and
/// one quiet line saying how the game will run. Everything else lives in Options.
struct UnifiedHubSpotlightInfo: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    @ObservedObject var gp = GamePortConsoleModel.shared

    let game: UnifiedHubGame
    var releaseYear: String? = nil
    var focused: Int? = nil
    var onPill: (Int) -> Void = { _ in }
    var onHoverPill: (Int) -> Void = { _ in }
    /// Collection's head: its logo layout and no pills (A plays, Y opens Options, as on its other games).
    var collection = false
    let onOpenCatalog: () -> Void

    @State private var logo: NSImage?
    @State private var shown = true
    @State private var restShown = true
    @State private var slid = true

    private var route: HubPlayRoute { gp.playRoute(for: game) }

    private var profile: Profile? {
        if case .profile(let profile, _) = game.kind { return profile }
        return nil
    }

    var body: some View {
        let route = route
        VStack(alignment: .leading, spacing: 0) {
            GameLogoArea(title: game.title, logo: logo, collection: collection)
                .offset(x: slid ? 0 : canvas.u(SpotlightGameInfoView.logoSlideDistance))
                .opacity(shown ? 1 : 0)
            VStack(alignment: .leading, spacing: 0) {
                if !collection {
                    GamePrimaryActions(primaryTitle: primaryTitle(route),
                                       isFavorite: gp.isFavorite(game),
                                       focused: focused,
                                       primaryEnabled: primaryEnabled,
                                       primaryWaveDots: isStarting,
                                       onAction: onPill, onHover: onHoverPill)
                        .padding(.leading, canvas.u(2)).padding(.top, canvas.u(18))
                }
                SeleneStatsRow(items: stats)
                    .padding(.leading, canvas.u(4)).padding(.top, canvas.u(26))
                howLine(route)
                    .padding(.leading, canvas.u(4)).padding(.top, canvas.u(18))
                activity
                    .padding(.leading, canvas.u(4)).padding(.top, canvas.u(10))
                SteamDownloadMiniStatus(origin: .spotlight)
            }
            .opacity(restShown ? 1 : 0)
        }
        .frame(width: canvas.u(900), alignment: .leading)
        .onAppear {
            reveal()
            announceActivity()
        }
        .onChange(of: activityAnnouncement) { _, _ in announceActivity() }
        .onDisappear { resetActivityAnnouncements() }
        .task(id: "\(game.id)|\(game.preferredLogoURL?.absoluteString ?? "")") { await loadLogo() }
    }

    // MARK: - Play pill

    /// Mac Steam was asked to start this game and GamePort is watching for it.
    private var macSteamStart: MacSteamStart? {
        guard let start = gp.macSteamStart, start.appID == game.steamAppID else { return nil }
        return start
    }

    private var isStarting: Bool {
        if let start = macSteamStart { return !start.running }
        guard let id = profile?.id, gp.launchState.profileID == id else { return false }
        return gp.launchState.isLaunching
    }

    private var isRunning: Bool {
        if macSteamStart?.running == true { return true }
        guard let id = profile?.id, case .running(let running, _, _) = gp.launchState else { return false }
        return running == id
    }

    private var isClosing: Bool {
        guard let id = profile?.id, case .closing(let closing) = gp.launchState else { return false }
        return closing == id
    }

    private func primaryTitle(_ route: HubPlayRoute) -> String {
        if isStarting { return L10n.text("Starting") }
        if isRunning { return L10n.text("Running") }
        if isClosing { return L10n.text("Closing") }
        return route.title
    }

    private var primaryEnabled: Bool {
        gp.busy == nil && !isStarting && !isRunning && !isClosing
    }

    // MARK: - Stats and the route line

    private var stats: [SeleneStat] {
        var items = [
            SeleneStat.text(L10n.text("PLAYTIME"), LibraryPresentation.duration(TimeInterval(game.playtimeMinutes * 60))),
            SeleneStat.text(L10n.text("LAST PLAYED"), LibraryPresentation.relative(game.lastPlayed, now: Date())),
        ]
        if game.kind.isSteam {
            items.append(.platform(SteamPlatformLogo.platformName))
        } else {
            items.append(SeleneStat(label: L10n.text("PLATFORM"), value: .text(game.storeBadge)))
        }
        if let releaseYear { items.append(.text(L10n.text("RELEASED"), releaseYear)) }
        return items
    }

    /// "Windows version · runs with CrossOver · signed in through your Mac Steam", plus an anti-cheat warning.
    private func howLine(_ route: HubPlayRoute) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(6)) {
            Label {
                Text(route.how(engine: engineName, vac: gp.isVACBlockedForBridge(game)))
            } icon: {
                Image(systemName: route.isPlayable ? "checkmark.seal.fill" : "info.circle")
            }
            .seleneFont(15, .medium)
            .foregroundColor(SeleneTheme.ink75)
            if let ac = game.antiCheat, ac.risk != .caution {
                Label { Text(ac.summary) } icon: { Image(systemName: "exclamationmark.shield.fill") }
                    .seleneFont(15, .medium)
                    .foregroundColor(SeleneTheme.untested)
                    .lineLimit(2)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: canvas.u(4))
    }

    private var engineName: String { gp.engineName(for: game) }

    private struct ActivityAnnouncement: Equatable {
        let key: String
        let message: String
        let priority: SeleneAnnouncer.Priority
    }

    private var activityAnnouncement: ActivityAnnouncement? {
        if let profile, gp.launchState.profileID == profile.id {
            return nil
        }
        if let start = macSteamStart {
            return ActivityAnnouncement(
                key: "spotlight.\(game.id).macSteam",
                message: start.running ? "Running · started by Mac Steam" : "Waiting for Mac Steam to start it",
                priority: .medium
            )
        }
        if let busy = gp.busy {
            return ActivityAnnouncement(
                key: "spotlight.busy",
                message: busy,
                priority: .medium
            )
        }
        if let gameError = gp.gameError(for: game) {
            return ActivityAnnouncement(
                key: "spotlight.error",
                message: "\(gameError.title). \(gameError.message)",
                priority: .high
            )
        }
        return nil
    }

    private func announceActivity() {
        guard let state = activityAnnouncement else { return }
        SeleneAnnouncer.shared.announce(state.message, priority: state.priority, key: state.key)
    }

    private func resetActivityAnnouncements() {
        SeleneAnnouncer.shared.reset(key: "spotlight.\(game.id).macSteam")
        SeleneAnnouncer.shared.reset(key: "spotlight.busy")
        SeleneAnnouncer.shared.reset(key: "spotlight.error")
    }

    /// Launch progress, a running job, or a scoped error for this game.
    @ViewBuilder
    private var activity: some View {
        if let profile, gp.launchState.profileID == profile.id {
            GameLaunchStatusPanel(profile: profile, recipe: recipeOfProfile)
        } else if let start = macSteamStart {
            HStack(spacing: canvas.u(10)) {
                if !start.running { ProgressView().controlSize(.small) }
                Text(start.running ? L10n.text("Running · started by Mac Steam") : L10n.text("Waiting for Mac Steam to start it"))
                    .seleneFont(15, .medium).foregroundColor(SeleneTheme.ink90)
            }
        } else if let busy = gp.busy {
            HStack(spacing: canvas.u(10)) {
                ProgressView().controlSize(.small)
                Text(busy).seleneFont(15, .medium).foregroundColor(SeleneTheme.ink90)
                if let last = gp.statusLog.last, !last.hasPrefix("✗") {
                    Text("· \(last)").seleneFont(14).foregroundColor(SeleneTheme.ink60).lineLimit(1)
                }
            }
        } else if let gameError = gp.gameError(for: game) {
            scopedErrorBanner(gameError)
        }
    }

    private func scopedErrorBanner(_ error: GamePortGameError) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            Label(error.title, systemImage: "exclamationmark.triangle.fill")
                .seleneFont(16, .semibold)
                .foregroundColor(SeleneTheme.untested)
            Text(error.message)
                .seleneFont(13)
                .foregroundColor(SeleneTheme.ink82)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: canvas.u(10)) {
                if let retry = error.retry {
                    spotlightErrorButton(error.retryTitle, icon: "arrow.clockwise", prominent: true) {
                        gp.clearGameError(for: game)
                        retry()
                    }
                }
                spotlightErrorButton(L10n.text("Dismiss"), icon: "xmark", prominent: false) {
                    gp.clearGameError(for: game)
                }
            }
        }
        .padding(canvas.u(16))
        .frame(maxWidth: canvas.u(620), alignment: .leading)
        .background(SeleneTheme.untested.opacity(0.14), in: RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .strokeBorder(SeleneTheme.untested.opacity(0.35))
        )
    }

    private func spotlightErrorButton(_ title: String, icon: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: canvas.u(6)) {
                Image(systemName: icon).seleneFont(12, .semibold)
                Text(title).seleneFont(13, .semibold)
            }
            .foregroundColor(prominent ? SeleneTheme.onFocus : SeleneTheme.ink)
            .padding(.horizontal, canvas.u(14))
            .padding(.vertical, canvas.u(7))
            .background(Capsule().fill(prominent ? SeleneTheme.focus : SeleneTheme.glassLight))
            .overlay(Capsule().strokeBorder(SeleneTheme.ink15))
        }
        .buttonStyle(.plain)
    }

    private var recipeOfProfile: Recipe? {
        if case .profile(_, let recipe) = game.kind { return recipe }
        return nil
    }

    // MARK: - Art and motion

    private func loadLogo() async {
        logo = nil
        var url = game.preferredLogoURL.flatMap { $0.isFileURL ? $0 : nil }
        if url == nil, let appID = game.steamAppID.flatMap({ UInt32(exactly: $0) }) {
            url = await SteamMetadataService.shared.image(appID: appID, slot: .logo, remote: game.remoteLogoURL)
        }
        guard !Task.isCancelled, let url else { return }
        let image = await GameArtLoader.decodeLogo(at: url)
        guard !Task.isCancelled, let image else { return }
        withAnimation(.easeOut(duration: 0.3)) { logo = image }
    }

    /// The same arrival as Arcane's own games: the logo fades and slides in, the rest follows it.
    private func reveal() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { shown = false; restShown = false; slid = reduceMotion }
        DispatchQueue.main.async {
            withAnimation(SpotlightGameInfoView.logoFade) { shown = true }
            withAnimation(SpotlightGameInfoView.restMotion) { restShown = true }
            if !reduceMotion { withAnimation(SpotlightGameInfoView.logoSlide) { slid = true } }
        }
    }
}

extension HubPlayRoute {
    /// The route starts the game (rather than installing or setting it up).
    var isPlayable: Bool {
        switch self {
        case .macSteam, .macSteamWindows, .bridge, .windowsSteam, .profile, .battleNet, .crossOverBottle, .highball, .gamePortWine,
             .storefront, .obelisk, .siliconium:
            return true
        default:
            return false
        }
    }
}

/// Glossy tile artwork for every `UnifiedHubGame`: square on Spotlight's row, portrait on Collection's.
/// The player's pick comes first, then instant local Steam `librarycache` images, then Steam CDN / store art.
/// A Steam game without a library cover falls back to its store header, then to its name.
struct UnifiedHubTileArtwork: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    let game: UnifiedHubGame
    let width: CGFloat
    let height: CGFloat
    /// Collection's covers carry no status badge (its info column says it).
    var showsBadge = true
    /// Square tiles (Spotlight's row, Find a game) show an icon, as Arcane's own games do: the player's icon
    /// pick, else LaunchBox's square for the game. The cover stays until one is found, and when none is.
    private var wantsIcon = false
    @State private var icon: NSImage?
    @State private var iconFor = ""
    @State private var localTile: NSImage?
    @State private var localTileFor = ""
    /// A pick redraws the tile.
    @ObservedObject private var picks = SteamPersonalizations.shared.artwork

    init(game: UnifiedHubGame, side: CGFloat) {
        self.game = game; width = side; height = side; wantsIcon = true
    }

    init(game: UnifiedHubGame, width: CGFloat, height: CGFloat, showsBadge: Bool = true) {
        self.game = game; self.width = width; self.height = height; self.showsBadge = showsBadge
    }

    private var side: CGFloat { min(width, height) }

    private var isSquareTile: Bool { wantsIcon || width == height }
    private var tileSizeClass: String { isSquareTile ? "square" : "cover" }
    private var tileDecodeMaxPixelSize: Int { isSquareTile ? 512 : 900 }

    private var iconKey: String { "hubicon|\(game.artworkKey)|\(picks.revision)" }

    private func localTileKey(for url: URL) -> String {
        "hubtile|\(game.artworkKey)|\(tileSizeClass)|\(url.path)|\(picks.revision)"
    }

    private var shownIcon: NSImage? {
        guard wantsIcon else { return nil }
        if iconFor == iconKey, let icon { return icon }
        return TileArtMemo.shared.object(forKey: iconKey as NSString)
    }

    private func shownLocalTile(for url: URL) -> NSImage? {
        let key = localTileKey(for: url)
        if localTileFor == key, let localTile { return localTile }
        return TileArtMemo.shared.object(forKey: key as NSString)
    }

    var body: some View {
        let tileURL = game.preferredTileURL
        let localTileURL = (tileURL?.isFileURL == true) ? tileURL : nil
        let localKey = localTileURL.map(localTileKey(for:)) ?? ""
        let iconImage = shownIcon
        let localTaskKey = (iconImage == nil && localTileURL != nil) ? localKey : ""
        ZStack(alignment: .bottomLeading) {
            if let icon = iconImage {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
            } else if let url = localTileURL {
                if let img = shownLocalTile(for: url) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: height)
                } else {
                    placeholderFace
                }
            } else if let url = tileURL, !url.isFileURL {
                let fallback = (game.steamHeaderURL != url) ? game.steamHeaderURL : nil
                BoundedRemoteImage(
                    url: url,
                    fallbackURL: fallback,
                    maxPixelSize: tileDecodeMaxPixelSize,
                    client: RemoteMediaURL.isSteamCDN(url) ? .steamCDN : .shared,
                    fallbackClient: .steamCDN
                ) {
                    placeholderFace
                }
                .frame(width: width, height: height)
            } else {
                placeholderFace
            }

            if showsBadge {
                // Subtle bottom gradient + small status dot/badge so ready vs not-installed is clear at a glance
                LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .center, endPoint: .bottom)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)

                let platformLabel = game.supportsMacOS ? "Mac" : (game.storeBadge == "Steam" ? game.runnerBadge : game.storeBadge)
                let badgeFontSize = max(9, side * 0.068)
                let badgeIconSize = max(8, side * 0.062)
                SeleneStatusIndicator(
                    symbol: game.isReady ? "checkmark.circle.fill" : "arrow.down.circle",
                    label: platformLabel,
                    stateText: game.isReady ? L10n.text("Ready") : L10n.text("Not installed"),
                    tone: game.isReady ? .success : .muted,
                    labelColor: .white.opacity(0.92),
                    labelWeight: .semibold,
                    explicitFontSize: badgeFontSize,
                    explicitIconSize: badgeIconSize,
                    explicitSpacing: 4,
                    showsStateTextWhenDifferentiating: false,
                    accessibilityMode: .combinedLabel
                )
                .padding(.horizontal, max(6, side * 0.05))
                .padding(.vertical, max(3, side * 0.025))
                .background(.black.opacity(0.55), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            differentiateWithoutColor
                                ? (game.isReady ? SeleneTheme.success.opacity(0.9) : Color.white.opacity(0.65))
                                : Color.clear,
                            lineWidth: differentiateWithoutColor ? 1.25 : 0
                        )
                )
                .padding(max(6, side * 0.05))
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .task(id: wantsIcon ? iconKey : "") { await loadIcon() }
        .task(id: localTaskKey) { await loadLocalTile(for: localTileURL, key: localKey) }
        .id(picks.revision)
    }

    private func loadLocalTile(for url: URL?, key: String) async {
        guard let url, !key.isEmpty else {
            localTile = nil
            localTileFor = ""
            return
        }
        if let cached = TileArtMemo.shared.object(forKey: key as NSString) {
            localTile = cached
            localTileFor = key
            return
        }
        let decoded = await GameArtLoader.decode(at: url, maxPixelSize: tileDecodeMaxPixelSize)
        guard !Task.isCancelled else { return }
        if let decoded {
            TileArtMemo.store(decoded, for: key as NSString)
            localTile = decoded
            localTileFor = key
        } else {
            TileArtMemo.shared.removeObject(forKey: key as NSString)
            localTile = nil
            localTileFor = key
        }
    }

    private func loadIcon() async {
        guard wantsIcon else { return }
        let key = iconKey
        guard TileArtMemo.shared.object(forKey: key as NSString) == nil else { return }
        let url: URL?
        if let picked = game.pickedArtwork(.icon) { url = picked }
        else { url = await AppViewModel.automaticIconArtwork.automaticSteamIcon(titleID: game.artworkKey, names: [game.title]) }
        guard !Task.isCancelled, let url,
              let decoded = await GameArtLoader.decode(at: url, maxPixelSize: 512), !Task.isCancelled else { return }
        TileArtMemo.store(decoded, for: key as NSString)
        icon = decoded
        iconFor = key
    }

    private var placeholderFace: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.18, blue: 0.28), Color(red: 0.08, green: 0.10, blue: 0.16)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(game.title)
                .font(.system(size: max(12, side * 0.095), weight: .bold))
                .foregroundColor(.white.opacity(0.88))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(max(10, side * 0.08))
        }
        .frame(width: width, height: height)
    }
}
