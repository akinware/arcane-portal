import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Full-screen Selene Options overlay for a Windows/PC game, matching `SteamOptionsView`'s look and
/// controller/keyboard input: dimmed scrim, centered glass rows, submenus, and `SeleneHintsBar`.
///
/// Input: Up/Down move (clamped), Left/Right cycle Engine and Graphics rows, A activates or toggles,
/// B (or Esc) steps back from submenus then closes, X and Menu close. Mouse clicks and tooltips remain active.
struct WindowsOptionsView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var gp = GamePortConsoleModel.shared
    let game: UnifiedHubGame
    let origin: GameOptionsOrigin
    let onClose: () -> Void
    let onOpenCatalog: () -> Void

    enum Level: Equatable {
        case main
        case graphicsAndEngine
        case historyAndDiagnostics
        case maintenance
    }

    private enum RowID: Hashable {
        // Main
        case primaryPlay
        case otherRoute(Int)
        case openGraphicsAndEngine
        case openHistoryAndDiagnostics
        case openMaintenance
        case favorite
        case changeArtwork
        case hideFromLibrary
        case uninstallGame
        // Graphics & Engine
        case useGamePortSettings
        case engine
        case graphics
        case metalFX
        case performanceCores
        case x87Acceleration
        case metalHUD
        // History & Diagnostics
        case copyDiagnosticReport
        case measureFPSLab
        // Maintenance
        case takeSnapshot
        case updateGame
        case stopProfile
        case chooseProgram
        case runInstaller
        case stopAllWindowsApps
        case showInFinder
        case advancedSettings
        // Submenu fallback when only read-only details are present
        case backToMain
    }

    private enum TrailingKind {
        case none
        case chevron
        case toggle(Bool)
        case cycle(String)
    }

    private struct OptionItem: Identifiable {
        let id: RowID
        let icon: MaterialIcon?
        let title: String
        let about: String?
        let help: String?
        let enabled: Bool
        let destructive: Bool
        let trailing: TrailingKind
        let cycle: ((Int) -> Void)?
        let perform: () -> Void

        init(id: RowID, icon: MaterialIcon?, title: String, about: String? = nil, help: String? = nil,
             enabled: Bool = true, destructive: Bool = false, trailing: TrailingKind = .none,
             cycle: ((Int) -> Void)? = nil, perform: @escaping () -> Void) {
            self.id = id
            self.icon = icon
            self.title = title
            self.about = about
            self.help = help
            self.enabled = enabled
            self.destructive = destructive
            self.trailing = trailing
            self.cycle = cycle
            self.perform = perform
        }
    }

    private enum PendingConfirmation: Equatable {
        case deleteSnapshot(Profile, GamePortKit.Snapshot)
        case uninstall(title: String, profileID: String?, steamAppID: Int?, plan: GamePortUninstallPlan)
        case permanentUninstall(
            title: String,
            profileID: String?,
            steamAppID: Int?,
            plan: GamePortUninstallPlan,
            reason: String,
            preserveSaves: Bool,
            preservedSavesURL: URL?
        )
    }

    @State private var level: Level = .main
    @State private var pickedRow: RowID?
    @State private var keyMonitor: Any?
    @State private var confirmation: PendingConfirmation?
    @State private var confirmFocus: SeleneConfirmButton = .cancel
    @State private var preserveSavesOnUninstall = true

    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    /// Re-read from `GamePortConsoleModel` so live edits (toggles, favorite, program, engine) reflect immediately.
    private var current: UnifiedHubGame {
        gp.unifiedGamesByID[game.id] ?? game
    }

    private var profile: Profile? {
        if case .profile(let p, _) = current.kind {
            return gp.profiles.first { $0.id == p.id } ?? p
        }
        return nil
    }

    private var recipe: Recipe? {
        switch current.kind {
        case .profile(_, let recipe), .ownedSteam(_, let recipe): return recipe
        case .crossOverBottle, .highball, .storefront: return nil
        }
    }

    private var route: HubPlayRoute { gp.playRoute(for: current) }
    private var others: [HubPlayRoute] { gp.otherRoutes(for: current) }
    private var isClean: Bool { Self.runsOutsideGamePort(route) }
    private var isBusy: Bool { gp.busy != nil }
    private var maintenanceBlock: GamePortMaintenanceBlockReason? {
        gp.maintenanceBlockReason(profileID: profile?.id, appID: current.steamAppID)
    }
    private var isMaintenanceBlocked: Bool { maintenanceBlock != nil }
    private var uninstallPlan: GamePortUninstallPlan { gp.uninstallPlan(for: current) }

    /// What the game uses now, or what it will use once set up.
    private var setup: GameSetup? {
        if let profile { return try? gp.gameport.setup(for: profile.id) }
        guard let recipe, let engineID = gp.preferredWindowsEngineID(),
              let engine = try? gp.gameport.engines.engine(engineID) else { return nil }
        let preview = Profile(id: "preview", title: current.title, recipeID: recipe.id, engineID: engineID)
        return GameSetup.describe(WineRunner(paths: gp.gameport.paths, engine: engine, profile: preview, recipe: recipe))
    }

    private var sessions: [PlayRecord] { profile.map { gp.playSessions($0.id) } ?? [] }

    private var playsWindowsSteam: Bool {
        if case .windowsSteam = route { return true }
        return false
    }

    private var fixes: [AutoFix] { profile.map { gp.gameport.autoFixes.fixes($0.id) } ?? [] }

    private var communityAdvice: CommunityAdvice? {
        current.steamAppID.flatMap { gp.gameport.communityAdvice(steamAppID: $0) }
    }

    private var verdicts: [CommunityVerdict] {
        current.steamAppID.flatMap { gp.communityVerdicts[$0] } ?? []
    }

    private var focusRecipeID: String? {
        switch current.kind {
        case .profile(let profile, let recipe): return recipe?.id ?? profile.recipeID
        case .ownedSteam(_, let recipe): return recipe?.id
        case .crossOverBottle, .highball, .storefront: return nil
        }
    }

    private var engineName: String { gp.engineName(for: current) }

    /// Who runs the game when GamePort's settings are off.
    private var ownRunnerName: String {
        if case .crossOverBottle = current.kind { return "CrossOver" }
        if case .highball = current.kind { return "Highball" }
        if let appID = current.steamAppID, gp.externalEnv.macSteamWindowsGame(appID: appID) != nil {
            return gp.externalEnv.notProtonInstalled ? "Mac Steam with NotProton" : "Mac Steam"
        }
        return "CrossOver"
    }

    private var vac: Bool { gp.isVACBlockedForBridge(current) }

    /// Mac Steam (NotProton), CrossOver or the Mac version runs the game with its own settings: GamePort's
    /// sessions, recipe and Wine settings do not apply, so Options shows only what does.
    static func runsOutsideGamePort(_ route: HubPlayRoute) -> Bool {
        switch route {
        case .macSteam, .macSteamWindows, .crossOverBottle, .highball: return true
        default: return false
        }
    }

    private var items: [OptionItem] {
        switch level {
        case .main: return mainItems
        case .graphicsAndEngine: return graphicsItems
        case .historyAndDiagnostics: return historyItems
        case .maintenance: return maintenanceItems
        }
    }

    private var focusedItem: OptionItem? {
        let list = items
        if let pickedRow, let found = list.first(where: { $0.id == pickedRow }) {
            return found
        }
        return list.first
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { back() }

            VStack(spacing: 0) {
                column
                SeleneHintsBar(left: leftHints, right: rightHints,
                               bottom: SeleneBottomScrim.hintsBottom, leftInset: 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let confirmation {
                confirmationOverlay(confirmation)
                    .transition(.opacity)
            }
        }
        .onAppear {
            if pickedRow == nil { pickedRow = items.first?.id }
            installKeyMonitor()
        }
        .onDisappear(perform: removeKeyMonitor)
        .onReceive(NotificationCenter.default.publisher(for: .nxGameOptionsGamepadAction)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    // MARK: - Hints

    private var leftHints: [HintItem] {
        [HintItem(.b, level == .main ? L10n.text("Close") : L10n.text("Back"), action: back)]
    }

    private var rightHints: [HintItem] {
        var hints: [HintItem] = []
        if level != .main {
            hints.append(HintItem(.x, L10n.text("Close"), action: onClose))
        }
        if let focused = focusedItem {
            switch focused.trailing {
            case .cycle:
                hints.append(HintItem(.a, L10n.text("Change")))
            case .toggle:
                hints.append(HintItem(.a, L10n.text("Select")))
            case .chevron, .none:
                hints.append(HintItem(.a, L10n.text("Select")))
            }
        }
        return hints
    }

    // MARK: - Layout

    private var column: some View {
        let currentItems = items
        let focusedID = focusedItem?.id
        return VStack(alignment: .leading, spacing: 0) {
            Text(sectionHeader)
                .seleneFont(15, .semibold)
                .foregroundColor(SeleneTheme.ink60)
                .padding(.leading, canvas.u(8))
            HStack(alignment: .firstTextBaseline, spacing: canvas.u(14)) {
                Text(current.title)
                    .seleneFont(40)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(current.storeBadge)
                    .seleneFont(16, .medium)
                    .foregroundColor(SeleneTheme.ink60)
                    .lineLimit(1)
            }
            .padding(.leading, canvas.u(6))
            .padding(.bottom, canvas.u(14))

            if let busy = gp.busy {
                HStack(spacing: canvas.u(10)) {
                    ProgressView().controlSize(.small)
                    Text(busy)
                        .seleneFont(15, .medium)
                        .foregroundColor(SeleneTheme.ink75)
                }
                .padding(.leading, canvas.u(8))
                .padding(.bottom, canvas.u(10))
            }

            if let gameError = gp.gameError(for: current) {
                HStack(alignment: .top, spacing: canvas.u(12)) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(SeleneTheme.untested)
                        .padding(.top, canvas.u(2))
                    VStack(alignment: .leading, spacing: canvas.u(4)) {
                        Text(gameError.title)
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.untested)
                        Text(gameError.message)
                            .seleneFont(13)
                            .foregroundColor(SeleneTheme.ink82)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: canvas.u(12))
                    Button(L10n.text("Dismiss")) {
                        SoundEffectService.shared.play(.back)
                        gp.clearGameError(for: current)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(13, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .padding(.horizontal, canvas.u(12))
                    .padding(.vertical, canvas.u(6))
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous)
                            .fill(SeleneTheme.glassLight)
                    )
                }
                .padding(canvas.u(14))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
                        .fill(SeleneTheme.untested.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
                        .strokeBorder(SeleneTheme.untested.opacity(0.35))
                )
                .padding(.bottom, canvas.u(10))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: canvas.u(8)) {
                        ForEach(currentItems) { item in
                            if let heading = headingBefore(item.id) {
                                sectionHeading(heading)
                            }
                            optionRowView(item, focused: focusedID == item.id)
                                .id(item.id)
                            if level == .maintenance, item.id == .takeSnapshot, let profile {
                                GamePortSnapshotListView(
                                    snapshots: gp.snapshots(for: profile),
                                    disabled: isMaintenanceBlocked,
                                    blockReason: maintenanceBlock?.explanation,
                                    style: .selene,
                                    onRestore: { snapshot in
                                        gp.restoreSnapshot(
                                            snapshot,
                                            for: profile,
                                            title: current.title,
                                            appID: current.steamAppID
                                        )
                                    },
                                    onRequestDelete: { snapshot in
                                        confirmFocus = .cancel
                                        confirmation = .deleteSnapshot(profile, snapshot)
                                    }
                                )
                            }
                        }

                        if level == .graphicsAndEngine {
                            usesDetailsSection
                        } else if level == .historyAndDiagnostics {
                            historyDetailsSection
                        }
                    }
                    .padding(.top, canvas.u(6))
                    .padding(.bottom, canvas.u(20))
                }
                .scrollIndicators(.hidden)
                .onChange(of: focusedID) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
            .id(level)
        }
        .frame(width: canvas.u(1040), alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, canvas.u(90))
        .padding(.bottom, canvas.u(110))
        .contentShape(Rectangle())
    }

    private var sectionHeader: String {
        switch level {
        case .main: return L10n.text("GAME OPTIONS")
        case .graphicsAndEngine: return "GRAPHICS & ENGINE"
        case .historyAndDiagnostics: return "RUN HISTORY & DIAGNOSTICS"
        case .maintenance: return "MAINTENANCE & FILES"
        }
    }

    private func headingBefore(_ id: RowID) -> String? {
        switch (level, id) {
        case (.main, .otherRoute(0)):
            return "Other ways to play"
        case (.main, .openGraphicsAndEngine):
            return "Settings & Diagnostics"
        case (.main, .favorite):
            return "Library"
        case (.graphicsAndEngine, .metalFX):
            return "Performance & Display"
        case (.maintenance, .chooseProgram):
            return "Program"
        case (.maintenance, .stopAllWindowsApps):
            return "System & Files"
        case (.maintenance, .showInFinder) where isClean:
            return "System & Files"
        default:
            return nil
        }
    }

    private func sectionHeading(_ text: String) -> some View {
        Text(text)
            .seleneFont(17, .semibold)
            .foregroundColor(SeleneTheme.ink75)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, canvas.u(26))
            .padding(.top, canvas.u(14))
    }

    private func optionRowView(_ item: OptionItem, focused: Bool) -> some View {
        SeleneOptionRow(icon: item.icon, title: item.title, about: item.about,
                        focused: focused, destructive: item.destructive, enabled: item.enabled) {
            trailingView(item.trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture { activate(item) }
        .help(item.help ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityHint(item.about ?? item.help ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activate(item) }
    }

    @ViewBuilder
    private func trailingView(_ kind: TrailingKind) -> some View {
        switch kind {
        case .none:
            EmptyView()
        case .chevron:
            MaterialIconView(.chevron, size: 24).foregroundColor(SeleneTheme.ink60)
        case .toggle(let on):
            SeleneSwitch(isOn: .constant(on)).allowsHitTesting(false)
        case .cycle(let value):
            HStack(spacing: canvas.u(8)) {
                MaterialIconView(.chevronLeft, size: 18).foregroundColor(SeleneTheme.ink60)
                SeleneValueChip(text: value)
                MaterialIconView(.chevron, size: 18).foregroundColor(SeleneTheme.ink60)
            }
        }
    }

    // MARK: - Main Items

    private var mainItems: [OptionItem] {
        let activeRoute = route
        let otherRoutes = others
        var list: [OptionItem] = [
            OptionItem(
                id: .primaryPlay,
                icon: .play,
                title: activeRoute.title,
                about: activeRoute.how(engine: engineName, vac: vac),
                enabled: !isBusy
            ) {
                onClose()
                if activeRoute == .storesSetup { onOpenCatalog() }
                else { gp.perform(activeRoute, for: current) }
            }
        ]

        for (index, other) in otherRoutes.enumerated() {
            list.append(OptionItem(
                id: .otherRoute(index),
                icon: other.isPlayable ? .play : .swap,
                title: other.otherWayTitle,
                about: other.how(engine: engineName, vac: vac),
                enabled: !isBusy
            ) {
                onClose()
                if other == .storesSetup { onOpenCatalog() }
                else { gp.perform(other, for: current) }
            })
        }

        let activeRenderer = profile.map { GameSetup.rendererName($0.renderer ?? recipe?.renderer ?? .dxmt) }
        let graphicsSummary: String
        if let activeRenderer, !isClean {
            graphicsSummary = "\(activeRenderer) · \(engineName)"
        } else if isClean {
            graphicsSummary = "Managed by \(ownRunnerName) · inspect or switch to GamePort"
        } else {
            graphicsSummary = "Inspect what this game uses and configure Wine settings"
        }
        list.append(OptionItem(
            id: .openGraphicsAndEngine,
            icon: .tune,
            title: "Graphics & Engine",
            about: graphicsSummary,
            trailing: .chevron
        ) {
            enter(.graphicsAndEngine)
        })

        if !isClean {
            let historySummary: String
            if let last = sessions.first {
                historySummary = last.summary()
            } else if let verdict = verdicts.first {
                historySummary = verdict.summary
            } else {
                historySummary = "Not played with GamePort on this Mac yet."
            }
            list.append(OptionItem(
                id: .openHistoryAndDiagnostics,
                icon: .history,
                title: "Run History & Diagnostics",
                about: historySummary,
                trailing: .chevron
            ) {
                enter(.historyAndDiagnostics)
            })
        }

        list.append(OptionItem(
            id: .openMaintenance,
            icon: .build,
            title: "Maintenance & Files",
            about: profile != nil ? "Snapshots, updates, stop, Finder, and advanced settings" : "Finder, stop Windows apps, and advanced settings",
            trailing: .chevron
        ) {
            enter(.maintenance)
        })

        let isFav = gp.isFavorite(current)
        list.append(OptionItem(
            id: .favorite,
            icon: isFav ? .favorite : .favoriteBorder,
            title: L10n.text("Favorite"),
            about: isFav ? "Shown in your Favorites filter" : "Add to Favorites",
            trailing: .toggle(isFav)
        ) {
            gp.toggleFavorite(current)
        })

        list.append(OptionItem(
            id: .changeArtwork,
            icon: .image,
            title: "Change Artwork…",
            about: "Choose the cover, background and logo: Steam's own art, SteamGridDB, LaunchBox or a file.",
            help: "Choose the cover, background and logo: Steam's own art, SteamGridDB, LaunchBox or a file."
        ) {
            let target = current
            onClose()
            // The picker is a full-screen panel of the app shell (`AppShellView+Layers`), opened once this overlay closes.
            DispatchQueue.main.async { NotificationCenter.default.post(name: .nxHubChangeArtwork, object: target) }
        })

        list.append(OptionItem(
            id: .hideFromLibrary,
            icon: .hidden,
            title: "Hide from Library",
            about: "Takes the game out of Spotlight, Collection and search. Bring it back in Settings → Library → Games.",
            help: "Takes the game out of Spotlight, Collection and search. Bring it back in Settings → Library → Games."
        ) {
            onClose()
            gp.setHidden(true, current)
        })

        let plan = uninstallPlan
        if !plan.isEmpty {
            list.append(OptionItem(
                id: .uninstallGame,
                icon: .delete,
                title: "Uninstall…",
                about: maintenanceBlock?.explanation ?? "Preserves Windows saves by default and moves GamePort's profile and downloaded files to the Trash.",
                help: "Preserves Windows saves by default and moves GamePort-owned files for this game to the Trash after confirmation.",
                enabled: !isMaintenanceBlocked,
                destructive: true
            ) {
                preserveSavesOnUninstall = true
                confirmFocus = .cancel
                confirmation = .uninstall(
                    title: current.title,
                    profileID: profile?.id,
                    steamAppID: current.steamAppID,
                    plan: plan
                )
            })
        }

        return list
    }

    // MARK: - Graphics & Engine Items

    private var graphicsItems: [OptionItem] {
        var list: [OptionItem] = []

        if gp.hasOwnRunner(current) {
            let onGamePort = !isClean
            list.append(OptionItem(
                id: .useGamePortSettings,
                icon: .swap,
                title: "Use GamePort's settings",
                about: onGamePort
                    ? "Play runs it with GamePort's Wine and the settings below, not \(ownRunnerName)."
                    : "Off: \(ownRunnerName) runs it with its own settings. Turn on to run it with GamePort's Wine settings instead.",
                enabled: !isBusy,
                trailing: .toggle(onGamePort)
            ) {
                gp.setRunner(onGamePort ? .own : .gamePort, current)
            })
        }

        if let profile, !isClean {
            if gp.installedEngines.count > 1 {
                let engines = gp.installedEngines
                let currentName = engines.first { $0.id == profile.engineID }
                    .map { GameSetup.shortName($0.manifest.displayName) } ?? profile.engineID
                let cycleEngine: (Int) -> Void = { delta in
                    guard !isBusy, engines.count > 1 else {
                        SoundEffectService.shared.play(.error)
                        return
                    }
                    let idx = engines.firstIndex { $0.id == profile.engineID } ?? 0
                    let next = engines[(idx + delta + engines.count) % engines.count]
                    guard next.id != profile.engineID else { return }
                    gp.job("Switching \(current.title) to another engine") { k, p in
                        let moved = try k.switchEngine(profile.id, to: next.id, progress: p)
                        return "\(current.title) now uses \(moved.engineID)"
                    }
                }
                list.append(OptionItem(
                    id: .engine,
                    icon: .settings,
                    title: "Engine",
                    about: "Which Wine runs this game. A snapshot is taken first, so you can go back.",
                    help: "Which Wine runs this game. A snapshot is taken first, so you can go back.",
                    enabled: !isBusy,
                    trailing: .cycle(currentName),
                    cycle: cycleEngine
                ) {
                    cycleEngine(1)
                })
            }

            let activeRenderer = profile.renderer ?? recipe?.renderer ?? .dxmt
            let renderers = Renderer.allCases
            let cycleRenderer: (Int) -> Void = { delta in
                guard !isBusy, !renderers.isEmpty else {
                    SoundEffectService.shared.play(.error)
                    return
                }
                let idx = renderers.firstIndex(of: activeRenderer) ?? 0
                let next = renderers[(idx + delta + renderers.count) % renderers.count]
                gp.updateProfile(profile.id) { $0.renderer = next == recipe?.renderer ? nil : next }
            }
            list.append(OptionItem(
                id: .graphics,
                icon: .monitor,
                title: "Graphics",
                about: "DirectX translation renderer for this game.",
                enabled: !isBusy,
                trailing: .cycle(GameSetup.rendererName(activeRenderer)),
                cycle: cycleRenderer
            ) {
                cycleRenderer(1)
            })

            let metalFXOn = profile.metalFX ?? false
            list.append(OptionItem(
                id: .metalFX,
                icon: .tune,
                title: "MetalFX upscaling",
                about: "Apple MetalFX spatial upscaling when supported.",
                enabled: !isBusy,
                trailing: .toggle(metalFXOn)
            ) {
                gp.updateProfile(profile.id) { $0.metalFX = !metalFXOn ? true : nil }
            })

            let pCoresOn = profile.performanceCores ?? true
            list.append(OptionItem(
                id: .performanceCores,
                icon: .rocket,
                title: "Performance cores",
                about: "Pin game threads to Apple Silicon performance cores.",
                enabled: !isBusy,
                trailing: .toggle(pCoresOn)
            ) {
                gp.updateProfile(profile.id) { $0.performanceCores = !pCoresOn ? nil : false }
            })

            let x87On = profile.x87Acceleration ?? false
            list.append(OptionItem(
                id: .x87Acceleration,
                icon: .build,
                title: "x87 acceleration",
                about: "Accelerates 32-bit / DirectX 9 games under Rosetta when x87sidecar is installed.",
                enabled: !isBusy,
                trailing: .toggle(x87On)
            ) {
                gp.updateProfile(profile.id) { $0.x87Acceleration = !x87On ? true : nil }
            })

            let hudOn = profile.metalHUD
            list.append(OptionItem(
                id: .metalHUD,
                icon: .timeline,
                title: "Metal HUD",
                about: "Shows Apple's frame rate and GPU overlay in the game.",
                help: "Shows Apple's frame rate and GPU overlay in the game.",
                enabled: !isBusy,
                trailing: .toggle(hudOn)
            ) {
                gp.updateProfile(profile.id) { $0.metalHUD = !hudOn }
            })
        }

        if list.isEmpty {
            list.append(OptionItem(id: .backToMain, icon: .chevronLeft, title: L10n.text("Back")) {
                back()
            })
        }
        return list
    }

    // MARK: - Run History & Diagnostics Items

    private var historyItems: [OptionItem] {
        var list: [OptionItem] = []
        if let profile {
            list.append(OptionItem(
                id: .copyDiagnosticReport,
                icon: .info,
                title: "Copy Diagnostic Report",
                about: "Copies a redacted compatibility and log report to your clipboard."
            ) {
                let report = gp.gameport.diagnosticReport(profileID: profile.id)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                gp.say("✓ Copied redacted diagnostic report")
            })
            if recipe?.steamAppID != nil {
                list.append(OptionItem(
                    id: .measureFPSLab,
                    icon: .timeline,
                    title: "Measure FPS (Lab)",
                    about: "Runs a 45-second benchmark to measure average frame rate and verdict.",
                    enabled: !isBusy
                ) {
                    onClose()
                    gp.job("Lab Benchmark") { k, p in
                        let res = try await k.lab(profile.id, seconds: 45, progress: p)
                        return "Lab finished: \(res.verdict.rawValue)"
                    }
                })
            }
        }
        if list.isEmpty {
            list.append(OptionItem(id: .backToMain, icon: .chevronLeft, title: L10n.text("Back")) {
                back()
            })
        }
        return list
    }

    // MARK: - Maintenance & Files Items

    private var maintenanceItems: [OptionItem] {
        var list: [OptionItem] = []

        if let profile {
            list.append(OptionItem(
                id: .takeSnapshot,
                icon: .save,
                title: "Take Snapshot",
                about: maintenanceBlock?.explanation ?? "Saves this game's Windows copy so you can roll back after a change.",
                help: "Saves this game's Windows copy so you can roll back after a change.",
                enabled: !isMaintenanceBlocked
            ) {
                gp.job("Snapshot \(current.title)") { k, _ in
                    try k.profiles.createSnapshot(profile.id, name: nil).name
                }
            })

            if let appID = current.steamAppID,
               gp.gameport.steamDepot.downloadedExecutable(appID: appID, preferredName: current.filesTitle) != nil {
                list.append(OptionItem(
                    id: .updateGame,
                    icon: .update,
                    title: "Update Game",
                    about: "Brings GamePort's copy up to date. Only changed files are downloaded.",
                    help: "Brings GamePort's copy up to date. Only changed files are downloaded.",
                    enabled: !isBusy
                ) {
                    onClose()
                    gp.startSteamDownload(appID: appID, title: current.title, origin: .spotlight,
                                          vacNote: gp.isVACBlockedForBridge(current), update: true)
                })
            }

            list.append(OptionItem(
                id: .stopProfile,
                icon: .close,
                title: "Stop",
                about: "Stops Wine processes running inside this game's Windows environment.",
                enabled: !isBusy
            ) {
                gp.job("Stopping") { k, _ in try k.stop(profile.id); return "Stopped" }
            })

            if recipe == nil {
                let currentPath = profile.program.map {
                    $0.file(prefix: gp.gameport.profiles.prefix(profile.id)).path
                } ?? "None yet: choose the .exe that starts the game."
                list.append(OptionItem(
                    id: .chooseProgram,
                    icon: .folder,
                    title: "Choose Program…",
                    about: currentPath,
                    help: "The .exe Play starts in this game's Windows environment.",
                    enabled: !isBusy
                ) {
                    gp.chooseProgram(for: profile)
                })

                list.append(OptionItem(
                    id: .runInstaller,
                    icon: .download,
                    title: "Run Installer…",
                    about: "Installs an update, a patch or DLC into this game's Windows environment.",
                    help: "Installs an update, a patch or DLC into this game's Windows environment.",
                    enabled: !isBusy
                ) {
                    gp.runInstaller(in: profile)
                })
            }
        }

        if !isClean {
            list.append(OptionItem(
                id: .stopAllWindowsApps,
                icon: .power,
                title: "Stop All Windows Apps",
                about: "Quits Windows Steam, games and any Wine processes left running, in every profile.",
                help: "Quits Windows Steam, games and any Wine processes left running, in every profile.",
                enabled: !isBusy
            ) {
                onClose()
                gp.stopAllWindowsApps()
            })
        }

        if let place = gp.installPlace(for: current) {
            list.append(OptionItem(
                id: .showInFinder,
                icon: .folder,
                title: "Show in Finder",
                about: place.folder.path,
                help: "Shows the game's folder in Finder."
            ) {
                onClose()
                NSWorkspace.shared.activateFileViewerSelecting([place.folder])
            })
        }

        if !isClean {
            list.append(OptionItem(
                id: .advancedSettings,
                icon: .settings,
                title: focusRecipeID == nil ? "Stores & Setup…" : "Advanced Settings…",
                about: "Opens this game in the Windows Games console."
            ) {
                gp.focusRecipeID = focusRecipeID
                onOpenCatalog()
            })
        }

        if list.isEmpty {
            list.append(OptionItem(id: .backToMain, icon: .chevronLeft, title: L10n.text("Back")) {
                back()
            })
        }
        return list
    }

    // MARK: - Read-Only Detail Cards

    @ViewBuilder
    private var usesDetailsSection: some View {
        let activeRoute = route
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            sectionHeading("What this game uses")
            VStack(alignment: .leading, spacing: canvas.u(12)) {
                if let steam = activeRoute.steamRoute {
                    setupRow(SetupLine("Steam", steam, why: steamWhy(activeRoute), origin: .gameport))
                }
                if !isClean, let setup {
                    if profile == nil {
                        Text("Not set up yet. These are the settings it will start with.")
                            .seleneFont(14)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                    ForEach(setup.basics) { setupRow($0) }
                    if !setup.tweaks.isEmpty {
                        Text("Changed for this game")
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.ink75)
                            .padding(.top, canvas.u(4))
                        ForEach(setup.tweaks) { setupRow($0) }
                    } else {
                        Text("Nothing else is changed for this game.")
                            .seleneFont(14)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                    if let source = setup.source {
                        infoLine(icon: statusIcon(setup.status), title: "Where these settings come from", detail: source)
                    }
                    if !setup.notes.isEmpty {
                        Text("Notes")
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.ink75)
                            .padding(.top, canvas.u(4))
                        ForEach(setup.notes, id: \.self) { note in
                            Label(note, systemImage: "text.bubble")
                                .seleneFont(14)
                                .foregroundColor(SeleneTheme.ink75)
                        }
                    }
                    if !setup.knownIssues.isEmpty {
                        Text("Known problems")
                            .seleneFont(15, .semibold)
                            .foregroundColor(SeleneTheme.ink75)
                            .padding(.top, canvas.u(4))
                        ForEach(Array(setup.knownIssues.enumerated()), id: \.offset) { _, issue in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(issue.symptom, systemImage: "exclamationmark.triangle")
                                    .seleneFont(14)
                                    .foregroundColor(SeleneTheme.ink75)
                                if let fix = issue.fix {
                                    Text("Fix: \(fix)").seleneFont(13).foregroundColor(SeleneTheme.ink60)
                                } else if let cause = issue.cause {
                                    Text("Why: \(cause)").seleneFont(13).foregroundColor(SeleneTheme.ink60)
                                }
                            }
                        }
                    }
                } else if case .macSteam = activeRoute {
                    Text("The Mac version runs natively. GamePort does not change anything.")
                        .seleneFont(15).foregroundColor(SeleneTheme.ink75)
                } else if case .macSteamWindows(_, let tool) = activeRoute {
                    Text("Mac Steam installed the Windows version and starts it with \(tool ?? "the Steam Play tool you set up") (for example NotProton). GamePort does not change anything; if the game does not start, Play switches to the Steam Bridge on the same files.")
                        .seleneFont(15).foregroundColor(SeleneTheme.ink75)
                } else if case .crossOverBottle(let item) = activeRoute {
                    Text("CrossOver runs this game from your bottle \u{201C}\(item.bottleName)\u{201D} with the settings you chose in CrossOver.")
                        .seleneFont(15).foregroundColor(SeleneTheme.ink75)
                } else if case .highball(let item) = activeRoute {
                    Text("Highball runs this game in your environment \u{201C}\(item.environment)\u{201D} with the engine, graphics mode and fixes set up there. Change them in Highball.")
                        .seleneFont(15).foregroundColor(SeleneTheme.ink75)
                } else {
                    Text("GamePort has no recipe for this game yet. It starts with safe defaults: \(GameSetup.rendererName(.dxmt)) graphics and MSync.")
                        .seleneFont(15).foregroundColor(SeleneTheme.ink75)
                }
            }
            .padding(canvas.u(22))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: canvas.u(16), style: .continuous).fill(SeleneTheme.glass))
        }
    }

    @ViewBuilder
    private var historyDetailsSection: some View {
        let recentSessions = sessions
        let recentVerdicts = verdicts
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            sectionHeading("How it ran")
            VStack(alignment: .leading, spacing: canvas.u(12)) {
                if recentSessions.prefersWindowsSteamOverBridge {
                    infoLine(
                        icon: "arrow.triangle.branch",
                        title: playsWindowsSteam ? "Play uses Windows Steam for now" : "Windows Steam worked better",
                        detail: "The Steam Bridge did not work the last time it was tried, and Windows Steam did. "
                            + (playsWindowsSteam ? "The Bridge is still under Other ways to play."
                                                 : "To play that way, pick Windows Steam under Other ways to play.")
                    )
                }
                if recentSessions.isEmpty {
                    Text("Not played with GamePort on this Mac yet.")
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink60)
                } else {
                    Text("On this Mac")
                        .seleneFont(15, .semibold)
                        .foregroundColor(SeleneTheme.ink75)
                    ForEach(Array(recentSessions.prefix(4).enumerated()), id: \.offset) { _, session in
                        infoLine(icon: outcomeIcon(session.outcome), title: session.summary(), detail: setupText(session))
                    }
                }
                ForEach(Array(fixes.prefix(3).enumerated()), id: \.offset) { _, fix in
                    infoLine(
                        icon: fix.state == .undone ? "arrow.uturn.backward.circle" : "wand.and.stars",
                        title: fix.state == .trying ? "Trying an automatic fix" : "Automatic fix",
                        detail: fix.summary
                    )
                }
                if let advice = communityAdvice, advice.prefersWindowsSteam {
                    infoLine(
                        icon: "person.2.fill",
                        title: "Other players: Windows Steam works better",
                        detail: "The Steam Bridge fails for most players with this game, while Windows Steam works"
                            + (playsWindowsSteam ? ", so Play uses Windows Steam." : ". To play that way, pick Windows Steam under Other ways to play.")
                    )
                }
                if !recentVerdicts.isEmpty {
                    Text("Other players")
                        .seleneFont(15, .semibold)
                        .foregroundColor(SeleneTheme.ink75)
                        .padding(.top, canvas.u(4))
                    ForEach(recentVerdicts.prefix(3)) { verdict in
                        Label(verdict.summary, systemImage: verdict.works > 0 ? "person.2.fill" : "person.2")
                            .seleneFont(15)
                            .foregroundColor(SeleneTheme.ink75)
                    }
                }
                Text(gp.telemetryEnabled
                     ? "Each session is also shared anonymously (the game, its setup, the Mac model and FPS; never your name, account or files), so every player gets better defaults. You can turn this off in Setup."
                     : "Sharing is off: sessions stay on this Mac.")
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.ink60)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(canvas.u(22))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: canvas.u(16), style: .continuous).fill(SeleneTheme.glass))
        }
    }

    private func setupRow(_ line: SetupLine) -> some View {
        HStack(alignment: .top, spacing: canvas.u(12)) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(line.label).seleneFont(15).foregroundColor(SeleneTheme.ink60)
                    Text(line.value).seleneFont(15, .semibold).foregroundColor(SeleneTheme.ink).textSelection(.enabled)
                }
                Text(line.why)
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.ink60)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(originLabel(line.origin))
                .seleneFont(12, .semibold)
                .foregroundColor(SeleneTheme.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(originColor(line.origin).opacity(0.28), in: Capsule())
                .help(originHelp(line.origin))
        }
    }

    private func infoLine(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: canvas.u(10)) {
            Image(systemName: icon)
                .foregroundColor(SeleneTheme.ink60)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).seleneFont(15, .medium).foregroundColor(SeleneTheme.ink)
                Text(detail)
                    .seleneFont(14)
                    .foregroundColor(SeleneTheme.ink60)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func steamWhy(_ route: HubPlayRoute) -> String {
        switch route {
        case .bridge: return "The game talks to your Mac Steam app through GamePort's Steam Bridge: no Windows Steam, achievements and Workshop work, and it starts fast."
        case .windowsSteam, .openWindowsSteam, .installWindowsSteam: return "A Windows Steam runs inside this game's own Windows copy, as on a PC. Needed for VAC multiplayer."
        case .macSteamWindows(_, let tool): return "Mac Steam starts the Windows version itself, with \(tool ?? "the Steam Play tool you set up")."
        default: return "Steam for Mac starts the Mac version."
        }
    }

    private func originLabel(_ origin: SetupLine.Origin) -> String {
        switch origin {
        case .gameport: return "GamePort"
        case .recipe: return "Recipe"
        case .player: return "You"
        case .community: return "Players"
        case .autoFix: return "Auto-fix"
        }
    }

    private func originColor(_ origin: SetupLine.Origin) -> Color {
        switch origin {
        case .gameport: return .gray
        case .recipe: return .blue
        case .player: return .green
        case .community: return .purple
        case .autoFix: return .orange
        }
    }

    private func originHelp(_ origin: SetupLine.Origin) -> String {
        switch origin {
        case .gameport: return "GamePort's default for every game."
        case .recipe: return "Set by this game's recipe."
        case .player: return "You changed this above."
        case .community: return "Other players' reports: enough Macs run the game well with this. Your own choice above always wins."
        case .autoFix: return "GamePort changed this by itself after a crash. It stays because the game worked afterwards; change it above any time."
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

    private func outcomeIcon(_ outcome: PlayRecord.Outcome) -> String {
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
        case "wine_exception": return "Windows error in the game"
        case "vulkan_error", "vulkan_query_unsupported": return "graphics error"
        case "game_exited": return "the game quit on its own"
        case "steam_not_started", "steam_gpu_crash": return "Steam did not start"
        default: return "error in the log"
        }
    }

    // MARK: - Actions & Navigation

    private func enter(_ next: Level) {
        level = next
        pickedRow = items.first?.id
    }

    private func activate(_ item: OptionItem) {
        pickedRow = item.id
        guard item.enabled else {
            SoundEffectService.shared.play(.error)
            return
        }
        SoundEffectService.shared.play(.click)
        item.perform()
    }

    private func moveFocus(by delta: Int) {
        let list = items
        guard !list.isEmpty else { return }
        let currentIndex = focusedItem.flatMap { current in list.firstIndex { $0.id == current.id } } ?? 0
        let nextIndex = min(max(currentIndex + delta, 0), list.count - 1)
        guard nextIndex != currentIndex else { return }
        pickedRow = list[nextIndex].id
        SoundEffectService.shared.play(.focus)
    }

    private func cycleFocused(by delta: Int) {
        guard let item = focusedItem, let cycle = item.cycle else { return }
        guard item.enabled else {
            SoundEffectService.shared.play(.error)
            return
        }
        SoundEffectService.shared.play(.focus)
        cycle(delta)
    }

    private func back() {
        switch level {
        case .main:
            onClose()
        case .graphicsAndEngine:
            level = .main
            pickedRow = .openGraphicsAndEngine
            SoundEffectService.shared.play(.focus)
        case .historyAndDiagnostics:
            level = .main
            pickedRow = .openHistoryAndDiagnostics
            SoundEffectService.shared.play(.focus)
        case .maintenance:
            level = .main
            pickedRow = .openMaintenance
            SoundEffectService.shared.play(.focus)
        }
    }

    @ViewBuilder
    private func confirmationOverlay(_ pending: PendingConfirmation) -> some View {
        switch pending {
        case .deleteSnapshot(_, let snapshot):
            GamePortConfirmOverlay(
                title: "Delete Snapshot?",
                message: "Permanently delete snapshot \"\(snapshot.name)\" for \(current.title)? This cannot be undone.",
                confirmTitle: "Delete",
                paths: [],
                focus: $confirmFocus,
                onCancel: dismissConfirmation,
                onConfirm: { confirmPending(pending) }
            )
        case .uninstall(let title, _, _, let plan):
            GamePortConfirmOverlay(
                title: "Uninstall Windows Game?",
                message: GamePortConfirmOverlay.uninstallMessage(
                    title: title,
                    plan: plan,
                    preserveSaves: preserveSavesOnUninstall
                ),
                confirmTitle: "Move to Trash",
                paths: plan.targets,
                preserveSaves: plan.includesProfile ? $preserveSavesOnUninstall : nil,
                focus: $confirmFocus,
                onCancel: dismissConfirmation,
                onConfirm: { confirmPending(pending) }
            )
        case .permanentUninstall(let title, _, _, let plan, let reason, let preserveSaves, _):
            GamePortConfirmOverlay(
                title: "Delete Permanently?",
                message: GamePortConfirmOverlay.uninstallMessage(
                    title: title,
                    plan: plan,
                    preserveSaves: preserveSaves,
                    permanentReason: reason
                ),
                confirmTitle: "Delete Permanently",
                paths: plan.targets,
                focus: $confirmFocus,
                onCancel: dismissConfirmation,
                onConfirm: { confirmPending(pending) }
            )
        }
    }

    private func dismissConfirmation() {
        SoundEffectService.shared.play(.back)
        confirmation = nil
    }

    private func confirmPending(_ pending: PendingConfirmation) {
        SoundEffectService.shared.play(.click)
        confirmation = nil
        switch pending {
        case .deleteSnapshot(let profile, let snapshot):
            gp.deleteSnapshot(snapshot, for: profile, appID: current.steamAppID)
        case .uninstall(let title, let profileID, let steamAppID, let plan):
            let preserveSaves = preserveSavesOnUninstall
            gp.uninstallWindowsGame(
                title: title,
                plan: plan,
                profileID: profileID,
                steamAppID: steamAppID,
                gameID: current.id,
                mode: .trash,
                preserveSaves: preserveSaves,
                onTrashFailed: { remaining, reason, preservedSavesURL in
                    confirmFocus = .cancel
                    confirmation = .permanentUninstall(
                        title: title,
                        profileID: profileID,
                        steamAppID: steamAppID,
                        plan: remaining,
                        reason: reason,
                        preserveSaves: preserveSaves,
                        preservedSavesURL: preservedSavesURL
                    )
                },
                then: {
                    onClose()
                }
            )
        case .permanentUninstall(let title, let profileID, let steamAppID, let plan, _, let preserveSaves, let preservedSavesURL):
            gp.uninstallWindowsGame(
                title: title,
                plan: plan,
                profileID: profileID,
                steamAppID: steamAppID,
                gameID: current.id,
                mode: .permanent,
                preserveSaves: preserveSaves,
                alreadyPreservedSavesURL: preservedSavesURL,
                then: {
                    onClose()
                }
            )
        }
    }

    private func handleConfirmationAction(_ action: GamepadAction) {
        guard let pending = confirmation else { return }
        switch action {
        case .navigateLeft:
            if confirmFocus != .cancel {
                confirmFocus = .cancel
                SoundEffectService.shared.play(.focus)
            }
        case .navigateRight:
            if confirmFocus != .confirm {
                confirmFocus = .confirm
                SoundEffectService.shared.play(.focus)
            }
        case .confirm:
            if confirmFocus == .cancel {
                dismissConfirmation()
            } else {
                confirmPending(pending)
            }
        case .cancel:
            dismissConfirmation()
        default:
            break
        }
    }

    private func handleGamepad(_ action: GamepadAction) {
        if confirmation != nil {
            handleConfirmationAction(action)
            return
        }
        switch action {
        case .navigateUp: moveFocus(by: -1)
        case .navigateDown: moveFocus(by: 1)
        case .navigateLeft: cycleFocused(by: -1)
        case .navigateRight: cycleFocused(by: 1)
        case .confirm: if let item = focusedItem { activate(item) }
        case .cancel: back()
        case .secondaryAction, .menu: onClose()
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
            if confirmation != nil {
                switch event.keyCode {
                case 123: handleConfirmationAction(.navigateLeft)
                case 124: handleConfirmationAction(.navigateRight)
                case 36, 76, 49: handleConfirmationAction(.confirm)
                case 53: handleConfirmationAction(.cancel)
                default: return event
                }
                return nil
            }
            switch event.keyCode {
            case 126: moveFocus(by: -1)
            case 125: moveFocus(by: 1)
            case 123: cycleFocused(by: -1)
            case 124: cycleFocused(by: 1)
            case 36, 76, 49: if let item = focusedItem { activate(item) }
            case 53: back()
            default: return event
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

extension Notification.Name {
    /// Opens Change Artwork for the `UnifiedHubGame` in the notification's object.
    static let nxHubChangeArtwork = Notification.Name("NXHubChangeArtwork")
}
