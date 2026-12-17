import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Arcane Selene-styled console overlay for Windows Games powered by `GamePortKit`.
/// Unifies GamePort's multi-engine Windows stack (CrossOver 26.3, Wine Staging 11.21, DXMT/DXVK/D3DMetal,
/// P-cores, Retina scaling, MetalFX, x87sidecar, AArchX, APFS snapshots, Lab, Self-Healing Play,
/// and live RAM-tier FPS verdicts) inside Arcane's dark-glass living-room interface.
struct WindowsGamesConsoleView: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    @Environment(\.nxAppLocale) private var localization
    @ObservedObject var router: AppRouter
    @ObservedObject var gp = GamePortConsoleModel.shared
    let showsHints: Bool

    enum FilterTab: String, CaseIterable, Identifiable {
        case mySteam = "My Steam"
        case installed = "My Games"
        case epicGog = "Epic & GOG"
        case crossOver = "CrossOver"
        case battlenet = "Battle.net"
        case cod = "Call of Duty"
        case all = "All"
        case verified = "Verified"
        var id: String { rawValue }
    }

    private enum FocusZone: Equatable {
        case search
        case tabs
        case list
        case stage
    }

    @State private var tab: FilterTab = .mySteam
    @State private var query = ""
    @State private var selectedRecipeID: String?
    @State private var showAddSteam = false
    @State private var authPrompt: StorefrontKind?
    @State private var gogDownloadID = ""

    @State private var focusZone: FocusZone = .list
    @State private var stageIndex = 0
    @State private var storeListIndex = 0
    @State private var crossOverListIndex = 0
    @State private var keyMonitor: Any?

    @FocusState private var searchFocused: Bool
    @FocusState private var gogIDFocused: Bool

    private var hasModalOverlay: Bool {
        showAddSteam
            || authPrompt != nil
            || (gp.steamDownloadPresented && gp.steamDownload?.origin == .console)
    }

    private var filteredRecipes: [Recipe] {
        let base: [Recipe]
        switch tab {
        case .mySteam:
            base = gp.matchedOwnedSteamRecipes.isEmpty
                ? Array(gp.recipes.prefix(40))
                : gp.matchedOwnedSteamRecipes
        case .installed:
            let set = Set(gp.profiles.compactMap(\.recipeID))
            let mine = gp.recipes.filter { set.contains($0.id) }
            base = mine.isEmpty && query.isEmpty ? Array(gp.recipes.prefix(40)) : mine
        case .all:
            base = gp.recipes
        case .battlenet:
            base = gp.recipes.filter { $0.launch == .battlenet }
        case .verified:
            base = gp.recipes.filter { $0.status == .verified }
        case .cod:
            base = gp.recipes.filter { $0.title.localizedCaseInsensitiveContains("call of duty") }
        case .epicGog, .crossOver:
            base = []
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(base.prefix(80)) }
        let words = q.lowercased().split(separator: " ").map(String.init)
        return Array(gp.recipes.filter { r in
            let hay = "\(r.title) \(r.id) \(r.steamAppID.map(String.init) ?? "")".lowercased()
            return words.allSatisfy { hay.contains($0) }
        }.prefix(80))
    }

    /// Selects the game Spotlight asked for (Options → More Settings for This Game), on a tab that lists it.
    @discardableResult
    private func applyFocus() -> Bool {
        guard let id = gp.focusRecipeID else { return false }
        gp.focusRecipeID = nil
        guard let recipe = gp.recipes.first(where: { $0.id == id }) else { return false }
        if gp.profiles.contains(where: { $0.recipeID == id }) {
            tab = .installed
            query = ""
        } else {
            // "All" lists only the first matches, so search for the game to keep it in view.
            tab = .all
            query = recipe.title
        }
        selectedRecipeID = id
        focusZone = .stage
        stageIndex = 0
        return true
    }

    private var selectedRecipe: Recipe? {
        if let id = selectedRecipeID, let r = gp.recipes.first(where: { $0.id == id }) { return r }
        if let firstProfile = gp.profiles.first?.recipeID, let r = gp.recipes.first(where: { $0.id == firstProfile }) { return r }
        return filteredRecipes.first
    }

    private var stageActionIDs: [String] {
        if tab == .epicGog && query.isEmpty {
            var ids = ["epic.primary"]
            if gp.epicSignedIn { ids.append("epic.signout") }
            ids.append("gog.primary")
            if gp.gogSignedIn { ids.append("gog.signout") }
            for game in mergedEpicAndGOGGames {
                if game.isInstalled || game.store == .epic {
                    ids.append("store.\(game.id)")
                }
            }
            return ids
        }
        if tab == .crossOver && query.isEmpty {
            return gp.crossOverGames.map { "cx.\($0.id)" }
        }
        guard let recipe = selectedRecipe else { return [] }
        let profile = gp.profile(for: recipe)
        var ids: [String] = []
        if gp.installedEngines.isEmpty {
            ids.append("action.setup")
        } else if let profile {
            if recipe.launch == .battlenet {
                ids.append("action.battlenet")
            } else {
                ids.append("action.play")
                ids.append("action.openSteam")
            }
            ids.append("action.stop")
            if recipe.steamAppID != nil {
                ids.append("action.benchmark")
            }
            if recipe.launch != .battlenet,
               let appID = recipe.steamAppID,
               gp.bridgeStatus.overlayInstalled {
                let ac = AntiCheatDB.bundled.entry(for: recipe)
                if case .allowed = SteamBridge.vacDecision(for: ac) {
                    ids.append("action.bridge.\(appID)")
                }
            }
            ids.append(contentsOf: [
                "perf.renderer",
                "perf.scaling",
                "perf.runner",
                "perf.pcores",
                "perf.metalfx",
                "perf.x87",
                "perf.metalhud",
                "perf.snapshot"
            ])
            if gp.snapshots(for: profile).first != nil {
                ids.append("perf.rollback")
            }
            ids.append("perf.diagnostic")
        } else {
            ids.append("action.createProfile")
        }
        return ids
    }

    private var focusedStageID: String? {
        guard focusZone == .stage else { return nil }
        let ids = stageActionIDs
        guard !ids.isEmpty else { return nil }
        return ids[min(max(stageIndex, 0), ids.count - 1)]
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim.opacity(0.84).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Divider().overlay(SeleneTheme.ink15)
                HStack(spacing: 0) {
                    leftCatalogColumn
                        .frame(width: canvas.u(390))
                    Divider().overlay(SeleneTheme.ink15)
                    if tab == .epicGog && query.isEmpty {
                        epicGogStage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if tab == .crossOver && query.isEmpty {
                        crossOverStage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        rightStageColumn
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                statusStrip
                if showsHints {
                    SeleneHintsBar(
                        left: [
                            HintItem(.b, "Back") {
                                SoundEffectService.shared.play(.back)
                                router.back()
                            },
                            HintItem(.lb, "Previous Tab") { stepTab(by: -1) },
                            HintItem(.rb, "Next Tab") { stepTab(by: 1) }
                        ],
                        right: [
                            HintItem(.a, focusZone == .stage ? "Select" : "Open"),
                            HintItem(.x, "Add Steam Game…") { showAddSteam = true },
                            HintItem(.y, "Engines & SSD") { router.openSettings(.gamePort) }
                        ],
                        bottom: 18
                    )
                    .background(SeleneTheme.scrim.opacity(0.65))
                }
            }

            if showAddSteam {
                WindowsAddSteamOverlay(
                    onClose: { showAddSteam = false },
                    onAdded: { added in
                        selectedRecipeID = added.id
                        tab = .all
                        query = ""
                        focusZone = .stage
                        stageIndex = 0
                        showAddSteam = false
                    }
                )
                .zIndex(2)
            }

            if gp.steamDownloadPresented, gp.steamDownload?.origin == .console {
                SteamQRDownloadSheet(gamepad: .nxWindowsGamesGamepadAction)
                    .zIndex(2)
            }

            if let kind = authPrompt {
                GamePortStoreAuthDialog(
                    kind: kind,
                    gamepad: .nxWindowsGamesGamepadAction,
                    onCancel: { authPrompt = nil },
                    onConnect: { code in
                        authPrompt = nil
                        if kind == .epic { gp.signInEpic(code: code) }
                        else { gp.signInGOG(code: code) }
                    }
                )
                .zIndex(2)
            }
        }
        .onAppear {
            gp.refresh()
            if !applyFocus(), selectedRecipeID == nil { selectedRecipeID = selectedRecipe?.id }
            installKeyMonitor()
            announceBanner()
            announceLaunchAttention()
        }
        .onDisappear {
            removeKeyMonitor()
            resetBannerAnnouncements()
        }
        .onChange(of: bannerAnnouncement) { _, _ in announceBanner() }
        .onChange(of: launchAttentionAnnouncement) { _, _ in announceLaunchAttention() }
        .onChange(of: gp.focusRecipeID) { _, _ in _ = applyFocus() }
        .onChange(of: stageActionIDs.count) { _, count in
            if count == 0 {
                stageIndex = 0
                if focusZone == .stage { focusZone = .list }
            } else {
                stageIndex = min(stageIndex, count - 1)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxWindowsGamesGamepadAction)) { note in
            guard !hasModalOverlay else { return }
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
        .onExitCommand {
            guard !hasModalOverlay else { return }
            handleGamepad(.cancel)
        }
    }

    // MARK: - VoiceOver Announcements

    private struct BannerAnnouncement: Equatable {
        let key: String
        let message: String
        let priority: SeleneAnnouncer.Priority
    }

    private var bannerAnnouncement: BannerAnnouncement? {
        if let busy = gp.busy {
            return BannerAnnouncement(key: "windowsConsole.busy", message: busy, priority: .medium)
        }
        guard let last = gp.statusLog.last else { return nil }
        if last.hasPrefix("✗") {
            return BannerAnnouncement(key: "windowsConsole.status", message: String(last.dropFirst(2)), priority: .high)
        }
        if last.hasPrefix("✓") {
            return BannerAnnouncement(key: "windowsConsole.status", message: String(last.dropFirst(2)), priority: .medium)
        }
        return BannerAnnouncement(key: "windowsConsole.status", message: last, priority: .low)
    }

    private var launchAttentionAnnouncement: BannerAnnouncement? {
        guard let recipe = selectedRecipe, let profile = gp.profile(for: recipe),
              case .needsAttention(let id, let diagnosis) = gp.launchState, id == profile.id else {
            return nil
        }
        return BannerAnnouncement(
            key: "launch.\(profile.id).attention",
            message: "\(diagnosis.headline). \(diagnosis.explanation)",
            priority: .high
        )
    }

    private func announceBanner() {
        guard let state = bannerAnnouncement else { return }
        SeleneAnnouncer.shared.announce(state.message, priority: state.priority, key: state.key)
    }

    private func announceLaunchAttention() {
        guard let state = launchAttentionAnnouncement else { return }
        SeleneAnnouncer.shared.announce(state.message, priority: state.priority, key: state.key)
    }

    private func resetBannerAnnouncements() {
        SeleneAnnouncer.shared.reset(key: "windowsConsole.busy")
        SeleneAnnouncer.shared.reset(key: "windowsConsole.status")
    }

    // MARK: - Status Strip

    @ViewBuilder
    private var statusStrip: some View {
        if let busy = gp.busy {
            HStack(spacing: canvas.u(10)) {
                ProgressView().controlSize(.small)
                Text(busy)
                    .seleneFont(15, .medium)
                    .foregroundColor(SeleneTheme.ink)
                if let last = gp.statusLog.last {
                    Text("· \(last)")
                        .seleneFont(14, .regular)
                        .foregroundColor(SeleneTheme.ink75)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, canvas.u(28))
            .padding(.vertical, canvas.u(10))
            .background(SeleneTheme.focus.opacity(0.22))
        } else if let last = gp.statusLog.last {
            HStack {
                Text(last)
                    .seleneFont(13, .regular)
                    .foregroundColor(SeleneTheme.ink75)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, canvas.u(28))
            .padding(.vertical, canvas.u(8))
            .background(SeleneTheme.scrim.opacity(0.5))
        }
    }

    // MARK: - Gamepad & Keyboard Routing

    private func handleGamepad(_ action: GamepadAction) {
        switch action {
        case .tabPrevious:
            stepTab(by: -1)
        case .tabNext:
            stepTab(by: 1)
        case .secondaryAction:
            SoundEffectService.shared.play(.click)
            showAddSteam = true
        case .contextAction:
            SoundEffectService.shared.play(.click)
            router.openSettings(.gamePort)
        case .cancel:
            if searchFocused {
                searchFocused = false
                SoundEffectService.shared.play(.back)
            } else if gogIDFocused {
                gogIDFocused = false
                SoundEffectService.shared.play(.back)
            } else if focusZone == .stage {
                focusZone = .list
                SoundEffectService.shared.play(.back)
            } else {
                SoundEffectService.shared.play(.back)
                router.back()
            }
        case .navigateUp:
            stepVertical(by: -1)
        case .navigateDown:
            stepVertical(by: 1)
        case .navigateLeft:
            stepHorizontal(by: -1)
        case .navigateRight:
            stepHorizontal(by: 1)
        case .confirm:
            activateFocused()
        default:
            break
        }
    }

    private func stepTab(by delta: Int) {
        let all = FilterTab.allCases
        guard let current = all.firstIndex(of: tab) else { return }
        let next = (current + delta + all.count) % all.count
        tab = all[next]
        query = ""
        stageIndex = 0
        storeListIndex = 0
        crossOverListIndex = 0
        if selectedRecipe == nil { selectedRecipeID = filteredRecipes.first?.id }
        SoundEffectService.shared.play(.focus)
    }

    private func stepVertical(by delta: Int) {
        switch focusZone {
        case .search:
            if delta > 0 {
                searchFocused = false
                focusZone = .tabs
                SoundEffectService.shared.play(.focus)
            }
        case .tabs:
            if delta < 0 {
                focusZone = .search
                SoundEffectService.shared.play(.focus)
            } else {
                focusZone = listCount > 0 ? .list : (stageActionIDs.isEmpty ? .tabs : .stage)
                SoundEffectService.shared.play(.focus)
            }
        case .list:
            if delta < 0 && currentListIndex == 0 {
                focusZone = .tabs
                SoundEffectService.shared.play(.focus)
                return
            }
            stepListSelection(by: delta)
        case .stage:
            let ids = stageActionIDs
            guard !ids.isEmpty else { return }
            let next = min(max(stageIndex + delta, 0), ids.count - 1)
            if next != stageIndex {
                stageIndex = next
                SoundEffectService.shared.play(.focus)
            }
        }
    }

    private func stepHorizontal(by delta: Int) {
        switch focusZone {
        case .search:
            if delta > 0 && !stageActionIDs.isEmpty {
                searchFocused = false
                focusZone = .stage
                stageIndex = 0
                SoundEffectService.shared.play(.focus)
            }
        case .tabs:
            stepTab(by: delta)
        case .list:
            if delta > 0 && !stageActionIDs.isEmpty {
                focusZone = .stage
                stageIndex = min(stageIndex, stageActionIDs.count - 1)
                SoundEffectService.shared.play(.focus)
            }
        case .stage:
            if let id = focusedStageID, cycleStageAction(id: id, delta: delta) {
                SoundEffectService.shared.play(.click)
                return
            }
            if delta < 0 {
                focusZone = .list
                SoundEffectService.shared.play(.focus)
            }
        }
    }

    private var listCount: Int {
        if tab == .epicGog && query.isEmpty { return mergedEpicAndGOGGames.count }
        if tab == .crossOver && query.isEmpty { return gp.crossOverGames.count }
        return filteredRecipes.count
    }

    private var currentListIndex: Int {
        if tab == .epicGog && query.isEmpty { return storeListIndex }
        if tab == .crossOver && query.isEmpty { return crossOverListIndex }
        return filteredRecipes.firstIndex(where: { $0.id == selectedRecipe?.id }) ?? 0
    }

    private func stepListSelection(by delta: Int) {
        if tab == .epicGog && query.isEmpty {
            let count = mergedEpicAndGOGGames.count
            guard count > 0 else { return }
            let next = min(max(storeListIndex + delta, 0), count - 1)
            if next != storeListIndex {
                storeListIndex = next
                SoundEffectService.shared.play(.focus)
            }
            return
        }
        if tab == .crossOver && query.isEmpty {
            let count = gp.crossOverGames.count
            guard count > 0 else { return }
            let next = min(max(crossOverListIndex + delta, 0), count - 1)
            if next != crossOverListIndex {
                crossOverListIndex = next
                SoundEffectService.shared.play(.focus)
            }
            return
        }
        let list = filteredRecipes
        guard !list.isEmpty else { return }
        let idx = list.firstIndex(where: { $0.id == selectedRecipe?.id }) ?? 0
        let next = min(max(idx + delta, 0), list.count - 1)
        if next != idx {
            selectedRecipeID = list[next].id
            stageIndex = 0
            SoundEffectService.shared.play(.focus)
        }
    }

    private func activateFocused() {
        switch focusZone {
        case .search:
            searchFocused = true
            SoundEffectService.shared.play(.click)
        case .tabs:
            focusZone = listCount > 0 ? .list : (stageActionIDs.isEmpty ? .tabs : .stage)
            SoundEffectService.shared.play(.click)
        case .list:
            if tab == .crossOver && query.isEmpty {
                let items = gp.crossOverGames
                guard items.indices.contains(crossOverListIndex) else { return }
                SoundEffectService.shared.play(.click)
                gp.launchCrossOverGame(items[crossOverListIndex])
            } else if tab == .epicGog && query.isEmpty {
                let games = mergedEpicAndGOGGames
                guard games.indices.contains(storeListIndex) else { return }
                let game = games[storeListIndex]
                guard gp.busy == nil else { return }
                SoundEffectService.shared.play(.click)
                if game.isInstalled { gp.launchStorefrontGame(game) }
                else if game.store == .epic { gp.downloadEpicGame(game) }
            } else if !stageActionIDs.isEmpty {
                focusZone = .stage
                stageIndex = 0
                SoundEffectService.shared.play(.click)
            }
        case .stage:
            guard let id = focusedStageID else { return }
            activateStageAction(id: id)
        }
    }

    private func activateStageAction(id: String) {
        if id == "epic.primary" {
            guard gp.busy == nil else { return }
            SoundEffectService.shared.play(.click)
            if !gp.epicInstalled {
                gp.job(L10n.text("Installing Epic legendary")) { k, p in
                    _ = try await k.epic.install(progress: p)
                    return L10n.text("Installed legendary")
                }
            } else if !gp.epicSignedIn {
                NSWorkspace.shared.open(EpicStorefront.loginURL)
                authPrompt = .epic
            } else {
                gp.refreshEpicLibrary()
            }
            return
        }
        if id == "epic.signout" {
            guard gp.busy == nil else { return }
            SoundEffectService.shared.play(.click)
            try? gp.gameport.epic.signOut()
            gp.refresh()
            return
        }
        if id == "gog.primary" {
            guard gp.busy == nil else { return }
            SoundEffectService.shared.play(.click)
            if !gp.gogInstalled {
                gp.job(L10n.text("Installing GOG gogdl")) { k, p in
                    _ = try await k.gog.install(progress: p)
                    return L10n.text("Installed gogdl")
                }
            } else if !gp.gogSignedIn {
                NSWorkspace.shared.open(GOGStorefront.loginURL)
                authPrompt = .gog
            } else {
                let trimmed = gogDownloadID.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    gogIDFocused = true
                } else {
                    gogDownloadID = ""
                    gp.downloadGOGGame(gameID: trimmed)
                }
            }
            return
        }
        if id == "gog.signout" {
            guard gp.busy == nil else { return }
            SoundEffectService.shared.play(.click)
            gp.gameport.gog.signOut()
            gp.refresh()
            return
        }
        if id.hasPrefix("store.") {
            let gameID = String(id.dropFirst("store.".count))
            guard gp.busy == nil, let game = mergedEpicAndGOGGames.first(where: { $0.id == gameID }) else { return }
            SoundEffectService.shared.play(.click)
            if game.isInstalled { gp.launchStorefrontGame(game) }
            else if game.store == .epic { gp.downloadEpicGame(game) }
            return
        }
        if id.hasPrefix("cx.") {
            let cxID = String(id.dropFirst("cx.".count))
            guard let item = gp.crossOverGames.first(where: { $0.id == cxID }) else { return }
            SoundEffectService.shared.play(.click)
            gp.launchCrossOverGame(item)
            return
        }
        guard let recipe = selectedRecipe else { return }
        let profile = gp.profile(for: recipe)
        switch id {
        case "action.setup":
            guard gp.busy == nil else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.text("1-Click Setup")) { k, p in try await k.guidedSetup(progress: p) }
        case "action.createProfile":
            guard gp.busy == nil else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.format("Setting up %@", [recipe.title])) { k, p in
                try k.createProfile(recipeID: recipe.id, progress: p).id
            }
        case "action.battlenet":
            guard gp.busy == nil, let profile else { return }
            SoundEffectService.shared.play(.click)
            let bnInstalled = (try? gp.gameport.battleNet(for: profile.id).isInstalled) == true
            if bnInstalled {
                gp.job(L10n.format("Opening Battle.net (%@)", [recipe.title])) { k, p in
                    _ = try k.openBattleNet(profile.id, progress: p)
                    return L10n.text("Battle.net opened")
                }
            } else {
                gp.job(L10n.text("Installing Battle.net")) { k, p in
                    _ = try await k.battleNet(for: profile.id).install(progress: p)
                    return L10n.text("Battle.net installer launched")
                }
            }
        case "action.play":
            guard gp.busy == nil, let profile else { return }
            SoundEffectService.shared.play(.click)
            gp.launchGame(profile: profile, recipe: recipe)
        case "action.openSteam":
            guard gp.busy == nil, let profile else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.text("Opening Steam")) { k, p in
                _ = try k.openSteam(profile.id, progress: p)
                return L10n.text("Steam opened")
            }
        case "action.stop":
            guard gp.busy == nil, let profile else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.format("Stopping %@", [recipe.title])) { k, _ in
                try k.stop(profile.id)
                return L10n.text("Stopped")
            }
        case "action.benchmark":
            guard gp.busy == nil, let profile else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.format("Lab Benchmark (%@)", [recipe.title])) { k, p in
                let res = try await k.lab(profile.id, seconds: 45, progress: p)
                if let stats = res.steady ?? res.whole {
                    return String(format: "%.0f FPS on %@ (%@)", stats.averageFPS, res.renderer.rawValue, res.verdict.rawValue)
                }
                return L10n.format("Lab finished: %@", [res.verdict.rawValue])
            }
        case let bridgeID where bridgeID.hasPrefix("action.bridge."):
            guard let profile, let appID = recipe.steamAppID else { return }
            SoundEffectService.shared.play(.click)
            if let exe = gp.gameport.steamDepot.downloadedExecutable(appID: appID, preferredName: recipe.title) {
                guard gp.bridgeStatus.isReadyToLaunch && gp.busy == nil else { return }
                gp.launchViaBridge(profile: profile, recipe: recipe, executable: exe)
            } else {
                gp.startSteamDownload(appID: appID, title: recipe.title, origin: .console)
            }
        case "perf.renderer", "perf.scaling", "perf.runner":
            if cycleStageAction(id: id, delta: 1) {
                SoundEffectService.shared.play(.click)
            }
        case "perf.pcores":
            guard let profile else { return }
            SoundEffectService.shared.play(.click)
            let next = !(profile.performanceCores ?? true)
            gp.updateProfile(profile.id) { $0.performanceCores = next }
        case "perf.metalfx":
            guard let profile else { return }
            SoundEffectService.shared.play(.click)
            let next = !(profile.metalFX == true)
            gp.updateProfile(profile.id) { $0.metalFX = next ? true : nil }
        case "perf.x87":
            guard let profile else { return }
            SoundEffectService.shared.play(.click)
            let next = !(profile.x87Acceleration == true)
            gp.updateProfile(profile.id) { $0.x87Acceleration = next ? true : nil }
        case "perf.metalhud":
            guard let profile else { return }
            SoundEffectService.shared.play(.click)
            let next = !profile.metalHUD
            gp.updateProfile(profile.id) { $0.metalHUD = next }
        case "perf.snapshot":
            guard gp.busy == nil, let profile else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.format("Snapshot %@", [profile.id])) { k, _ in try k.snapshot(profile.id).name }
        case "perf.rollback":
            guard gp.busy == nil, let profile, let latest = gp.snapshots(for: profile).first else { return }
            SoundEffectService.shared.play(.click)
            gp.job(L10n.format("Rollback %@", [profile.id])) { k, _ in
                _ = try k.restore(profile.id, snapshot: latest.name)
                return L10n.format("Restored %@", [latest.name])
            }
        case "perf.diagnostic":
            guard let profile else { return }
            SoundEffectService.shared.play(.click)
            let report = gp.gameport.diagnosticReport(profileID: profile.id)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            gp.say(L10n.text("✓ Copied redacted diagnostic report"))
        default:
            break
        }
    }

    private func cycleStageAction(id: String, delta: Int) -> Bool {
        guard let recipe = selectedRecipe, let profile = gp.profile(for: recipe) else { return false }
        switch id {
        case "perf.renderer":
            let all = Renderer.allCases
            let cur = all.firstIndex(of: profile.renderer ?? recipe.renderer) ?? 0
            let next = all[(cur + delta + all.count) % all.count]
            gp.updateProfile(profile.id) { $0.renderer = next }
            return true
        case "perf.scaling":
            let cur = profile.retinaMode == nil ? 0 : (profile.retinaMode == true ? 2 : 1)
            let next = (cur + delta + 3) % 3
            gp.updateProfile(profile.id) { $0.retinaMode = next == 0 ? nil : (next == 2) }
            return true
        case "perf.runner":
            let all = ExecutionRunner.allCases
            let cur = all.firstIndex(of: profile.executionRunner ?? .rosetta) ?? 0
            let next = all[(cur + delta + all.count) % all.count]
            gp.updateProfile(profile.id) { $0.executionRunner = next == .rosetta ? nil : next }
            return true
        default:
            return false
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !hasModalOverlay else { return event }
            if searchFocused || gogIDFocused {
                if event.keyCode == 53 {
                    handleGamepad(.cancel)
                    return nil
                }
                return event
            }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            switch event.keyCode {
            case 126: handleGamepad(.navigateUp)
            case 125: handleGamepad(.navigateDown)
            case 123: handleGamepad(.navigateLeft)
            case 124: handleGamepad(.navigateRight)
            case 36, 76, 49: handleGamepad(.confirm)
            case 53: handleGamepad(.cancel)
            case 12: handleGamepad(.tabPrevious) // Q
            case 14: handleGamepad(.tabNext)     // E
            case 7: handleGamepad(.secondaryAction) // X
            case 16: handleGamepad(.contextAction)  // Y
            default: return event
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: canvas.u(16)) {
            consoleActionButton(
                title: "Back",
                systemImage: "chevron.left",
                focused: false,
                prominent: false
            ) {
                SoundEffectService.shared.play(.back)
                router.back()
            }

            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(L10n.text("Windows Games · GamePort", context: localization))
                    .seleneFont(26, .bold)
                    .foregroundColor(SeleneTheme.ink)
                Text(L10n.format("%lld ready · %lld catalog · %lld engines", [gp.profiles.count, gp.recipes.count, gp.installedEngines.count], context: localization))
                    .seleneFont(14, .regular)
                    .foregroundColor(SeleneTheme.ink60)
            }

            Spacer()

            if gp.installedEngines.isEmpty || gp.steamBase == nil {
                consoleActionButton(
                    title: "1-Click Setup",
                    systemImage: "sparkles",
                    focused: false,
                    prominent: true,
                    enabled: gp.busy == nil
                ) {
                    gp.job(L10n.text("1-Click Setup")) { k, p in try await k.guidedSetup(progress: p) }
                }
            }

            consoleActionButton(
                title: "Add Steam Game…",
                systemImage: "plus",
                focused: false,
                prominent: false
            ) {
                showAddSteam = true
            }

            consoleActionButton(
                title: "Engines & SSD",
                systemImage: "gearshape",
                focused: false,
                prominent: false
            ) {
                router.openSettings(.gamePort)
            }
        }
        .padding(.horizontal, canvas.u(28))
        .padding(.vertical, canvas.u(18))
    }

    // MARK: - Left Catalog Column

    private var leftCatalogColumn: some View {
        VStack(spacing: canvas.u(12)) {
            HStack(spacing: canvas.u(10)) {
                Image(systemName: "magnifyingglass")
                    .seleneFont(16, .medium)
                    .foregroundColor(SeleneTheme.ink60)
                TextField(L10n.format("Search %lld Windows games…", [gp.recipes.count], context: localization), text: $query)
                    .textFieldStyle(.plain)
                    .seleneFont(16, .regular)
                    .foregroundColor(SeleneTheme.ink)
                    .focused($searchFocused)
                    .onSubmit {
                        searchFocused = false
                        focusZone = .list
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .seleneFont(16, .regular)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, canvas.u(14))
            .padding(.vertical, canvas.u(10))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(SeleneTheme.glassLight)
            )
            .seleneRowFocus(focusZone == .search || searchFocused, radius: canvas.u(SeleneTheme.rowRadius))
            .padding(.horizontal, canvas.u(16))
            .padding(.top, canvas.u(14))
            .onTapGesture {
                focusZone = .search
                searchFocused = true
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: canvas.u(8)) {
                    ForEach(FilterTab.allCases) { t in
                        let active = tab == t && query.isEmpty
                        let focused = focusZone == .tabs && tab == t
                        Button {
                            tab = t
                            query = ""
                            stageIndex = 0
                            focusZone = .tabs
                            SoundEffectService.shared.play(.click)
                        } label: {
                            Text(L10n.text(t.rawValue, context: localization))
                                .seleneFont(14, .semibold)
                                .foregroundColor(focused ? SeleneTheme.onFocus : (active ? SeleneTheme.ink : SeleneTheme.ink75))
                                .padding(.horizontal, canvas.u(14))
                                .padding(.vertical, canvas.u(7))
                                .background(
                                    Capsule().fill(
                                        focused ? SeleneTheme.focus
                                            : (active ? SeleneTheme.glassSolid : SeleneTheme.glassLight)
                                    )
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        active && !focused ? SeleneTheme.focus.opacity(0.6) : SeleneTheme.ink15,
                                        lineWidth: max(1, canvas.u(1))
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.horizontal, canvas.u(16))
            }

            ScrollView {
                LazyVStack(spacing: canvas.u(8)) {
                    if tab == .epicGog && query.isEmpty {
                        let allStoreGames = mergedEpicAndGOGGames
                        if allStoreGames.isEmpty {
                            Text(L10n.text("Sign in to Epic or GOG on the right to see your games here.", context: localization))
                                .seleneFont(14, .regular)
                                .foregroundColor(SeleneTheme.ink60)
                                .padding(canvas.u(16))
                        } else {
                            ForEach(Array(allStoreGames.enumerated()), id: \.element.id) { idx, g in
                                let focused = focusZone == .list && storeListIndex == idx
                                Button {
                                    storeListIndex = idx
                                    focusZone = .list
                                    SoundEffectService.shared.play(.click)
                                    if g.isInstalled { gp.launchStorefrontGame(g) }
                                    else if g.store == .epic { gp.downloadEpicGame(g) }
                                } label: {
                                    HStack(spacing: canvas.u(12)) {
                                        Image(systemName: g.isInstalled ? "play.circle.fill" : "arrow.down.circle")
                                            .seleneFont(18, .medium)
                                            .foregroundColor(focused ? SeleneTheme.onFocus : (g.isInstalled ? SeleneTheme.success : SeleneTheme.focus))
                                        VStack(alignment: .leading, spacing: canvas.u(2)) {
                                            Text(g.title)
                                                .seleneFont(16, .medium)
                                                .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink)
                                                .lineLimit(1)
                                            Text("\(g.store.displayName) · \(L10n.text(g.isInstalled ? "Installed" : "Owned", context: localization))")
                                                .seleneFont(13, .regular)
                                                .foregroundColor(focused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.ink60)
                                        }
                                        Spacer()
                                    }
                                    .padding(canvas.u(10))
                                    .background(
                                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                                            .fill(focused ? SeleneTheme.focus : SeleneTheme.glassLight)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else if tab == .crossOver && query.isEmpty {
                        if gp.crossOverGames.isEmpty {
                            Text(L10n.text(
                                gp.crossOverInstallation != nil
                                    ? "CrossOver detected — no Steam/Battle.net/Epic/GOG bottle games found yet."
                                    : "CrossOver.app not installed. PowerKit engines handle everything automatically.",
                                context: localization
                            ))
                            .seleneFont(14, .regular)
                            .foregroundColor(SeleneTheme.ink60)
                            .padding(canvas.u(16))
                        } else {
                            ForEach(Array(gp.crossOverGames.enumerated()), id: \.element.id) { idx, item in
                                let focused = focusZone == .list && crossOverListIndex == idx
                                Button {
                                    crossOverListIndex = idx
                                    focusZone = .list
                                    SoundEffectService.shared.play(.click)
                                    gp.launchCrossOverGame(item)
                                } label: {
                                    HStack(spacing: canvas.u(12)) {
                                        Image(systemName: "shippingbox.fill")
                                            .seleneFont(18, .medium)
                                            .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.untested)
                                        VStack(alignment: .leading, spacing: canvas.u(2)) {
                                            Text(item.title)
                                                .seleneFont(16, .medium)
                                                .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink)
                                                .lineLimit(1)
                                            Text(L10n.format("Bottle: %@", [item.bottleName], context: localization))
                                                .seleneFont(13, .regular)
                                                .foregroundColor(focused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.untested)
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .seleneFont(14, .medium)
                                            .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink75)
                                    }
                                    .padding(canvas.u(10))
                                    .background(
                                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                                            .fill(focused ? SeleneTheme.focus : SeleneTheme.glassLight)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        ForEach(filteredRecipes) { recipe in
                            catalogRow(recipe)
                        }
                    }
                }
                .padding(.horizontal, canvas.u(14))
                .padding(.bottom, canvas.u(18))
            }
        }
    }

    private func catalogRow(_ recipe: Recipe) -> some View {
        let isSelected = selectedRecipe?.id == recipe.id
        let isFocused = focusZone == .list && isSelected
        let hasProfile = gp.profile(for: recipe) != nil
        let fps = recipe.steamAppID.flatMap { gp.communityVerdicts[$0]?.first?.avgFPS }
        return Button {
            selectedRecipeID = recipe.id
            focusZone = .list
            stageIndex = 0
            SoundEffectService.shared.play(.focus)
        } label: {
            HStack(spacing: canvas.u(12)) {
                posterThumb(appID: recipe.steamAppID)
                VStack(alignment: .leading, spacing: canvas.u(3)) {
                    Text(recipe.title)
                        .seleneFont(16, isSelected ? .bold : .medium)
                        .foregroundColor(isFocused ? SeleneTheme.onFocus : SeleneTheme.ink)
                        .lineLimit(1)
                    HStack(spacing: canvas.u(6)) {
                        if hasProfile {
                            Text(L10n.text("Ready", context: localization))
                                .seleneFont(12, .bold)
                                .foregroundColor(isFocused ? SeleneTheme.onFocus : SeleneTheme.success)
                        }
                        Text(recipe.renderer.rawValue.uppercased())
                            .seleneFont(12, .regular, design: .monospaced)
                            .foregroundColor(isFocused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.ink60)
                        if let fps {
                            Text(L10n.format("· %lld FPS", [Int(fps.rounded())], context: localization))
                                .seleneFont(12, .medium)
                                .foregroundColor(isFocused ? SeleneTheme.onFocus : SeleneTheme.focus)
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, canvas.u(12))
            .padding(.vertical, canvas.u(9))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(isFocused ? SeleneTheme.focus : (isSelected ? SeleneTheme.glass : SeleneTheme.glassLight.opacity(0.65)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .strokeBorder(isSelected && !isFocused ? SeleneTheme.focus.opacity(0.55) : .clear, lineWidth: max(1, canvas.u(1.5)))
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func posterThumb(appID: Int?) -> some View {
        if let appID, let url = GamePortConsoleModel.steamPosterURL(appID: appID) {
            AsyncImage(url: url) { phase in
                if let img = phase.image {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else {
                    SeleneTheme.glassLight
                }
            }
            .frame(width: canvas.u(38), height: canvas.u(54))
            .clipShape(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.coverRadius), style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.coverRadius), style: .continuous)
                .fill(SeleneTheme.glassLight)
                .frame(width: canvas.u(38), height: canvas.u(54))
                .overlay(
                    Image(systemName: "gamecontroller")
                        .seleneFont(14, .regular)
                        .foregroundColor(SeleneTheme.ink60)
                )
        }
    }

    // MARK: - Right Stage Column

    @ViewBuilder
    private var rightStageColumn: some View {
        if let recipe = selectedRecipe {
            let profile = gp.profile(for: recipe)
            let evidence = gp.evidence(for: recipe)
            let verdicts = recipe.steamAppID.flatMap { gp.communityVerdicts[$0] } ?? []
            let ac = AntiCheatDB.bundled.entry(for: recipe)

            ScrollView {
                VStack(alignment: .leading, spacing: canvas.u(20)) {
                    heroBanner(recipe: recipe, profile: profile)
                    actionRow(recipe: recipe, profile: profile)

                    if let profile {
                        launchCard(profile: profile, recipe: recipe)
                    }

                    externalBar(recipe: recipe, ac: ac)

                    if let profile, recipe.launch != .battlenet, recipe.steamAppID != nil {
                        bridgeCard(profile: profile, recipe: recipe, ac: ac)
                    }

                    if !gp.crossOverGames.isEmpty {
                        crossOverBottlesStrip
                    }

                    if !gp.storefrontGames.isEmpty {
                        storefrontGamesStrip
                    }

                    // Compatibility + Live RAM-Tier Verdicts
                    VStack(alignment: .leading, spacing: canvas.u(8)) {
                        HStack(spacing: canvas.u(8)) {
                            Image(systemName: evidence.level == .blocked ? "xmark.octagon.fill" : "checkmark.shield.fill")
                                .seleneFont(18, .semibold)
                                .foregroundColor(evidence.level == .blocked ? SeleneTheme.danger : SeleneTheme.success)
                            Text(evidence.title)
                                .seleneFont(18, .semibold)
                                .foregroundColor(SeleneTheme.ink)
                        }
                        if let detail = evidence.detail {
                            Text(detail)
                                .seleneFont(15, .regular)
                                .foregroundColor(SeleneTheme.ink75)
                        }
                        if !verdicts.isEmpty {
                            Divider().overlay(SeleneTheme.ink15)
                            Text(L10n.text("Community RAM-Tier Results", context: localization))
                                .seleneFont(14, .bold)
                                .foregroundColor(SeleneTheme.focus)
                            ForEach(verdicts.prefix(4)) { v in
                                Text("• \(v.summary)")
                                    .seleneFont(14, .regular)
                                    .foregroundColor(SeleneTheme.ink82)
                            }
                        }
                    }
                    .padding(canvas.u(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .fill(SeleneTheme.glassLight)
                    )

                    if let profile {
                        performancePackCard(profile: profile, recipe: recipe)
                    }

                    if !recipe.notes.isEmpty {
                        VStack(alignment: .leading, spacing: canvas.u(6)) {
                            Text(L10n.text("Game Notes", context: localization))
                                .seleneFont(18, .semibold)
                                .foregroundColor(SeleneTheme.ink)
                            ForEach(recipe.notes, id: \.self) { note in
                                Text("• \(note)")
                                    .seleneFont(15, .regular)
                                    .foregroundColor(SeleneTheme.ink75)
                            }
                        }
                        .padding(canvas.u(16))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                    }
                }
                .padding(canvas.u(28))
            }
        } else {
            VStack(spacing: canvas.u(14)) {
                Image(systemName: "desktopcomputer")
                    .seleneFont(40, .regular)
                    .foregroundColor(SeleneTheme.ink60)
                Text(L10n.text("Select any Windows game to configure or play", context: localization))
                    .seleneFont(18, .regular)
                    .foregroundColor(SeleneTheme.ink75)
            }
        }
    }

    private func heroBanner(recipe: Recipe, profile: Profile?) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let appID = recipe.steamAppID, let url = GamePortConsoleModel.steamHeroURL(appID: appID) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        SeleneTheme.glassLight
                    }
                }
                .frame(height: canvas.u(210))
                .clipped()
                .overlay(SeleneTheme.heroBottomScrim)
            } else {
                SeleneTheme.glassLight.frame(height: canvas.u(140))
            }
            VStack(alignment: .leading, spacing: canvas.u(5)) {
                Text(recipe.title)
                    .seleneFont(34, .bold)
                    .foregroundColor(SeleneTheme.ink)
                HStack(spacing: canvas.u(10)) {
                    if let appID = recipe.steamAppID {
                        Text(L10n.format("Steam %lld", [appID], context: localization))
                            .seleneFont(14, .regular, design: .monospaced)
                            .foregroundColor(SeleneTheme.ink82)
                    }
                    Text(L10n.format("Renderer: %@", [(profile?.renderer ?? recipe.renderer).displayName], context: localization))
                        .seleneFont(14, .medium)
                        .foregroundColor(SeleneTheme.ink82)
                    if let profile {
                        Text(L10n.format("· Engine: %@", [profile.engineID], context: localization))
                            .seleneFont(14, .regular, design: .monospaced)
                            .foregroundColor(SeleneTheme.focus)
                    }
                }
            }
            .padding(canvas.u(20))
        }
        .clipShape(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
    }

    @ViewBuilder
    private func actionRow(recipe: Recipe, profile: Profile?) -> some View {
        HStack(spacing: canvas.u(12)) {
            if gp.installedEngines.isEmpty {
                consoleActionButton(
                    title: "Set up GamePort first",
                    systemImage: "sparkles",
                    focused: focusedStageID == "action.setup",
                    prominent: true,
                    enabled: gp.busy == nil
                ) {
                    activateStageAction(id: "action.setup")
                }
            } else if let profile {
                if recipe.launch == .battlenet {
                    let bnInstalled = (try? gp.gameport.battleNet(for: profile.id).isInstalled) == true
                    consoleActionButton(
                        title: bnInstalled ? "Open Battle.net" : "Install Battle.net",
                        systemImage: bnInstalled ? "play.fill" : "arrow.down.circle.fill",
                        focused: focusedStageID == "action.battlenet",
                        prominent: true,
                        enabled: gp.busy == nil
                    ) {
                        activateStageAction(id: "action.battlenet")
                    }
                } else {
                    consoleActionButton(
                        title: "Play",
                        systemImage: "play.fill",
                        focused: focusedStageID == "action.play",
                        prominent: true,
                        enabled: gp.busy == nil
                    ) {
                        activateStageAction(id: "action.play")
                    }

                    consoleActionButton(
                        title: "Open Steam",
                        systemImage: "arrow.down.circle",
                        focused: focusedStageID == "action.openSteam",
                        prominent: false,
                        enabled: gp.busy == nil
                    ) {
                        activateStageAction(id: "action.openSteam")
                    }
                }

                consoleActionButton(
                    title: "Stop",
                    systemImage: "stop.fill",
                    focused: focusedStageID == "action.stop",
                    prominent: false,
                    enabled: gp.busy == nil
                ) {
                    activateStageAction(id: "action.stop")
                }

                if recipe.steamAppID != nil {
                    consoleActionButton(
                        title: "Benchmark FPS",
                        systemImage: "gauge.with.dots.needle.67percent",
                        focused: focusedStageID == "action.benchmark",
                        prominent: false,
                        enabled: gp.busy == nil
                    ) {
                        activateStageAction(id: "action.benchmark")
                    }
                }
            } else {
                consoleActionButton(
                    title: "Set up Windows Environment",
                    systemImage: "plus.circle.fill",
                    focused: focusedStageID == "action.createProfile",
                    prominent: true,
                    enabled: gp.busy == nil
                ) {
                    activateStageAction(id: "action.createProfile")
                }
            }
        }
    }

    @ViewBuilder
    private func launchCard(profile: Profile, recipe: Recipe) -> some View {
        switch gp.launchState {
        case .startingSteam(let id) where id == profile.id:
            HStack(spacing: canvas.u(10)) {
                ProgressView().controlSize(.small)
                Text(L10n.text("Starting Windows Steam…", context: localization))
                    .seleneFont(16, .medium)
                    .foregroundColor(SeleneTheme.ink)
            }
            .padding(canvas.u(14))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(SeleneTheme.focus.opacity(0.18))
            )
        case .waitingForGame(let id, let title) where id == profile.id:
            HStack(spacing: canvas.u(10)) {
                ProgressView().controlSize(.small)
                Text(L10n.format("Launching %@…", [title], context: localization))
                    .seleneFont(16, .medium)
                    .foregroundColor(SeleneTheme.ink)
            }
            .padding(canvas.u(14))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(SeleneTheme.focus.opacity(0.18))
            )
        case .preparing(let id, _) where id == profile.id:
            GameLaunchStatusPanel(profile: profile, recipe: recipe)
        case .running(let id, let sec, let fps) where id == profile.id:
            HStack(spacing: canvas.u(10)) {
                Image(systemName: "play.circle.fill")
                    .seleneFont(18, .semibold)
                    .foregroundColor(SeleneTheme.success)
                if let fps {
                    Text(L10n.format("Running (%llds) · %lld FPS", [sec, Int(fps.rounded())], context: localization))
                        .seleneFont(16, .medium)
                        .foregroundColor(SeleneTheme.ink)
                } else {
                    Text(L10n.format("Running (%llds)", [sec], context: localization))
                        .seleneFont(16, .medium)
                        .foregroundColor(SeleneTheme.ink)
                }
            }
            .padding(canvas.u(14))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(SeleneTheme.success.opacity(0.18))
            )
        case .needsAttention(let id, let diagnosis) where id == profile.id:
            VStack(alignment: .leading, spacing: canvas.u(12)) {
                Label(diagnosis.headline, systemImage: "wrench.and.screwdriver.fill")
                    .seleneFont(18, .semibold)
                    .foregroundColor(SeleneTheme.untested)
                Text(diagnosis.explanation)
                    .seleneFont(15, .regular)
                    .foregroundColor(SeleneTheme.ink82)
                ForEach(diagnosis.actions) { action in
                    HStack(spacing: canvas.u(12)) {
                        VStack(alignment: .leading, spacing: canvas.u(2)) {
                            Text(action.title)
                                .seleneFont(15, .bold)
                                .foregroundColor(SeleneTheme.ink)
                            Text(action.detail)
                                .seleneFont(13, .regular)
                                .foregroundColor(SeleneTheme.ink75)
                        }
                        Spacer()
                        consoleActionButton(title: "Fix & Retry", focused: false, prominent: true, compact: true) {
                            gp.applyRecovery(action, to: profile, recipe: recipe, retry: true)
                        }
                    }
                }
                HStack(spacing: canvas.u(10)) {
                    consoleActionButton(title: "Copy Diagnostic Report", focused: false, prominent: false, compact: true) {
                        let report = gp.gameport.diagnosticReport(profileID: profile.id, diagnosis: diagnosis)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        gp.say(L10n.text("✓ Copied redacted diagnostic report"))
                    }
                    Spacer()
                    consoleActionButton(title: "Dismiss", focused: false, prominent: false, compact: true) {
                        gp.launchState = .idle
                    }
                }
            }
            .padding(canvas.u(16))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                    .fill(SeleneTheme.untested.opacity(0.16))
            )
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func externalBar(recipe: Recipe, ac: AntiCheatEntry?) -> some View {
        let showObelisk = ExternalEnvironment.suggestsObelisk(for: ac)
        let showSiliconium = ExternalEnvironment.suggestsSiliconium(steamAppID: recipe.steamAppID)
        let macGame = recipe.steamAppID.flatMap { gp.externalEnv.macSteamGame(appID: $0) }
        let cxBottle = recipe.steamAppID.flatMap { gp.externalEnv.crossoverBottle(containingAppID: $0) }

        if showObelisk || showSiliconium || macGame != nil || cxBottle != nil {
            VStack(alignment: .leading, spacing: canvas.u(10)) {
                if showObelisk {
                    HStack {
                        Label(
                            L10n.format("Linux-supported anti-cheat (%@): can also run via Obelisk.", [ac?.antiCheats.joined(separator: ", ") ?? "EAC/BattlEye"], context: localization),
                            systemImage: "shield.lefthalf.filled"
                        )
                        .seleneFont(14, .regular)
                        .foregroundColor(SeleneTheme.ink82)
                        Spacer()
                        if let app = gp.externalEnv.obeliskApp {
                            consoleActionButton(title: "Run with Obelisk", focused: false, prominent: false, compact: true) {
                                NSWorkspace.shared.open(app)
                            }
                        } else if let url = URL(string: ExternalEnvironment.obeliskWebsite) {
                            consoleActionButton(title: "Get Obelisk…", focused: false, prominent: false, compact: true) {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                if showSiliconium {
                    HStack {
                        Label(
                            L10n.text("Also supported by Siliconium (Plutonium / IW4X / CoD4X / BOIII).", context: localization),
                            systemImage: "bolt.circle.fill"
                        )
                        .seleneFont(14, .regular)
                        .foregroundColor(SeleneTheme.ink82)
                        Spacer()
                        if let app = gp.externalEnv.siliconiumApp {
                            consoleActionButton(title: "Run with Siliconium", focused: false, prominent: false, compact: true) {
                                NSWorkspace.shared.open(app)
                            }
                        } else if let url = URL(string: ExternalEnvironment.siliconiumWebsite) {
                            consoleActionButton(title: "Get Siliconium…", focused: false, prominent: false, compact: true) {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                if let macGame, let url = URL(string: "steam://rungameid/\(macGame.appID)") {
                    HStack {
                        Label(L10n.text("Installed in Mac Steam.", context: localization), systemImage: "desktopcomputer")
                            .seleneFont(14, .regular)
                            .foregroundColor(SeleneTheme.ink82)
                        Spacer()
                        consoleActionButton(title: "Play in Mac Steam", focused: false, prominent: false, compact: true) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if let cxBottle, let appID = recipe.steamAppID, gp.externalEnv.crossoverApp != nil {
                    HStack {
                        Label(
                            L10n.format("Installed in CrossOver bottle \"%@\".", [cxBottle.name], context: localization),
                            systemImage: "shippingbox"
                        )
                        .seleneFont(14, .regular)
                        .foregroundColor(SeleneTheme.ink82)
                        Spacer()
                        consoleActionButton(title: "1-Click Play via CrossOver", focused: false, prominent: false, compact: true) {
                            gp.launchCrossOverGame(CrossOverBottleLaunchItem(
                                bottleName: cxBottle.name,
                                bottlePath: cxBottle.path,
                                title: recipe.title,
                                kind: .steam(appID: appID)
                            ))
                        }
                    }
                }
            }
            .padding(canvas.u(14))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                    .fill(SeleneTheme.glassLight)
            )
        }
    }

    @ViewBuilder
    private func bridgeCard(profile: Profile, recipe: Recipe, ac: AntiCheatEntry?) -> some View {
        if let appID = recipe.steamAppID, gp.bridgeStatus.overlayInstalled {
            let vac = SteamBridge.vacDecision(for: ac)
            let downloadedExe = gp.gameport.steamDepot.downloadedExecutable(appID: appID, preferredName: recipe.title)
            let bridgeActionID = "action.bridge.\(appID)"
            VStack(alignment: .leading, spacing: canvas.u(8)) {
                HStack(spacing: canvas.u(10)) {
                    Label(L10n.text("Zero Windows Steam (GamePort Bridge)", context: localization), systemImage: "bolt.horizontal.circle.fill")
                        .seleneFont(16, .bold)
                        .foregroundColor(SeleneTheme.focus)
                    Spacer()
                    if case .blocked = vac {
                        Text(L10n.text("VAC game · use Windows Steam", context: localization))
                            .seleneFont(13, .medium)
                            .foregroundColor(SeleneTheme.untested)
                    } else if let exe = downloadedExe {
                        consoleActionButton(
                            title: "Play via Bridge",
                            focused: focusedStageID == bridgeActionID,
                            prominent: true,
                            compact: true,
                            enabled: gp.bridgeStatus.isReadyToLaunch && gp.busy == nil
                        ) {
                            gp.launchViaBridge(profile: profile, recipe: recipe, executable: exe)
                        }
                    } else {
                        let active = gp.steamDownload?.appID == appID && gp.steamDownload?.isActive == true
                        consoleActionButton(
                            title: active ? "Show Download" : "Download Game",
                            focused: focusedStageID == bridgeActionID,
                            prominent: false,
                            compact: true
                        ) {
                            gp.startSteamDownload(appID: appID, title: recipe.title, origin: .console)
                        }
                    }
                }
                if case .allowed = vac {
                    let detailText: String = {
                        if let exe = downloadedExe {
                            let status = gp.bridgeStatus.isReadyToLaunch
                                ? L10n.text("Connected to native Mac Steam.", context: localization)
                                : L10n.text("Install & run native Mac Steam.app to launch.", context: localization)
                            return L10n.format("Depot ready (%@). %@", [exe.lastPathComponent, status], context: localization)
                        }
                        return L10n.text("Downloads the Windows game in-app (sign in once with the Steam Mobile App QR code) without running Windows Steam.", context: localization)
                    }()
                    Text(detailText)
                        .seleneFont(14, .regular)
                        .foregroundColor(SeleneTheme.ink75)
                }
            }
            .padding(canvas.u(14))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                    .fill(SeleneTheme.focus.opacity(0.12))
            )
        }
    }

    private var crossOverBottlesStrip: some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            Label(
                L10n.format("1-Click CrossOver Bottle Games (%lld)", [gp.crossOverGames.count], context: localization),
                systemImage: "shippingbox.fill"
            )
            .seleneFont(14, .bold)
            .foregroundColor(SeleneTheme.untested)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: canvas.u(10)) {
                    ForEach(gp.crossOverGames.prefix(12)) { item in
                        Button {
                            gp.launchCrossOverGame(item)
                        } label: {
                            HStack(spacing: canvas.u(6)) {
                                Image(systemName: "play.fill").seleneFont(12, .medium)
                                Text(item.title).seleneFont(14, .semibold).lineLimit(1)
                                Text("· \(item.bottleName)").seleneFont(12, .regular).foregroundColor(SeleneTheme.ink75)
                            }
                            .padding(.horizontal, canvas.u(12))
                            .padding(.vertical, canvas.u(7))
                            .background(Capsule().fill(SeleneTheme.untested.opacity(0.18)))
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(SeleneTheme.ink)
                    }
                }
            }
        }
        .padding(canvas.u(14))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .fill(SeleneTheme.glassLight)
        )
    }

    private var mergedEpicAndGOGGames: [StorefrontGame] {
        var combined = gp.epicLibrary
        let epicIDs = Set(combined.map(\.id))
        for g in gp.storefrontGames where !epicIDs.contains(g.id) {
            combined.append(g)
        }
        return combined.sorted {
            if $0.isInstalled != $1.isInstalled { return $0.isInstalled }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private var epicGogStage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: canvas.u(20)) {
                Text(L10n.text("Epic Games, GOG & Heroic", context: localization))
                    .seleneFont(32, .bold)
                    .foregroundColor(SeleneTheme.ink)
                Text(L10n.text("Download Windows games natively at full macOS speed and launch straight on CrossOver.app (0 MB) or GamePort PowerKit — zero Epic Games Launcher or GOG Galaxy in RAM.", context: localization))
                    .seleneFont(16, .regular)
                    .foregroundColor(SeleneTheme.ink75)

                HStack(spacing: canvas.u(14)) {
                    // Epic Games card
                    VStack(alignment: .leading, spacing: canvas.u(10)) {
                        Label(
                            L10n.format("Epic Games (legendary %@)", [EpicStorefront.version], context: localization),
                            systemImage: "gamecontroller.fill"
                        )
                        .seleneFont(18, .semibold)
                        .foregroundColor(SeleneTheme.focus)
                        Text(epicStatusText)
                            .seleneFont(14, .regular)
                            .foregroundColor(SeleneTheme.ink75)
                        HStack(spacing: canvas.u(10)) {
                            if !gp.epicInstalled {
                                consoleActionButton(
                                    title: "Install legendary",
                                    focused: focusedStageID == "epic.primary",
                                    prominent: true,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "epic.primary") }
                            } else if !gp.epicSignedIn {
                                consoleActionButton(
                                    title: "Sign In to Epic",
                                    focused: focusedStageID == "epic.primary",
                                    prominent: true,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "epic.primary") }
                            } else {
                                consoleActionButton(
                                    title: "Refresh Library",
                                    focused: focusedStageID == "epic.primary",
                                    prominent: false,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "epic.primary") }
                                consoleActionButton(
                                    title: "Sign Out",
                                    focused: focusedStageID == "epic.signout",
                                    prominent: false,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "epic.signout") }
                            }
                        }
                    }
                    .padding(canvas.u(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .fill(SeleneTheme.glassLight)
                    )

                    // GOG card
                    VStack(alignment: .leading, spacing: canvas.u(10)) {
                        Label(
                            L10n.format("GOG (gogdl %@ · DRM-Free)", [GOGStorefront.version], context: localization),
                            systemImage: "opticaldisc.fill"
                        )
                        .seleneFont(18, .semibold)
                        .foregroundColor(SeleneTheme.focus)
                        Text(gogStatusText)
                            .seleneFont(14, .regular)
                            .foregroundColor(SeleneTheme.ink75)
                        HStack(spacing: canvas.u(10)) {
                            if !gp.gogInstalled {
                                consoleActionButton(
                                    title: "Install gogdl",
                                    focused: focusedStageID == "gog.primary",
                                    prominent: true,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "gog.primary") }
                            } else if !gp.gogSignedIn {
                                consoleActionButton(
                                    title: "Sign In to GOG",
                                    focused: focusedStageID == "gog.primary",
                                    prominent: true,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "gog.primary") }
                            } else {
                                TextField(L10n.text("GOG Game ID", context: localization), text: $gogDownloadID)
                                    .textFieldStyle(.plain)
                                    .seleneFont(14, .regular, design: .monospaced)
                                    .foregroundColor(SeleneTheme.ink)
                                    .focused($gogIDFocused)
                                    .padding(.horizontal, canvas.u(10))
                                    .padding(.vertical, canvas.u(7))
                                    .frame(maxWidth: canvas.u(150))
                                    .background(
                                        RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous)
                                            .fill(SeleneTheme.glass)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous)
                                            .strokeBorder(gogIDFocused ? SeleneTheme.focus : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                                    )
                                consoleActionButton(
                                    title: "Download",
                                    focused: focusedStageID == "gog.primary",
                                    prominent: true,
                                    compact: true,
                                    enabled: gp.busy == nil && !gogDownloadID.trimmingCharacters(in: .whitespaces).isEmpty
                                ) { activateStageAction(id: "gog.primary") }
                                consoleActionButton(
                                    title: "Sign Out",
                                    focused: focusedStageID == "gog.signout",
                                    prominent: false,
                                    compact: true,
                                    enabled: gp.busy == nil
                                ) { activateStageAction(id: "gog.signout") }
                            }
                        }
                    }
                    .padding(canvas.u(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .fill(SeleneTheme.glassLight)
                    )
                }

                let games = mergedEpicAndGOGGames
                if !games.isEmpty {
                    Text(L10n.format("Your Epic, GOG & Heroic Library (%lld)", [games.count], context: localization))
                        .seleneFont(18, .semibold)
                        .foregroundColor(SeleneTheme.ink)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: canvas.u(230)), spacing: canvas.u(14))], spacing: canvas.u(14)) {
                        ForEach(games) { game in
                            let actionID = "store.\(game.id)"
                            let focused = focusedStageID == actionID
                            VStack(alignment: .leading, spacing: canvas.u(8)) {
                                if let url = game.artworkURL {
                                    AsyncImage(url: url) { phase in
                                        if let img = phase.image { img.resizable().aspectRatio(contentMode: .fill) }
                                        else { SeleneTheme.glass }
                                    }
                                    .frame(height: canvas.u(120))
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous))
                                }
                                Text(game.title)
                                    .seleneFont(16, .bold)
                                    .foregroundColor(SeleneTheme.ink)
                                    .lineLimit(1)
                                Text(game.store.displayName)
                                    .seleneFont(13, .regular)
                                    .foregroundColor(SeleneTheme.ink60)
                                HStack {
                                    if game.isInstalled {
                                        consoleActionButton(
                                            title: "Play",
                                            systemImage: "play.fill",
                                            focused: focused,
                                            prominent: true,
                                            compact: true,
                                            fullWidth: true,
                                            enabled: gp.busy == nil
                                        ) { gp.launchStorefrontGame(game) }
                                    } else if game.store == .epic {
                                        consoleActionButton(
                                            title: "Download",
                                            systemImage: "arrow.down.circle",
                                            focused: focused,
                                            prominent: false,
                                            compact: true,
                                            fullWidth: true,
                                            enabled: gp.busy == nil
                                        ) { gp.downloadEpicGame(game) }
                                    }
                                }
                            }
                            .padding(canvas.u(12))
                            .background(
                                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                    .fill(SeleneTheme.glassLight)
                            )
                            .seleneRowFocus(focused, radius: canvas.u(SeleneTheme.contentRadius))
                        }
                    }
                }
            }
            .padding(canvas.u(28))
        }
    }

    private var epicStatusText: String {
        if gp.epicSignedIn {
            if let acct = gp.epicAccount {
                return L10n.format("Connected as %@ · %lld Windows titles", [acct, gp.epicLibrary.count], context: localization)
            }
            return L10n.format("Connected · %lld Windows titles", [gp.epicLibrary.count], context: localization)
        }
        return L10n.text(gp.epicInstalled ? "Installed · Ready to sign in" : "Native arm64 binary · 13.5 MB", context: localization)
    }

    private var gogStatusText: String {
        if gp.gogSignedIn {
            return L10n.text("Connected · DRM-free native downloads", context: localization)
        }
        return L10n.text(gp.gogInstalled ? "Installed · Ready to sign in" : "Native arm64 binary · 11.1 MB", context: localization)
    }

    private var crossOverStage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: canvas.u(20)) {
                Text(L10n.text("CrossOver Mode (0 MB Engine & 1-Click Bottles)", context: localization))
                    .seleneFont(32, .bold)
                    .foregroundColor(SeleneTheme.ink)
                if let cx = gp.crossOverInstallation {
                    HStack(spacing: canvas.u(14)) {
                        Image(systemName: "checkmark.seal.fill")
                            .seleneFont(26, .semibold)
                            .foregroundColor(SeleneTheme.success)
                        VStack(alignment: .leading, spacing: canvas.u(3)) {
                            Text(L10n.format("CrossOver %@ connected at %@", [cx.version ?? "", cx.appURL.path], context: localization))
                                .seleneFont(18, .semibold)
                                .foregroundColor(SeleneTheme.ink)
                            Text(L10n.text("Available as a 0 MB system engine for all PowerKit, Epic, GOG & Steam Bridge games — plus 1-click bottle launch below.", context: localization))
                                .seleneFont(14, .regular)
                                .foregroundColor(SeleneTheme.ink75)
                        }
                    }
                    .padding(canvas.u(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .fill(SeleneTheme.success.opacity(0.14))
                    )
                } else {
                    HStack(spacing: canvas.u(14)) {
                        Image(systemName: "sparkles")
                            .seleneFont(26, .semibold)
                            .foregroundColor(SeleneTheme.focus)
                        VStack(alignment: .leading, spacing: canvas.u(3)) {
                            Text(L10n.text("CrossOver.app not installed — GamePort PowerKit is active", context: localization))
                                .seleneFont(18, .semibold)
                                .foregroundColor(SeleneTheme.ink)
                            Text(L10n.text("You don't need CrossOver! GamePort PowerKit runs your games with free built-in engines, DXMT/DXVK/D3DMetal, and APFS snapshots.", context: localization))
                                .seleneFont(14, .regular)
                                .foregroundColor(SeleneTheme.ink75)
                        }
                    }
                    .padding(canvas.u(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .fill(SeleneTheme.focus.opacity(0.12))
                    )
                }

                if !gp.crossOverGames.isEmpty {
                    Text(L10n.format("Discovered CrossOver Bottle Games (%lld)", [gp.crossOverGames.count], context: localization))
                        .seleneFont(18, .semibold)
                        .foregroundColor(SeleneTheme.ink)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: canvas.u(230)), spacing: canvas.u(14))], spacing: canvas.u(14)) {
                        ForEach(gp.crossOverGames) { item in
                            let focused = focusedStageID == "cx.\(item.id)"
                            VStack(alignment: .leading, spacing: canvas.u(8)) {
                                if case .steam(let appID) = item.kind, let url = GamePortConsoleModel.steamHeroURL(appID: appID) {
                                    AsyncImage(url: url) { phase in
                                        if let img = phase.image { img.resizable().aspectRatio(contentMode: .fill) }
                                        else { SeleneTheme.untested.opacity(0.14) }
                                    }
                                    .frame(height: canvas.u(105))
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous))
                                }
                                Text(item.title)
                                    .seleneFont(16, .bold)
                                    .foregroundColor(SeleneTheme.ink)
                                    .lineLimit(1)
                                Text(L10n.format("Bottle: %@", [item.bottleName], context: localization))
                                    .seleneFont(13, .regular)
                                    .foregroundColor(SeleneTheme.untested)
                                consoleActionButton(
                                    title: "1-Click Play",
                                    systemImage: "play.fill",
                                    focused: focused,
                                    prominent: true,
                                    compact: true,
                                    fullWidth: true
                                ) {
                                    gp.launchCrossOverGame(item)
                                }
                            }
                            .padding(canvas.u(12))
                            .background(
                                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                    .fill(SeleneTheme.untested.opacity(0.10))
                            )
                            .seleneRowFocus(focused, radius: canvas.u(SeleneTheme.contentRadius))
                        }
                    }
                }
            }
            .padding(canvas.u(28))
        }
    }

    private var storefrontGamesStrip: some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            Label(
                L10n.format("1-Click Epic / GOG / Heroic Games (%lld)", [gp.storefrontGames.count], context: localization),
                systemImage: "gamecontroller.fill"
            )
            .seleneFont(14, .bold)
            .foregroundColor(SeleneTheme.focus)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: canvas.u(10)) {
                    ForEach(gp.storefrontGames.prefix(12)) { game in
                        Button {
                            gp.launchStorefrontGame(game)
                        } label: {
                            HStack(spacing: canvas.u(6)) {
                                Image(systemName: "play.fill").seleneFont(12, .medium)
                                Text(game.title).seleneFont(14, .semibold).lineLimit(1)
                                Text("· \(game.store.displayName)").seleneFont(12, .regular).foregroundColor(SeleneTheme.ink75)
                            }
                            .padding(.horizontal, canvas.u(12))
                            .padding(.vertical, canvas.u(7))
                            .background(Capsule().fill(SeleneTheme.focus.opacity(0.18)))
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(SeleneTheme.ink)
                    }
                }
            }
        }
        .padding(canvas.u(14))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .fill(SeleneTheme.glassLight)
        )
    }

    private func performancePackCard(profile: Profile, recipe: Recipe) -> some View {
        let snaps = gp.snapshots(for: profile)
        let scalingLabel: String = {
            if profile.retinaMode == nil { return L10n.text("Auto", context: localization) }
            return L10n.text(profile.retinaMode == true ? "Retina HiDPI" : "1× Native (Faster)", context: localization)
        }()

        return VStack(alignment: .leading, spacing: canvas.u(14)) {
            Text(L10n.text("Apple Silicon Performance Pack & Safety Net", context: localization))
                .seleneFont(18, .semibold)
                .foregroundColor(SeleneTheme.ink)

            HStack(spacing: canvas.u(12)) {
                perfCycleTile(
                    label: "Renderer",
                    value: (profile.renderer ?? recipe.renderer).rawValue.uppercased(),
                    focused: focusedStageID == "perf.renderer"
                ) { activateStageAction(id: "perf.renderer") }

                perfCycleTile(
                    label: "Scaling",
                    value: scalingLabel,
                    focused: focusedStageID == "perf.scaling"
                ) { activateStageAction(id: "perf.scaling") }

                perfCycleTile(
                    label: "Runner",
                    value: (profile.executionRunner ?? .rosetta).rawValue,
                    focused: focusedStageID == "perf.runner"
                ) { activateStageAction(id: "perf.runner") }
            }

            HStack(spacing: canvas.u(12)) {
                perfToggleChip(
                    title: "P-Cores",
                    isOn: profile.performanceCores ?? true,
                    focused: focusedStageID == "perf.pcores"
                ) { activateStageAction(id: "perf.pcores") }

                perfToggleChip(
                    title: "MetalFX",
                    isOn: profile.metalFX == true,
                    focused: focusedStageID == "perf.metalfx"
                ) { activateStageAction(id: "perf.metalfx") }

                perfToggleChip(
                    title: "x87sidecar",
                    isOn: profile.x87Acceleration == true,
                    focused: focusedStageID == "perf.x87"
                ) { activateStageAction(id: "perf.x87") }

                perfToggleChip(
                    title: "Metal HUD",
                    isOn: profile.metalHUD,
                    focused: focusedStageID == "perf.metalhud"
                ) { activateStageAction(id: "perf.metalhud") }
            }

            Divider().overlay(SeleneTheme.ink15)

            HStack(spacing: canvas.u(10)) {
                Text(L10n.format("APFS Snapshots (%lld)", [snaps.count], context: localization))
                    .seleneFont(15, .bold)
                    .foregroundColor(SeleneTheme.ink)
                Spacer()
                consoleActionButton(
                    title: "Snapshot Now",
                    focused: focusedStageID == "perf.snapshot",
                    prominent: false,
                    compact: true,
                    enabled: gp.busy == nil
                ) { activateStageAction(id: "perf.snapshot") }

                if let latest = snaps.first {
                    consoleActionButton(
                        title: L10n.format("Rollback to %@", [latest.name], context: localization),
                        focused: focusedStageID == "perf.rollback",
                        prominent: false,
                        compact: true,
                        enabled: gp.busy == nil,
                        verbatimTitle: true
                    ) { activateStageAction(id: "perf.rollback") }
                }

                consoleActionButton(
                    title: "Copy Diagnostic Report",
                    focused: focusedStageID == "perf.diagnostic",
                    prominent: false,
                    compact: true
                ) { activateStageAction(id: "perf.diagnostic") }
            }
        }
        .padding(canvas.u(16))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .fill(SeleneTheme.glassLight)
        )
    }

    // MARK: - Selene Controls

    private func consoleActionButton(
        title: String,
        systemImage: String? = nil,
        focused: Bool,
        prominent: Bool,
        compact: Bool = false,
        fullWidth: Bool = false,
        enabled: Bool = true,
        verbatimTitle: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let solid = (focused || prominent) && enabled
        let labelText = verbatimTitle ? title : L10n.text(title, context: localization)
        return Button(action: action) {
            HStack(spacing: canvas.u(7)) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .seleneFont(compact ? 13 : 15, .semibold)
                }
                Text(labelText)
                    .seleneFont(compact ? 14 : 16, .semibold)
                    .lineLimit(1)
            }
            .foregroundColor(solid ? SeleneTheme.onFocus : (enabled ? SeleneTheme.ink : SeleneTheme.ink60))
            .padding(.horizontal, canvas.u(compact ? 14 : 18))
            .padding(.vertical, canvas.u(compact ? 8 : 11))
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                Capsule().fill(
                    focused && enabled ? SeleneTheme.focus
                        : (prominent && enabled ? SeleneTheme.focus.opacity(0.85) : SeleneTheme.glass)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    focused ? SeleneTheme.focus : SeleneTheme.ink15,
                    lineWidth: max(1, canvas.u(focused ? 2 : 1))
                )
            )
            .shadow(color: focused && enabled ? SeleneTheme.focusGlow : .clear, radius: canvas.u(14))
            .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
            .animation(SeleneTheme.quick, value: focused)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func perfCycleTile(
        label: String,
        value: String,
        focused: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: canvas.u(4)) {
                Text(L10n.text(label, context: localization))
                    .seleneFont(12, .medium)
                    .foregroundColor(focused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.ink60)
                HStack(spacing: canvas.u(6)) {
                    Text(value)
                        .seleneFont(15, .semibold)
                        .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.left.chevron.right")
                        .seleneFont(11, .medium)
                        .foregroundColor(focused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.ink60)
                }
            }
            .padding(.horizontal, canvas.u(12))
            .padding(.vertical, canvas.u(9))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(focused ? SeleneTheme.focus : SeleneTheme.glass)
            )
        }
        .buttonStyle(.plain)
    }

    private func perfToggleChip(
        title: String,
        isOn: Bool,
        focused: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: canvas.u(8)) {
                Text(L10n.text(title, context: localization))
                    .seleneFont(14, .medium)
                    .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink)
                SeleneSwitch(isOn: isOn, focused: focused)
            }
            .padding(.horizontal, canvas.u(12))
            .padding(.vertical, canvas.u(8))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                    .fill(focused ? SeleneTheme.focus : SeleneTheme.glass)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Add Any Steam Game Selene Overlay

