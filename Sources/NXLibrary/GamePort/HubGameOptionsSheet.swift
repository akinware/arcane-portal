import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Full-screen Selene glass overlay for Windows/PC game options, modeled on `GameOptionsView` and `SteamOptionsView`.
/// Input: Up/Down move focus across interactive rows, Left/Right cycle pickers or toggle switches, A activates,
/// B/Esc/X/Menu closes. Mouse clicks activate directly; clicking the dimmed scrim closes.
struct HubGameOptionsSheet: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var gp = GamePortConsoleModel.shared
    let game: UnifiedHubGame
    let onOpenCatalog: () -> Void
    let onClose: () -> Void

    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    @State private var focusedRowID: String?
    @State private var keyMonitor: Any?

    private enum RowID {
        static let useGamePort = "use-gameport"
        static let engine = "engine"
        static let graphics = "graphics"
        static let metalFX = "metalfx"
        static let performanceCores = "pcores"
        static let x87 = "x87"
        static let metalHUD = "metal-hud"
        static let snapshot = "snapshot"
        static let lab = "lab"
        static let updateGame = "update-game"
        static let stop = "stop"
        static let chooseProgram = "choose-program"
        static let runInstaller = "run-installer"
        static let stopAll = "stop-all"
        static let showInFinder = "show-in-finder"
        static let hideFromLibrary = "hide-from-library"
        static let changeArtwork = "change-artwork"
        static let advancedSettings = "advanced-settings"
        static func otherRoute(_ index: Int) -> String { "other-route-\(index)" }
    }

    private var profile: Profile? {
        if case .profile(let profile, _) = game.kind { return gp.profiles.first { $0.id == profile.id } ?? profile }
        return nil
    }

    private var recipe: Recipe? {
        switch game.kind {
        case .profile(_, let recipe), .ownedSteam(_, let recipe): return recipe
        case .crossOverBottle, .highball, .storefront: return nil
        }
    }

    /// What the game uses now, or what it will use once set up.
    private var setup: GameSetup? {
        if let profile { return try? gp.gameport.setup(for: profile.id) }
        guard let recipe, let engineID = gp.preferredWindowsEngineID(),
              let engine = try? gp.gameport.engines.engine(engineID) else { return nil }
        let preview = Profile(id: "preview", title: game.title, recipeID: recipe.id, engineID: engineID)
        return GameSetup.describe(WineRunner(paths: gp.gameport.paths, engine: engine, profile: preview, recipe: recipe))
    }

    private var route: HubPlayRoute { gp.playRoute(for: game) }
    private var others: [HubPlayRoute] { gp.otherRoutes(for: game) }
    private var clean: Bool { Self.runsOutsideGamePort(route) }
    private var hasDownloadedSteamExe: Bool {
        guard let appID = game.steamAppID else { return false }
        return gp.gameport.steamDepot.downloadedExecutable(appID: appID, preferredName: game.filesTitle) != nil
    }

    private var focusableRowIDs: [String] {
        var ids: [String] = []
        for idx in others.indices { ids.append(RowID.otherRoute(idx)) }
        if gp.hasOwnRunner(game) { ids.append(RowID.useGamePort) }
        if profile != nil {
            if gp.installedEngines.count > 1 { ids.append(RowID.engine) }
            ids.append(RowID.graphics)
            ids.append(RowID.metalFX)
            ids.append(RowID.performanceCores)
            ids.append(RowID.x87)
            ids.append(RowID.metalHUD)
            ids.append(RowID.snapshot)
            if recipe?.steamAppID != nil { ids.append(RowID.lab) }
            if hasDownloadedSteamExe { ids.append(RowID.updateGame) }
            ids.append(RowID.stop)
            if recipe == nil {
                ids.append(RowID.chooseProgram)
                ids.append(RowID.runInstaller)
            }
        }
        if !clean { ids.append(RowID.stopAll) }
        if gp.installPlace(for: game) != nil { ids.append(RowID.showInFinder) }
        ids.append(RowID.hideFromLibrary)
        ids.append(RowID.changeArtwork)
        if !clean { ids.append(RowID.advancedSettings) }
        return ids
    }

    private var currentFocusedID: String? {
        let ids = focusableRowIDs
        if let id = focusedRowID, ids.contains(id) { return id }
        return ids.first
    }

    private var focusedIsAdjustable: Bool {
        guard let id = currentFocusedID else { return false }
        return [RowID.useGamePort, RowID.engine, RowID.graphics, RowID.metalFX, RowID.performanceCores, RowID.x87, RowID.metalHUD].contains(id)
    }

    var body: some View {
        let currentRoute = route
        let otherRoutes = others
        let isClean = Self.runsOutsideGamePort(currentRoute)
        let focused = currentFocusedID

        return ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }

            VStack(spacing: 0) {
                column(route: currentRoute, others: otherRoutes, clean: isClean, focused: focused)
                SeleneHintsBar(
                    left: [HintItem(.b, L10n.text("Back")) { close() }],
                    right: [HintItem(.a, focusedIsAdjustable ? L10n.text("Change") : L10n.text("Select"))],
                    bottom: SeleneBottomScrim.hintsBottom,
                    leftInset: 18
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .disabled(gp.busy != nil)
        .onAppear {
            if focusedRowID == nil { focusedRowID = focusableRowIDs.first }
            installKeyMonitor()
        }
        .onDisappear(perform: removeKeyMonitor)
        .onReceive(NotificationCenter.default.publisher(for: .nxGameOptionsGamepadAction)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    private func column(route: HubPlayRoute, others: [HubPlayRoute], clean: Bool, focused: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: canvas.u(12)) {
                Text(L10n.text("GAME OPTIONS"))
                    .seleneFont(15, .semibold)
                    .foregroundColor(SeleneTheme.ink60)
                Text("· \(game.storeBadge)")
                    .seleneFont(15, .medium)
                    .foregroundColor(SeleneTheme.ink60)
            }
            .padding(.leading, canvas.u(8))

            Text(game.title)
                .seleneFont(40)
                .foregroundColor(SeleneTheme.ink)
                .lineLimit(1)
                .padding(.leading, canvas.u(6))
                .padding(.bottom, canvas.u(14))

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: canvas.u(10)) {
                        playSection(route, others: others, focused: focused)
                        if !clean { historySection }
                        usesSection(route, clean: clean, focused: focused)
                        if let profile { settingsSection(profile, focused: focused) }
                        actionsSection(clean: clean, focused: focused)
                    }
                    .padding(.top, canvas.u(6))
                    .padding(.bottom, canvas.u(28))
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: canvas.u(680))
                .onChange(of: focusedRowID) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .frame(width: canvas.u(1040), alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, canvas.u(90))
        .padding(.bottom, canvas.u(110))
        .contentShape(Rectangle())
    }

    // MARK: - Play

    @ViewBuilder
    private func playSection(_ route: HubPlayRoute, others: [HubPlayRoute], focused: String?) -> some View {
        sectionHeading(L10n.text("Play"), first: true)
        glassInfoCard {
            infoLine(
                icon: "play.circle.fill",
                title: route.title == "Play" ? L10n.text("Play runs it like this") : L10n.text("Play does this"),
                detail: route.how(engine: engineName, vac: vac)
            )
        }
        if !others.isEmpty {
            sectionSubheading(L10n.text("Other ways to play"))
            ForEach(Array(others.enumerated()), id: \.offset) { index, other in
                let rowID = RowID.otherRoute(index)
                SeleneOptionRow(
                    icon: other.isPlayable ? .play : .settings,
                    title: other.otherWayTitle,
                    about: other.how(engine: engineName, vac: vac),
                    focused: focused == rowID,
                    enabled: gp.busy == nil
                ) {
                    SeleneValueChip(text: other.isPlayable ? L10n.text("Play") : L10n.text("Go"))
                }
                .id(rowID)
                .contentShape(Rectangle())
                .onTapGesture {
                    focusedRowID = rowID
                    performRow(rowID)
                }
            }
        }
    }

    // MARK: - How it ran

    private var sessions: [PlayRecord] { profile.map { gp.playSessions($0.id) } ?? [] }

    private var playsWindowsSteam: Bool {
        if case .windowsSteam = gp.playRoute(for: game) { return true }
        return false
    }

    private var fixes: [AutoFix] { profile.map { gp.gameport.autoFixes.fixes($0.id) } ?? [] }

    private var communityAdvice: CommunityAdvice? {
        game.steamAppID.flatMap { gp.gameport.communityAdvice(steamAppID: $0) }
    }

    private var verdicts: [CommunityVerdict] {
        game.steamAppID.flatMap { gp.communityVerdicts[$0] } ?? []
    }

    @ViewBuilder
    private var historySection: some View {
        let sessions = sessions
        let verdicts = verdicts
        sectionHeading(L10n.text("How it ran"))
        glassInfoCard {
            VStack(alignment: .leading, spacing: canvas.u(10)) {
                if sessions.prefersWindowsSteamOverBridge {
                    infoLine(
                        icon: "arrow.triangle.branch",
                        title: playsWindowsSteam ? L10n.text("Play uses Windows Steam for now") : L10n.text("Windows Steam worked better"),
                        detail: playsWindowsSteam
                            ? L10n.text("The Steam Bridge did not work the last time it was tried, and Windows Steam did. The Bridge is still under Other ways to play.")
                            : L10n.text("The Steam Bridge did not work the last time it was tried, and Windows Steam did. To play that way, pick Windows Steam under Other ways to play.")
                    )
                }
                if sessions.isEmpty {
                    Text(L10n.text("Not played with GamePort on this Mac yet."))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink60)
                } else {
                    Text(L10n.text("On this Mac"))
                        .seleneFont(15, .semibold)
                        .foregroundColor(SeleneTheme.ink82)
                    ForEach(Array(sessions.prefix(4).enumerated()), id: \.offset) { _, session in
                        infoLine(icon: icon(session.outcome), title: session.summary(), detail: setupText(session))
                    }
                }
                ForEach(Array(fixes.prefix(3).enumerated()), id: \.offset) { _, fix in
                    infoLine(
                        icon: fix.state == .undone ? "arrow.uturn.backward.circle" : "wand.and.stars",
                        title: fix.state == .trying ? L10n.text("Trying an automatic fix") : L10n.text("Automatic fix"),
                        detail: fix.summary
                    )
                }
                if let advice = communityAdvice, advice.prefersWindowsSteam {
                    infoLine(
                        icon: "person.2.fill",
                        title: L10n.text("Other players: Windows Steam works better"),
                        detail: playsWindowsSteam
                            ? L10n.text("The Steam Bridge fails for most players with this game, while Windows Steam works, so Play uses Windows Steam.")
                            : L10n.text("The Steam Bridge fails for most players with this game, while Windows Steam works. To play that way, pick Windows Steam under Other ways to play.")
                    )
                }
                if !verdicts.isEmpty {
                    Text(L10n.text("Other players"))
                        .seleneFont(15, .semibold)
                        .foregroundColor(SeleneTheme.ink82)
                        .padding(.top, canvas.u(4))
                    ForEach(verdicts.prefix(3)) { verdict in
                        Label(verdict.summary, systemImage: verdict.works > 0 ? "person.2.fill" : "person.2")
                            .seleneFont(15)
                            .foregroundColor(SeleneTheme.ink82)
                    }
                }
                Text(gp.telemetryEnabled
                     ? L10n.text("Each session is also shared anonymously (the game, its setup, the Mac model and FPS; never your name, account or files), so every player gets better defaults. You can turn this off in Setup.")
                     : L10n.text("Sharing is off: sessions stay on this Mac."))
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.ink60)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func icon(_ outcome: PlayRecord.Outcome) -> String {
        switch outcome {
        case .worked: return "checkmark.circle.fill"
        case .crashed: return "xmark.octagon.fill"
        case .didNotStart: return "exclamationmark.triangle.fill"
        case .closedEarly: return "stop.circle"
        }
    }

    private func setupText(_ session: PlayRecord) -> String {
        let engine = gp.installedEngines.first { $0.id == session.engineID }.map { GameSetup.shortName($0.manifest.displayName) }
            ?? session.engineID
        var parts = [GameSetup.rendererName(session.renderer), engine]
        if session.vulkanDriver != .moltenvk { parts.append(session.vulkanDriver.displayName) }
        if !session.problems.isEmpty { parts.append(session.problems.map(problemText).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    private func problemText(_ code: String) -> String {
        switch code {
        case "wine_exception": return L10n.text("Windows error in the game")
        case "vulkan_error", "vulkan_query_unsupported": return L10n.text("graphics error")
        case "game_exited": return L10n.text("the game quit on its own")
        case "steam_not_started", "steam_gpu_crash": return L10n.text("Steam did not start")
        default: return L10n.text("error in the log")
        }
    }

    // MARK: - What this game uses

    /// Mac Steam (NotProton), CrossOver or the Mac version runs the game with its own settings: GamePort's
    /// sessions, recipe and Wine settings do not apply, so Options shows only what does.
    static func runsOutsideGamePort(_ route: HubPlayRoute) -> Bool {
        switch route {
        case .macSteam, .macSteamWindows, .crossOverBottle, .highball: return true
        default: return false
        }
    }

    @ViewBuilder
    private func usesSection(_ route: HubPlayRoute, clean: Bool, focused: String?) -> some View {
        sectionHeading(L10n.text("What this game uses"))

        if gp.hasOwnRunner(game) {
            let onGamePort = !clean
            SeleneOptionRow(
                icon: .tune,
                title: L10n.text("Use GamePort's settings"),
                about: onGamePort
                    ? L10n.format("Play runs it with GamePort's Wine and the settings below, not %@.", [ownRunnerName])
                    : L10n.format("Off: %@ runs it with its own settings. Turn on to run it with GamePort's Wine settings instead.", [ownRunnerName]),
                focused: focused == RowID.useGamePort,
                enabled: gp.busy == nil
            ) {
                SeleneSwitch(isOn: Binding(get: { onGamePort }, set: { gp.setRunner($0 ? .gamePort : .own, game) }))
                    .allowsHitTesting(false)
            }
            .id(RowID.useGamePort)
            .contentShape(Rectangle())
            .onTapGesture {
                focusedRowID = RowID.useGamePort
                performRow(RowID.useGamePort)
            }
        }

        glassInfoCard {
            VStack(alignment: .leading, spacing: canvas.u(10)) {
                if let steam = route.steamRoute {
                    setupRow(SetupLine("Steam", steam, why: steamWhy(route), origin: .gameport))
                }
                if !clean, let setup {
                    if profile == nil {
                        Text(L10n.text("Not set up yet. These are the settings it will start with."))
                            .seleneFont(14)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                    ForEach(setup.basics) { setupRow($0) }
                    if !setup.tweaks.isEmpty {
                        Text(L10n.text("Changed for this game"))
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.ink82)
                            .padding(.top, canvas.u(4))
                        ForEach(setup.tweaks) { setupRow($0) }
                    } else {
                        Text(L10n.text("Nothing else is changed for this game."))
                            .seleneFont(14)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                    if let source = setup.source {
                        infoLine(icon: statusIcon(setup.status), title: L10n.text("Where these settings come from"), detail: source)
                    }
                    if !setup.notes.isEmpty {
                        Text(L10n.text("Notes"))
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.ink82)
                            .padding(.top, canvas.u(4))
                        ForEach(setup.notes, id: \.self) { note in
                            Label(note, systemImage: "text.bubble")
                                .seleneFont(15)
                                .foregroundColor(SeleneTheme.ink82)
                        }
                    }
                    if !setup.knownIssues.isEmpty {
                        Text(L10n.text("Known problems"))
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.ink82)
                            .padding(.top, canvas.u(4))
                        ForEach(Array(setup.knownIssues.enumerated()), id: \.offset) { _, issue in
                            VStack(alignment: .leading, spacing: canvas.u(2)) {
                                Label(issue.symptom, systemImage: "exclamationmark.triangle")
                                    .seleneFont(15)
                                    .foregroundColor(SeleneTheme.untested)
                                if let fix = issue.fix {
                                    Text(L10n.format("Fix: %@", [fix])).seleneFont(14).foregroundColor(SeleneTheme.ink60)
                                } else if let cause = issue.cause {
                                    Text(L10n.format("Why: %@", [cause])).seleneFont(14).foregroundColor(SeleneTheme.ink60)
                                }
                            }
                        }
                    }
                } else if case .macSteam = route {
                    Text(L10n.text("The Mac version runs natively. GamePort does not change anything."))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink82)
                } else if case .macSteamWindows(_, let tool) = route {
                    Text(L10n.format("Mac Steam installed the Windows version and starts it with %@ (for example NotProton). GamePort does not change anything; if the game does not start, Play switches to the Steam Bridge on the same files.", [tool ?? L10n.text("the Steam Play tool you set up")]))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink82)
                } else if case .crossOverBottle(let item) = route {
                    Text(L10n.format("CrossOver runs this game from your bottle “%@” with the settings you chose in CrossOver.", [item.bottleName]))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink82)
                } else if case .highball(let item) = route {
                    Text(L10n.format("Highball runs this game in your environment “%@” with the engine, graphics mode and fixes set up there. Change them in Highball.", [item.environment]))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink82)
                } else {
                    Text(L10n.format("GamePort has no recipe for this game yet. It starts with safe defaults: %@ graphics and MSync.", [GameSetup.rendererName(.dxmt)]))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink82)
                }
            }
        }
    }

    private func steamWhy(_ route: HubPlayRoute) -> String {
        switch route {
        case .bridge:
            return L10n.text("The game talks to your Mac Steam app through GamePort's Steam Bridge: no Windows Steam, achievements and Workshop work, and it starts fast.")
        case .windowsSteam, .openWindowsSteam, .installWindowsSteam:
            return L10n.text("A Windows Steam runs inside this game's own Windows copy, as on a PC. Needed for VAC multiplayer.")
        case .macSteamWindows(_, let tool):
            return L10n.format("Mac Steam starts the Windows version itself, with %@.", [tool ?? L10n.text("the Steam Play tool you set up")])
        default:
            return L10n.text("Steam for Mac starts the Mac version.")
        }
    }

    private func setupRow(_ line: SetupLine) -> some View {
        HStack(alignment: .top, spacing: canvas.u(12)) {
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                HStack(spacing: canvas.u(6)) {
                    Text(line.label).seleneFont(15).foregroundColor(SeleneTheme.ink60)
                    Text(line.value).seleneFont(15, .semibold).foregroundColor(SeleneTheme.ink).textSelection(.enabled)
                }
                Text(line.why).seleneFont(14).foregroundColor(SeleneTheme.ink60).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: canvas.u(8))
            Text(originLabel(line.origin))
                .seleneFont(12, .semibold)
                .foregroundColor(originColor(line.origin))
                .padding(.horizontal, canvas.u(10))
                .padding(.vertical, canvas.u(3))
                .background(originColor(line.origin).opacity(0.18), in: Capsule())
                .help(originHelp(line.origin))
        }
    }

    private func originLabel(_ origin: SetupLine.Origin) -> String {
        switch origin {
        case .gameport: return L10n.text("GamePort")
        case .recipe: return L10n.text("Recipe")
        case .player: return L10n.text("You")
        case .community: return L10n.text("Players")
        case .autoFix: return L10n.text("Auto-fix")
        }
    }

    private func originColor(_ origin: SetupLine.Origin) -> Color {
        switch origin {
        case .gameport: return SeleneTheme.ink75
        case .recipe: return SeleneTheme.focus
        case .player: return SeleneTheme.success
        case .community: return SeleneTheme.glyph
        case .autoFix: return SeleneTheme.untested
        }
    }

    private func originHelp(_ origin: SetupLine.Origin) -> String {
        switch origin {
        case .gameport: return L10n.text("GamePort's default for every game.")
        case .recipe: return L10n.text("Set by this game's recipe.")
        case .player: return L10n.text("You changed this below.")
        case .community: return L10n.text("Other players' reports: enough Macs run the game well with this. Your own choice below always wins.")
        case .autoFix: return L10n.text("GamePort changed this by itself after a crash. It stays because the game worked afterwards; change it below any time.")
        }
    }

    private func statusIcon(_ status: Recipe.Status?) -> String {
        switch status {
        case .verified: return "checkmark.seal.fill"
        case .community: return "person.2.fill"
        case .blocked: return "xmark.octagon.fill"
        case .untested, nil: return "questionmark.circle"
        }
    }

    // MARK: - Settings

    @ViewBuilder
    private func settingsSection(_ profile: Profile, focused: String?) -> some View {
        sectionHeading(L10n.text("Change"))

        if gp.installedEngines.count > 1 {
            let currentEngineName = gp.installedEngines.first { $0.id == profile.engineID }.map { GameSetup.shortName($0.manifest.displayName) } ?? profile.engineID
            SeleneOptionRow(
                icon: .build,
                title: L10n.text("Engine"),
                about: L10n.text("Which Wine runs this game. A snapshot is taken first, so you can go back."),
                focused: focused == RowID.engine,
                enabled: gp.busy == nil
            ) {
                cycleTrailing(currentEngineName) { delta in
                    cycleEngine(profile: profile, by: delta)
                }
            }
            .id(RowID.engine)
            .contentShape(Rectangle())
            .onTapGesture {
                focusedRowID = RowID.engine
                performRow(RowID.engine)
            }
        }

        let currentRenderer = profile.renderer ?? recipe?.renderer ?? .dxmt
        SeleneOptionRow(
            icon: .monitor,
            title: L10n.text("Graphics"),
            about: nil,
            focused: focused == RowID.graphics,
            enabled: gp.busy == nil
        ) {
            cycleTrailing(GameSetup.rendererName(currentRenderer)) { delta in
                cycleRenderer(profile: profile, by: delta)
            }
        }
        .id(RowID.graphics)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedRowID = RowID.graphics
            performRow(RowID.graphics)
        }

        toggleRow(
            id: RowID.metalFX,
            icon: .tune,
            title: L10n.text("MetalFX upscaling"),
            about: nil,
            isOn: profile.metalFX ?? false,
            focused: focused == RowID.metalFX
        )
        toggleRow(
            id: RowID.performanceCores,
            icon: .rocket,
            title: L10n.text("Performance cores"),
            about: nil,
            isOn: profile.performanceCores ?? true,
            focused: focused == RowID.performanceCores
        )
        toggleRow(
            id: RowID.x87,
            icon: .tune,
            title: L10n.text("x87 acceleration"),
            about: nil,
            isOn: profile.x87Acceleration ?? false,
            focused: focused == RowID.x87
        )
        toggleRow(
            id: RowID.metalHUD,
            icon: .info,
            title: L10n.text("Metal HUD"),
            about: L10n.text("Shows Apple's frame rate and GPU overlay in the game."),
            isOn: profile.metalHUD,
            focused: focused == RowID.metalHUD
        )

        actionOptionRow(
            id: RowID.snapshot,
            icon: .save,
            title: L10n.text("Take Snapshot"),
            about: L10n.text("Saves this game's Windows copy so you can roll back after a change."),
            focused: focused == RowID.snapshot
        )

        if recipe?.steamAppID != nil {
            actionOptionRow(
                id: RowID.lab,
                icon: .timeline,
                title: L10n.text("Measure FPS (Lab)"),
                about: nil,
                focused: focused == RowID.lab
            )
        }

        if hasDownloadedSteamExe {
            actionOptionRow(
                id: RowID.updateGame,
                icon: .update,
                title: L10n.text("Update Game"),
                about: L10n.text("Brings GamePort's copy up to date. Only changed files are downloaded."),
                focused: focused == RowID.updateGame
            )
        }

        actionOptionRow(
            id: RowID.stop,
            icon: .close,
            title: L10n.text("Stop"),
            about: nil,
            focused: focused == RowID.stop
        )

        if recipe == nil {
            let currentProgram = profile.program.map { $0.file(prefix: gp.gameport.profiles.prefix(profile.id)).path }
                ?? L10n.text("None yet: choose the .exe that starts the game.")
            actionOptionRow(
                id: RowID.chooseProgram,
                icon: .folder,
                title: L10n.text("Choose Program…"),
                about: currentProgram,
                focused: focused == RowID.chooseProgram
            )
            actionOptionRow(
                id: RowID.runInstaller,
                icon: .download,
                title: L10n.text("Run Installer…"),
                about: L10n.text("Installs an update, a patch or DLC into this game's Windows environment."),
                focused: focused == RowID.runInstaller
            )
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private func actionsSection(clean: Bool, focused: String?) -> some View {
        sectionHeading(L10n.text("Actions"))

        if !clean {
            actionOptionRow(
                id: RowID.stopAll,
                icon: .power,
                title: L10n.text("Stop All Windows Apps"),
                about: L10n.text("Quits Windows Steam, games and any Wine processes left running, in every profile."),
                focused: focused == RowID.stopAll
            )
        }
        if gp.installPlace(for: game) != nil {
            actionOptionRow(
                id: RowID.showInFinder,
                icon: .folder,
                title: L10n.text("Show in Finder"),
                about: L10n.text("Shows the game's folder in Finder."),
                focused: focused == RowID.showInFinder
            )
        }
        actionOptionRow(
            id: RowID.hideFromLibrary,
            icon: .hidden,
            title: L10n.text("Hide from Library"),
            about: L10n.text("Takes the game out of Spotlight, Collection and search. Bring it back in Settings → Library → Games."),
            focused: focused == RowID.hideFromLibrary
        )
        actionOptionRow(
            id: RowID.changeArtwork,
            icon: .image,
            title: L10n.text("Change Artwork…"),
            about: L10n.text("Choose the cover, background and logo: Steam's own art, SteamGridDB, LaunchBox or a file."),
            focused: focused == RowID.changeArtwork
        )
        if !clean {
            actionOptionRow(
                id: RowID.advancedSettings,
                icon: .settings,
                title: focusRecipeID == nil ? L10n.text("Stores & Setup…") : L10n.text("Advanced Settings…"),
                about: nil,
                focused: focused == RowID.advancedSettings,
                opensSubmenu: true
            )
        }
    }

    // MARK: - Row helpers

    private func toggleRow(id: String, icon: MaterialIcon, title: String, about: String?, isOn: Bool, focused: Bool) -> some View {
        SeleneOptionRow(icon: icon, title: title, about: about, focused: focused, enabled: gp.busy == nil) {
            SeleneSwitch(isOn: .constant(isOn)).allowsHitTesting(false)
        }
        .id(id)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedRowID = id
            performRow(id)
        }
    }

    private func actionOptionRow(id: String, icon: MaterialIcon, title: String, about: String?, focused: Bool, opensSubmenu: Bool = false) -> some View {
        SeleneOptionRow(icon: icon, title: title, about: about, focused: focused, enabled: gp.busy == nil) {
            if opensSubmenu {
                MaterialIconView(.chevron, size: 24).foregroundColor(SeleneTheme.ink60)
            }
        }
        .id(id)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedRowID = id
            performRow(id)
        }
    }

    private func cycleTrailing(_ value: String, onStep: @escaping (Int) -> Void) -> some View {
        HStack(spacing: canvas.u(6)) {
            Button { onStep(-1) } label: {
                MaterialIconView(.chevronLeft, size: 20).foregroundColor(SeleneTheme.ink60)
            }.buttonStyle(.plain)
            SeleneValueChip(text: value)
            Button { onStep(1) } label: {
                MaterialIconView(.chevron, size: 20).foregroundColor(SeleneTheme.ink60)
            }.buttonStyle(.plain)
        }
    }

    private func sectionHeading(_ title: String, first: Bool = false) -> some View {
        let isSelene = ThemeStore.shared.palette.id == SelenePaletteCatalog.defaultID
        return Text(title)
            .seleneFont(17, .semibold)
            .foregroundColor(isSelene ? SeleneTheme.ink75 : SeleneTheme.glyph)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, canvas.u(26))
            .padding(.top, first ? canvas.u(4) : canvas.u(16))
    }

    private func sectionSubheading(_ title: String) -> some View {
        Text(title)
            .seleneFont(15, .semibold)
            .foregroundColor(SeleneTheme.ink75)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, canvas.u(26))
            .padding(.top, canvas.u(6))
    }

    private func glassInfoCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, canvas.u(26))
            .padding(.vertical, canvas.u(18))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
                    .fill(SeleneTheme.glass)
            )
    }

    private func infoLine(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: canvas.u(12)) {
            Image(systemName: icon)
                .seleneFont(16)
                .foregroundColor(SeleneTheme.ink75)
                .frame(width: canvas.u(20))
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(title).seleneFont(16, .medium).foregroundColor(SeleneTheme.ink)
                Text(detail).seleneFont(14).foregroundColor(SeleneTheme.ink60).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Execution

    private func performRow(_ id: String) {
        guard gp.busy == nil else {
            SoundEffectService.shared.play(.error)
            return
        }
        if id.hasPrefix("other-route-"), let idx = Int(id.dropFirst("other-route-".count)), others.indices.contains(idx) {
            let other = others[idx]
            SoundEffectService.shared.play(.click)
            onClose()
            if other == .storesSetup { onOpenCatalog() } else { gp.perform(other, for: game) }
            return
        }
        switch id {
        case RowID.useGamePort:
            SoundEffectService.shared.play(.click)
            gp.setRunner(clean ? .gamePort : .own, game)
        case RowID.engine:
            if let profile { cycleEngine(profile: profile, by: 1) }
        case RowID.graphics:
            if let profile { cycleRenderer(profile: profile, by: 1) }
        case RowID.metalFX:
            if let profile {
                SoundEffectService.shared.play(.click)
                let next = !(profile.metalFX ?? false)
                gp.updateProfile(profile.id) { $0.metalFX = next ? true : nil }
            }
        case RowID.performanceCores:
            if let profile {
                SoundEffectService.shared.play(.click)
                let next = !(profile.performanceCores ?? true)
                gp.updateProfile(profile.id) { $0.performanceCores = next ? nil : false }
            }
        case RowID.x87:
            if let profile {
                SoundEffectService.shared.play(.click)
                let next = !(profile.x87Acceleration ?? false)
                gp.updateProfile(profile.id) { $0.x87Acceleration = next ? true : nil }
            }
        case RowID.metalHUD:
            if let profile {
                SoundEffectService.shared.play(.click)
                gp.updateProfile(profile.id) { $0.metalHUD = !profile.metalHUD }
            }
        case RowID.snapshot:
            if let profile {
                SoundEffectService.shared.play(.click)
                gp.job(L10n.format("Snapshot %@", [game.title])) { k, _ in try k.profiles.createSnapshot(profile.id, name: nil).name }
            }
        case RowID.lab:
            if let profile {
                SoundEffectService.shared.play(.click)
                onClose()
                gp.job(L10n.text("Lab Benchmark")) { k, p in
                    let res = try await k.lab(profile.id, seconds: 45, progress: p)
                    return L10n.format("Lab finished: %@", [res.verdict.rawValue])
                }
            }
        case RowID.updateGame:
            if let appID = game.steamAppID {
                SoundEffectService.shared.play(.click)
                onClose()
                gp.startSteamDownload(appID: appID, title: game.title, origin: .spotlight,
                                      vacNote: gp.isVACBlockedForBridge(game), update: true)
            }
        case RowID.stop:
            if let profile {
                SoundEffectService.shared.play(.click)
                gp.job(L10n.text("Stopping")) { k, _ in try k.stop(profile.id); return L10n.text("Stopped") }
            }
        case RowID.chooseProgram:
            if let profile {
                SoundEffectService.shared.play(.click)
                gp.chooseProgram(for: profile)
            }
        case RowID.runInstaller:
            if let profile {
                SoundEffectService.shared.play(.click)
                gp.runInstaller(in: profile)
            }
        case RowID.stopAll:
            SoundEffectService.shared.play(.click)
            onClose()
            gp.stopAllWindowsApps()
        case RowID.showInFinder:
            if let place = gp.installPlace(for: game) {
                SoundEffectService.shared.play(.click)
                onClose()
                NSWorkspace.shared.activateFileViewerSelecting([place.folder])
            }
        case RowID.hideFromLibrary:
            SoundEffectService.shared.play(.click)
            onClose()
            gp.setHidden(true, game)
        case RowID.changeArtwork:
            SoundEffectService.shared.play(.click)
            onClose()
            DispatchQueue.main.async { NotificationCenter.default.post(name: .nxHubChangeArtwork, object: game) }
        case RowID.advancedSettings:
            SoundEffectService.shared.play(.click)
            onClose()
            gp.focusRecipeID = focusRecipeID
            onOpenCatalog()
        default:
            break
        }
    }

    private func cycleEngine(profile: Profile, by delta: Int) {
        let engines = gp.installedEngines
        guard engines.count > 1 else { return }
        let idx = engines.firstIndex { $0.id == profile.engineID } ?? 0
        let next = engines[(idx + delta + engines.count) % engines.count]
        guard next.id != profile.engineID else { return }
        SoundEffectService.shared.play(.click)
        gp.job(L10n.format("Switching %@ to another engine", [game.title])) { k, p in
            let moved = try k.switchEngine(profile.id, to: next.id, progress: p)
            return L10n.format("%@ now uses %@", [game.title, moved.engineID])
        }
    }

    private func cycleRenderer(profile: Profile, by delta: Int) {
        let all = Array(Renderer.allCases)
        let current = profile.renderer ?? recipe?.renderer ?? .dxmt
        let idx = all.firstIndex(of: current) ?? 0
        let next = all[(idx + delta + all.count) % all.count]
        SoundEffectService.shared.play(.click)
        gp.updateProfile(profile.id) { $0.renderer = next == recipe?.renderer ? nil : next }
    }

    private func horizontal(by delta: Int) {
        guard let id = currentFocusedID, gp.busy == nil else { return }
        switch id {
        case RowID.engine:
            if let profile { cycleEngine(profile: profile, by: delta) }
        case RowID.graphics:
            if let profile { cycleRenderer(profile: profile, by: delta) }
        case RowID.useGamePort:
            let targetOn = delta > 0
            if (!clean) != targetOn {
                SoundEffectService.shared.play(.click)
                gp.setRunner(targetOn ? .gamePort : .own, game)
            }
        case RowID.metalFX:
            if let profile, (profile.metalFX ?? false) != (delta > 0) {
                SoundEffectService.shared.play(.click)
                gp.updateProfile(profile.id) { $0.metalFX = delta > 0 ? true : nil }
            }
        case RowID.performanceCores:
            if let profile, (profile.performanceCores ?? true) != (delta > 0) {
                SoundEffectService.shared.play(.click)
                gp.updateProfile(profile.id) { $0.performanceCores = delta > 0 ? nil : false }
            }
        case RowID.x87:
            if let profile, (profile.x87Acceleration ?? false) != (delta > 0) {
                SoundEffectService.shared.play(.click)
                gp.updateProfile(profile.id) { $0.x87Acceleration = delta > 0 ? true : nil }
            }
        case RowID.metalHUD:
            if let profile, profile.metalHUD != (delta > 0) {
                SoundEffectService.shared.play(.click)
                gp.updateProfile(profile.id) { $0.metalHUD = delta > 0 }
            }
        default:
            break
        }
    }

    // MARK: - Input

    private func moveFocus(by delta: Int) {
        let ids = focusableRowIDs
        guard !ids.isEmpty else { return }
        let idx = currentFocusedID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let next = min(max(idx + delta, 0), ids.count - 1)
        if ids[next] != focusedRowID {
            focusedRowID = ids[next]
            SoundEffectService.shared.play(.focus)
        }
    }

    private func close() {
        SoundEffectService.shared.play(.back)
        onClose()
    }

    private func handleGamepad(_ action: GamepadAction) {
        switch action {
        case .navigateUp: moveFocus(by: -1)
        case .navigateDown: moveFocus(by: 1)
        case .navigateLeft: horizontal(by: -1)
        case .navigateRight: horizontal(by: 1)
        case .confirm: if let id = currentFocusedID { performRow(id) }
        case .cancel, .secondaryAction, .menu: close()
        default: break
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard viewModel.optionsGameID == game.id,
                  !viewModel.isUpdateOfferOpen,
                  !viewModel.isWelcomeOpen,
                  !NativeMenuCommands.shared.isTracking,
                  viewModel.alertMessage == nil, viewModel.settingsNotice == nil,
                  let window = event.window, !window.isSheet, window.attachedSheet == nil,
                  NSApp.modalWindow == nil, !(window.firstResponder is NSText) else { return event }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            switch event.keyCode {
            case 126: moveFocus(by: -1)
            case 125: moveFocus(by: 1)
            case 123: horizontal(by: -1)
            case 124: horizontal(by: 1)
            case 36, 76, 49: if let id = currentFocusedID { performRow(id) }
            case 53: close()
            default: return event
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private var focusRecipeID: String? {
        switch game.kind {
        case .profile(let profile, let recipe): return recipe?.id ?? profile.recipeID
        case .ownedSteam(_, let recipe): return recipe?.id
        case .crossOverBottle, .highball, .storefront: return nil
        }
    }

    private var engineName: String { gp.engineName(for: game) }

    /// Who runs the game when GamePort's settings are off.
    private var ownRunnerName: String {
        if case .crossOverBottle = game.kind { return "CrossOver" }
        if case .highball = game.kind { return "Highball" }
        if let appID = game.steamAppID, gp.externalEnv.macSteamWindowsGame(appID: appID) != nil {
            return gp.externalEnv.notProtonInstalled ? L10n.text("Mac Steam with NotProton") : L10n.text("Mac Steam")
        }
        return "CrossOver"
    }

    private var vac: Bool { gp.isVACBlockedForBridge(game) }
}

extension Notification.Name {
    /// Opens Change Artwork for the `UnifiedHubGame` in the notification's object.
    static let nxHubChangeArtwork = Notification.Name("NXHubChangeArtwork")
}