private struct WindowsAddSteamOverlay: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.nxAppLocale) private var localization
    @ObservedObject var gp = GamePortConsoleModel.shared

    let onClose: () -> Void
    let onAdded: (Recipe) -> Void

    @State private var steamSearch = ""
    @State private var steamResults: [SteamStore.SearchResult] = []
    @State private var searchingSteam = false
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: close)

            VStack(alignment: .leading, spacing: canvas.u(16)) {
                Text(L10n.text("Add Any Steam Windows Game", context: localization))
                    .seleneFont(26, .bold)
                    .foregroundColor(SeleneTheme.ink)

                HStack(spacing: canvas.u(10)) {
                    TextField(L10n.text("Search Steam Store or paste App ID / URL…", context: localization), text: $steamSearch)
                        .textFieldStyle(.plain)
                        .seleneFont(16, .regular)
                        .foregroundColor(SeleneTheme.ink)
                        .focused($searchFocused)
                        .onSubmit { runSteamSearch() }
                        .padding(.horizontal, canvas.u(14))
                        .padding(.vertical, canvas.u(11))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                                .strokeBorder(searchFocused ? SeleneTheme.focus : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                        )

                    SelenePillButton(
                        title: "Search",
                        minWidth: 120,
                        height: 46,
                        horizontalPadding: 20,
                        focused: false,
                        enabled: !searchingSteam
                    ) {
                        runSteamSearch()
                    }
                }

                if searchingSteam {
                    HStack(spacing: canvas.u(10)) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Searching Steam…", context: localization))
                            .seleneFont(15, .regular)
                            .foregroundColor(SeleneTheme.ink75)
                    }
                }

                ScrollView {
                    LazyVStack(spacing: canvas.u(8)) {
                        ForEach(Array(steamResults.enumerated()), id: \.element.id) { idx, item in
                            let focused = !searchFocused && selectedIndex == idx
                            HStack(spacing: canvas.u(12)) {
                                VStack(alignment: .leading, spacing: canvas.u(2)) {
                                    Text(item.name)
                                        .seleneFont(17, .semibold)
                                        .foregroundColor(SeleneTheme.ink)
                                        .lineLimit(1)
                                    Text(L10n.format("Steam App ID: %lld", [item.id], context: localization))
                                        .seleneFont(13, .regular, design: .monospaced)
                                        .foregroundColor(SeleneTheme.ink60)
                                }
                                Spacer()
                                SelenePillButton(
                                    title: "Add",
                                    minWidth: 96,
                                    height: 40,
                                    horizontalPadding: 18,
                                    focused: focused
                                ) {
                                    add(item)
                                }
                            }
                            .padding(.horizontal, canvas.u(14))
                            .padding(.vertical, canvas.u(10))
                            .background(
                                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.rowRadius), style: .continuous)
                                    .fill(SeleneTheme.glassLight)
                            )
                            .seleneRowFocus(focused, radius: canvas.u(SeleneTheme.rowRadius))
                        }
                    }
                }
                .frame(maxHeight: canvas.u(260))

                HStack {
                    Spacer()
                    SelenePillButton(
                        title: "Close",
                        minWidth: 130,
                        height: 48,
                        horizontalPadding: 24,
                        focused: false,
                        action: close
                    )
                }
            }
            .padding(canvas.u(28))
            .frame(width: canvas.u(640))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.modalRadius), style: .continuous)
                    .fill(SeleneTheme.glassCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.modalRadius), style: .continuous)
                    .strokeBorder(SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
            )
            .shadow(color: .black.opacity(0.55), radius: canvas.u(36), y: canvas.u(18))
        }
        .onAppear { searchFocused = true }
        .onExitCommand(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: .nxWindowsGamesGamepadAction)) { note in
            guard let action = note.object as? GamepadAction else { return }
            switch action {
            case .cancel:
                close()
            case .navigateDown:
                searchFocused = false
                if !steamResults.isEmpty {
                    selectedIndex = min(selectedIndex + 1, steamResults.count - 1)
                    SoundEffectService.shared.play(.focus)
                }
            case .navigateUp:
                searchFocused = false
                if !steamResults.isEmpty {
                    selectedIndex = max(selectedIndex - 1, 0)
                    SoundEffectService.shared.play(.focus)
                }
            case .confirm:
                if !searchFocused, steamResults.indices.contains(selectedIndex) {
                    add(steamResults[selectedIndex])
                } else {
                    runSteamSearch()
                }
            default:
                break
            }
        }
    }

    private func close() {
        SoundEffectService.shared.play(.back)
        onClose()
    }

    private func add(_ item: SteamStore.SearchResult) {
        SoundEffectService.shared.play(.click)
        do {
            let added = try gp.gameport.addCustomSteamGame(appID: item.id, title: item.name, renderer: .dxmt)
            gp.refresh()
            gp.say(L10n.format("✓ Added %@", [added.title]))
            onAdded(added)
        } catch {
            gp.say("✗ \(error)")
        }
    }

    private func runSteamSearch() {
        let q = steamSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let id = SteamStore.parseAppID(q) {
            searchingSteam = true
            Task {
                let title = (try? await SteamStore.fetchTitle(appID: id)) ?? L10n.format("Steam Game %lld", [id])
                await MainActor.run {
                    steamResults = [SteamStore.SearchResult(id: id, name: title)]
                    selectedIndex = 0
                    searchingSteam = false
                    searchFocused = false
                }
            }
            return
        }
        searchingSteam = true
        Task {
            let results = (try? await SteamStore.search(q)) ?? []
            await MainActor.run {
                steamResults = results
                selectedIndex = 0
                searchingSteam = false
                if !results.isEmpty { searchFocused = false }
            }
        }
    }
}
