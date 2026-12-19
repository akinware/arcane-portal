import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Arcane Selene-styled console overlay for Windows Games powered by `GamePortKit`.
/// Unifies GamePort's multi-engine Windows stack (CrossOver 26.3, Wine Staging 11.21, DXMT/DXVK/D3DMetal,
/// P-cores, Retina scaling, MetalFX, x87sidecar, AArchX, APFS snapshots, Lab, Self-Healing Play,
/// and live RAM-tier FPS verdicts) inside Arcane's dark-glass living-room interface.
struct WindowsGamesConsoleView: View {
    let viewModel: AppViewModel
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

    enum FocusPane: Equatable {
        case catalog
        case stage
    }

    private struct StageAction: Identifiable {
        let id: String
        let label: String
        let isMutating: Bool
        let isEnabled: Bool
        let perform: () -> Void
    }

    @State private var tab: FilterTab = .mySteam
    @State private var query = ""
    @State private var selectedRecipeID: String?
    @State private var focusPane: FocusPane = .catalog
    @State private var selectedEpicGogIndex = 0
    @State private var selectedCrossOverIndex = 0
    @State private var stageActionIndex = 0
    @State private var keyMonitor: Any?
    @State private var showAddSteam = false
    @State private var steamSearch = ""
    @State private var steamResults: [SteamStore.SearchResult] = []
    @State private var searchingSteam = false
    private enum ConsoleConfirmation: Equatable {
        case deleteSnapshot(Profile, GamePortKit.Snapshot, Int?)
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

    @State private var authPrompt: StorefrontKind?
    @State private var confirmation: ConsoleConfirmation?
    @State private var confirmFocus: SeleneConfirmButton = .cancel
    @State private var preserveSavesOnUninstall = true
    @State private var gogDownloadID = ""
    @Environment(\.seleneReduceMotion) private var reduceMotion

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
        return true
    }

    private var selectedRecipe: Recipe? {
        if let id = selectedRecipeID, let r = gp.recipes.first(where: { $0.id == id }) { return r }
        if let firstProfile = gp.profiles.first?.recipeID, let r = gp.recipes.first(where: { $0.id == firstProfile }) { return r }
        return filteredRecipes.first
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Divider().background(SeleneTheme.ink15)
                HStack(spacing: 0) {
                    leftCatalogColumn
                        .frame(width: 340)
                    Divider().background(SeleneTheme.ink15)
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
                if let busy = gp.busy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(busy).font(.callout.weight(.medium)).foregroundStyle(.white)
                        if let last = gp.statusLog.last {
                            Text("· \(last)").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .background(Color.blue.opacity(0.28))
                } else if let last = gp.statusLog.last {
                    HStack {
                        Text(last).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 24).padding(.vertical, 6)
                    .background(Color.black.opacity(0.35))
                }
                if showsHints {
                    SeleneHintsBar(
                        left: consoleLeftHints,
                        right: consoleRightHints,
                        bottom: 14,
                        leftInset: 0
                    )
                    .padding(.top, 8)
                    .background(Color.black.opacity(0.45))
                }
            }
        }
        .onAppear {
            gp.refresh()
            if !applyFocus(), selectedRecipeID == nil { selectedRecipeID = selectedRecipe?.id }
            announceBanner()
            announceLaunchAttention()
            installKeyMonitor()
        }
        .onDisappear {
            resetBannerAnnouncements()
            removeKeyMonitor()
        }
        .onChange(of: bannerAnnouncement) { _, _ in announceBanner() }
        .onChange(of: launchAttentionAnnouncement) { _, _ in announceLaunchAttention() }
        .onChange(of: gp.focusRecipeID) { _, _ in _ = applyFocus() }
        .onReceive(NotificationCenter.default.publisher(for: .nxWindowsGamesGamepadAction)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
        .onExitCommand {
            guard !showAddSteam, authPrompt == nil, confirmation == nil, !(gp.steamDownloadPresented && gp.steamDownload?.origin == .console) else { return }
            handleBack()
        }
        .overlay {
            if showAddSteam {
                WindowsAddSteamOverlay(
                    searchText: $steamSearch,
                    isSearching: searchingSteam,
                    results: steamResults,
                    gamepad: .nxWindowsGamesGamepadAction,
                    onSearch: { runSteamSearch() },
                    onAdd: { item in
                        do {
                            let added = try gp.gameport.addCustomSteamGame(appID: item.id, title: item.name, renderer: .dxmt)
                            gp.refresh()
                            selectedRecipeID = added.id
                            tab = .all
                            showAddSteam = false
                            gp.say("✓ \(L10n.format("Added %@", [added.title]))")
                        } catch {
                            gp.say("✗ \(error)")
                        }
                    },
                    onClose: { showAddSteam = false }
                )
                .transition(.opacity)
            }
        }
        .overlay {
            if gp.steamDownloadPresented, gp.steamDownload?.origin == .console {
                SteamQRDownloadSheet(gamepad: .nxWindowsGamesGamepadAction,
                                     canHandleInput: { viewModel.allowsScreenInput })
                    .transition(.opacity)
            }
        }
        .overlay {
            if let kind = authPrompt {
                GamePortStoreAuthDialog(
                    kind: kind,
                    gamepad: .nxWindowsGamesGamepadAction,
                    onCancel: { authPrompt = nil },
                    onConnect: { code in
                        authPrompt = nil
                        if kind == .epic {
                            gp.signInEpic(code: code)
                        } else {
                            gp.signInGOG(code: code)
                        }
                    }
                )
                .transition(.opacity)
            }
        }
        .overlay {
            if let confirmation {
                consoleConfirmationOverlay(confirmation)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func consoleConfirmationOverlay(_ pending: ConsoleConfirmation) -> some View {
        switch pending {
        case .deleteSnapshot(let profile, let snapshot, _):
            GamePortConfirmOverlay(
                title: "Delete Snapshot?",
                message: "Permanently delete snapshot \"\(snapshot.name)\" for \(profile.title)? This cannot be undone.",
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

    private func confirmPending(_ pending: ConsoleConfirmation) {
        SoundEffectService.shared.play(.click)
        confirmation = nil
        switch pending {
        case .deleteSnapshot(let profile, let snapshot, let appID):
            gp.deleteSnapshot(snapshot, for: profile, appID: appID)
        case .uninstall(let title, let profileID, let steamAppID, let plan):
            let preserveSaves = preserveSavesOnUninstall
            gp.uninstallWindowsGame(
                title: title,
                plan: plan,
                profileID: profileID,
                steamAppID: steamAppID,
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
                }
            )
        case .permanentUninstall(let title, let profileID, let steamAppID, let plan, _, let preserveSaves, let preservedSavesURL):
            gp.uninstallWindowsGame(
                title: title,
                plan: plan,
                profileID: profileID,
                steamAppID: steamAppID,
                mode: .permanent,
                preserveSaves: preserveSaves,
                alreadyPreservedSavesURL: preservedSavesURL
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

    // MARK: - Gamepad, Keyboard & Stage Actions

    private var isEpicGogStage: Bool { tab == .epicGog && query.isEmpty }
    private var isCrossOverStage: Bool { tab == .crossOver && query.isEmpty }

    private var selectedEpicGogGame: StorefrontGame? {
        let games = mergedEpicAndGOGGames
        guard !games.isEmpty else { return nil }
        let idx = min(max(selectedEpicGogIndex, 0), games.count - 1)
        return games[idx]
    }

    private var selectedCrossOverGame: CrossOverBottleLaunchItem? {
        let games = gp.crossOverGames
        guard !games.isEmpty else { return nil }
        let idx = min(max(selectedCrossOverIndex, 0), games.count - 1)
        return games[idx]
    }

    private var catalogScrollTarget: String? {
        if isEpicGogStage {
            let games = mergedEpicAndGOGGames
            guard !games.isEmpty else { return nil }
            return "cat-epicgog-\(min(max(selectedEpicGogIndex, 0), games.count - 1))"
        }
        if isCrossOverStage {
            let games = gp.crossOverGames
            guard !games.isEmpty else { return nil }
            return "cat-crossover-\(min(max(selectedCrossOverIndex, 0), games.count - 1))"
        }
        return selectedRecipe.map { "cat-recipe-\($0.id)" }
    }

    private var stageActions: [StageAction] {
        if isEpicGogStage { return epicGogStageActions }
        if isCrossOverStage { return crossOverStageActions }
        guard let recipe = selectedRecipe else { return [] }
        return recipeStageActions(for: recipe)
    }

    private var focusedStageAction: StageAction? {
        guard focusPane == .stage else { return nil }
        let actions = stageActions
        guard !actions.isEmpty else { return nil }
        return actions[min(max(stageActionIndex, 0), actions.count - 1)]
    }

    private var focusedStageActionID: String? { focusedStageAction?.id }

    private var consoleLeftHints: [HintItem] {
        [
            HintItem(.b, focusPane == .stage ? L10n.text("Catalog") : L10n.text("Back"), action: handleBack),
            HintItem(.lb, L10n.text("Prev tab"), action: { shiftTab(by: -1) }),
            HintItem(.rb, L10n.text("Next tab"), action: { shiftTab(by: 1) }),
        ]
    }

    private var consoleRightHints: [HintItem] {
        if focusPane == .stage {
            return [HintItem(.a, focusedStageAction?.label ?? L10n.text("Select"))]
        }
        var hints: [HintItem] = [HintItem(.a, catalogConfirmLabel)]
        if !stageActions.isEmpty {
            hints.append(HintItem(nil, L10n.text("Actions"), glyph: .chevron, action: enterStage))
        }
        return hints
    }

    private var catalogConfirmLabel: String {
        if isEpicGogStage {
            if let g = selectedEpicGogGame {
                return g.isInstalled ? "Play" : (g.store == .epic ? "Download" : "Actions")
            }
            return "Actions"
        }
        if isCrossOverStage {
            return selectedCrossOverGame != nil ? "1-Click Play" : L10n.text("Select")
        }
        return stageActions.first?.label ?? L10n.text("Select")
    }

    private func stageFocusOverlay(_ id: String, cornerRadius: CGFloat = 8) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(SeleneTheme.focus, lineWidth: 2)
            .opacity(focusedStageActionID == id ? 1 : 0)
            .allowsHitTesting(false)
    }

    private func handleGamepad(_ action: GamepadAction) {
        if confirmation != nil {
            handleConfirmationAction(action)
            return
        }
        guard !showAddSteam, authPrompt == nil, !gp.steamDownloadPresented else { return }
        switch action {
        case .tabPrevious:
            shiftTab(by: -1)
        case .tabNext:
            shiftTab(by: 1)
        case .navigateUp:
            stepVertical(by: -1)
        case .navigateDown:
            stepVertical(by: 1)
        case .navigateRight:
            enterStage()
        case .navigateLeft:
            leaveStage()
        case .confirm:
            confirmFocused()
        case .cancel:
            handleBack()
        default:
            break
        }
    }

    private func shiftTab(by delta: Int) {
        let all = FilterTab.allCases
        guard let idx = all.firstIndex(of: tab) else { return }
        tab = all[(idx + delta + all.count) % all.count]
        query = ""
        focusPane = .catalog
        stageActionIndex = 0
        if !isEpicGogStage && !isCrossOverStage {
            selectedRecipeID = filteredRecipes.first?.id
        }
        SoundEffectService.shared.play(.focus)
    }

    private func stepVertical(by delta: Int) {
        switch focusPane {
        case .catalog:
            stepSelection(by: delta)
        case .stage:
            let actions = stageActions
            guard !actions.isEmpty else { return }
            let clamped = min(max(stageActionIndex, 0), actions.count - 1)
            let next = min(max(clamped + delta, 0), actions.count - 1)
            guard next != clamped else { return }
            stageActionIndex = next
            SoundEffectService.shared.play(.focus)
        }
    }

    private func enterStage() {
        guard focusPane == .catalog else { return }
        let actions = stageActions
        guard !actions.isEmpty else { return }
        stageActionIndex = min(max(stageActionIndex, 0), actions.count - 1)
        focusPane = .stage
        SoundEffectService.shared.play(.focus)
    }

    private func leaveStage() {
        guard focusPane == .stage else { return }
        focusPane = .catalog
        SoundEffectService.shared.play(.focus)
    }

    private func handleBack() {
        if focusPane == .stage {
            focusPane = .catalog
            SoundEffectService.shared.play(.back)
        } else {
            SoundEffectService.shared.play(.back)
            router.back()
        }
    }

    private func confirmFocused() {
        switch focusPane {
        case .catalog:
            if isEpicGogStage {
                if let g = selectedEpicGogGame {
                    if g.isInstalled {
                        runStageAction(StageAction(id: "cat-epicgog-play", label: "Play", isMutating: true, isEnabled: gp.busy == nil) {
                            gp.launchStorefrontGame(g)
                        })
                    } else if g.store == .epic {
                        runStageAction(StageAction(id: "cat-epicgog-dl", label: "Download", isMutating: true, isEnabled: gp.busy == nil) {
                            gp.downloadEpicGame(g)
                        })
                    } else {
                        enterStage()
                    }
                } else {
                    enterStage()
                }
            } else if isCrossOverStage {
                if let item = selectedCrossOverGame {
                    runStageAction(StageAction(id: "cat-cx-play", label: "1-Click Play", isMutating: true, isEnabled: gp.busy == nil) {
                        gp.launchCrossOverGame(item)
                    })
                }
            } else if let first = stageActions.first {
                runStageAction(first)
            }
        case .stage:
            if let action = focusedStageAction {
                runStageAction(action)
            }
        }
    }

    private func runStageAction(_ action: StageAction) {
        guard action.isEnabled, !(action.isMutating && gp.busy != nil) else {
            SoundEffectService.shared.play(.error)
            return
        }
        SoundEffectService.shared.play(.click)
        action.perform()
    }

    private func stepSelection(by delta: Int) {
        if isEpicGogStage {
            let games = mergedEpicAndGOGGames
            guard !games.isEmpty else { return }
            let clamped = min(max(selectedEpicGogIndex, 0), games.count - 1)
            let next = min(max(clamped + delta, 0), games.count - 1)
            guard next != clamped else { return }
            selectedEpicGogIndex = next
            stageActionIndex = 0
            SoundEffectService.shared.play(.focus)
            return
        }
        if isCrossOverStage {
            let games = gp.crossOverGames
            guard !games.isEmpty else { return }
            let clamped = min(max(selectedCrossOverIndex, 0), games.count - 1)
            let next = min(max(clamped + delta, 0), games.count - 1)
            guard next != clamped else { return }
            selectedCrossOverIndex = next
            stageActionIndex = 0
            SoundEffectService.shared.play(.focus)
            return
        }
        let list = filteredRecipes
        guard !list.isEmpty else { return }
        let idx = list.firstIndex(where: { $0.id == selectedRecipe?.id }) ?? 0
        let next = min(max(idx + delta, 0), list.count - 1)
        guard next != idx else { return }
        selectedRecipeID = list[next].id
        stageActionIndex = 0
        SoundEffectService.shared.play(.focus)
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard router.route == .windowsGames,
                  viewModel.allowsScreenInput,
                  !viewModel.isGameOptionsOpen,
                  !router.isMenuPresented,
                  !NativeMenuCommands.shared.isTracking,
                  !showAddSteam,
                  authPrompt == nil,
                  !gp.steamDownloadPresented,
                  let window = event.window,
                  !window.isSheet,
                  window.attachedSheet == nil,
                  NSApp.modalWindow == nil,
                  !(window.firstResponder is NSText) else { return event }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            switch event.keyCode {
            case 126: handleGamepad(.navigateUp)
            case 125: handleGamepad(.navigateDown)
            case 123: handleGamepad(.navigateLeft)
            case 124: handleGamepad(.navigateRight)
            case 12: handleGamepad(.tabPrevious)      // Q
            case 14: handleGamepad(.tabNext)          // E
            case 36, 76, 49: handleGamepad(.confirm)
            case 53: handleGamepad(.cancel)
            default: return event
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func recipeStageActions(for recipe: Recipe) -> [StageAction] {
        var actions: [StageAction] = []
        let profile = gp.profile(for: recipe)
        let ac = AntiCheatDB.bundled.entry(for: recipe)

        if gp.installedEngines.isEmpty {
            actions.append(StageAction(id: "primary-setup", label: "Set up GamePort first", isMutating: true, isEnabled: gp.busy == nil) {
                gp.job("1-Click Setup") { k, p in try await k.guidedSetup(progress: p) }
            })
        } else if let profile {
            if recipe.launch == .battlenet {
                let bnInstalled = (try? gp.gameport.battleNet(for: profile.id).isInstalled) == true
                if bnInstalled {
                    actions.append(StageAction(id: "primary-battlenet-open", label: "Open Battle.net", isMutating: true, isEnabled: gp.busy == nil) {
                        gp.job("Opening Battle.net (\(recipe.title))") { k, p in
                            _ = try k.openBattleNet(profile.id, progress: p)
                            return "Battle.net opened"
                        }
                    })
                } else {
                    actions.append(StageAction(id: "primary-battlenet-install", label: "Install Battle.net", isMutating: true, isEnabled: gp.busy == nil) {
                        gp.job("Installing Battle.net") { k, p in
                            _ = try await k.battleNet(for: profile.id).install(progress: p)
                            return "Battle.net installer launched"
                        }
                    })
                }
            } else {
                actions.append(StageAction(id: "primary-play", label: "Play", isMutating: true, isEnabled: gp.busy == nil) {
                    gp.launchGame(profile: profile, recipe: recipe)
                })
                actions.append(StageAction(id: "primary-open-steam", label: "Open Steam", isMutating: true, isEnabled: gp.busy == nil) {
                    gp.job("Opening Steam") { k, p in _ = try k.openSteam(profile.id, progress: p); return "Steam opened" }
                })
            }
            actions.append(StageAction(id: "primary-stop", label: "Stop", isMutating: true, isEnabled: gp.busy == nil) {
                gp.job("Stopping \(recipe.title)") { k, _ in try k.stop(profile.id); return "Stopped" }
            })
            if recipe.steamAppID != nil {
                actions.append(StageAction(id: "primary-benchmark", label: "Benchmark FPS", isMutating: true, isEnabled: gp.busy == nil) {
                    gp.job("Lab Benchmark (\(recipe.title))") { k, p in
                        let res = try await k.lab(profile.id, seconds: 45, progress: p)
                        if let stats = res.steady ?? res.whole {
                            return String(format: "%.0f FPS on %@ (%@)", stats.averageFPS, res.renderer.rawValue, res.verdict.rawValue)
                        }
                        return "Lab finished: \(res.verdict.rawValue)"
                    }
                })
            }
        } else {
            actions.append(StageAction(id: "primary-create-profile", label: "Set up Windows Environment", isMutating: true, isEnabled: gp.busy == nil) {
                gp.job("Setting up \(recipe.title)") { k, p in
                    try k.createProfile(recipeID: recipe.id, progress: p).id
                }
            })
        }

        if let profile, case .needsAttention(let id, let diagnosis) = gp.launchState, id == profile.id {
            for (index, recovery) in diagnosis.actions.enumerated() {
                actions.append(StageAction(id: "recovery-fix-\(index)", label: "Fix & Retry", isMutating: true, isEnabled: gp.busy == nil) {
                    gp.applyRecovery(recovery, to: profile, recipe: recipe, retry: true)
                })
            }
            actions.append(StageAction(id: "recovery-copy-report", label: "Copy Diagnostic Report", isMutating: false, isEnabled: true) {
                let report = gp.gameport.diagnosticReport(profileID: profile.id, diagnosis: diagnosis)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                gp.say("✓ Copied redacted diagnostic report")
            })
            actions.append(StageAction(id: "recovery-dismiss", label: "Dismiss", isMutating: false, isEnabled: true) {
                gp.launchState = .idle
            })
        }

        if ExternalEnvironment.suggestsObelisk(for: ac) {
            actions.append(StageAction(id: "ext-obelisk", label: gp.externalEnv.obeliskApp != nil ? "Run with Obelisk" : "Get Obelisk…", isMutating: false, isEnabled: true) {
                if let app = gp.externalEnv.obeliskApp { NSWorkspace.shared.open(app) }
                else if let url = URL(string: ExternalEnvironment.obeliskWebsite) { NSWorkspace.shared.open(url) }
            })
        }
        if ExternalEnvironment.suggestsSiliconium(steamAppID: recipe.steamAppID) {
            actions.append(StageAction(id: "ext-siliconium", label: gp.externalEnv.siliconiumApp != nil ? "Run with Siliconium" : "Get Siliconium…", isMutating: false, isEnabled: true) {
                if let app = gp.externalEnv.siliconiumApp { NSWorkspace.shared.open(app) }
                else if let url = URL(string: ExternalEnvironment.siliconiumWebsite) { NSWorkspace.shared.open(url) }
            })
        }
        if let macGame = recipe.steamAppID.flatMap({ gp.externalEnv.macSteamGame(appID: $0) }),
           let url = URL(string: "steam://rungameid/\(macGame.appID)") {
            actions.append(StageAction(id: "ext-mac-steam", label: "Play in Mac Steam", isMutating: false, isEnabled: true) {
                NSWorkspace.shared.open(url)
            })
        }
        if let appID = recipe.steamAppID,
           let cxBottle = gp.externalEnv.crossoverBottle(containingAppID: appID),
           gp.externalEnv.crossoverApp != nil {
            actions.append(StageAction(id: "ext-crossover", label: "1-Click Play via CrossOver", isMutating: true, isEnabled: gp.busy == nil) {
                gp.launchCrossOverGame(CrossOverBottleLaunchItem(
                    bottleName: cxBottle.name,
                    bottlePath: cxBottle.path,
                    title: recipe.title,
                    kind: .steam(appID: appID)
                ))
            })
        }

        if let profile, recipe.launch != .battlenet, let appID = recipe.steamAppID, gp.bridgeStatus.overlayInstalled {
            let vac = SteamBridge.vacDecision(for: ac)
            if case .allowed = vac {
                if let exe = gp.gameport.steamDepot.downloadedExecutable(appID: appID, preferredName: recipe.title) {
                    actions.append(StageAction(id: "bridge-play", label: "Play via Bridge", isMutating: true, isEnabled: gp.bridgeStatus.isReadyToLaunch && gp.busy == nil) {
                        gp.launchViaBridge(profile: profile, recipe: recipe, executable: exe)
                    })
                } else {
                    let isDownloadingThis = gp.steamDownload?.appID == appID && gp.steamDownload?.isActive == true
                    actions.append(StageAction(id: "bridge-download", label: isDownloadingThis ? "Show Download" : "Download Game", isMutating: !isDownloadingThis, isEnabled: isDownloadingThis || gp.busy == nil) {
                        gp.startSteamDownload(appID: appID, title: recipe.title, origin: .console)
                    })
                }
            }
        }

        if let profile {
            actions.append(StageAction(id: "perf-renderer", label: "Cycle Renderer", isMutating: false, isEnabled: gp.busy == nil) {
                let all = Renderer.allCases
                let cur = profile.renderer ?? recipe.renderer
                let idx = all.firstIndex(of: cur) ?? 0
                let next = all[(idx + 1) % all.count]
                gp.updateProfile(profile.id) { $0.renderer = next }
            })
            actions.append(StageAction(id: "perf-scaling", label: "Cycle Scaling", isMutating: false, isEnabled: gp.busy == nil) {
                let cur = profile.retinaMode == nil ? 0 : (profile.retinaMode == true ? 2 : 1)
                let next = (cur + 1) % 3
                gp.updateProfile(profile.id) { $0.retinaMode = next == 0 ? nil : (next == 2) }
            })
            actions.append(StageAction(id: "perf-runner", label: "Cycle Runner", isMutating: false, isEnabled: gp.busy == nil) {
                let all = ExecutionRunner.allCases
                let cur = profile.executionRunner ?? .rosetta
                let idx = all.firstIndex(of: cur) ?? 0
                let next = all[(idx + 1) % all.count]
                gp.updateProfile(profile.id) { $0.executionRunner = next == .rosetta ? nil : next }
            })
            actions.append(StageAction(id: "perf-pcores", label: "Toggle P-Cores", isMutating: false, isEnabled: gp.busy == nil) {
                let on = !(profile.performanceCores ?? true)
                gp.updateProfile(profile.id) { $0.performanceCores = on }
            })
            actions.append(StageAction(id: "perf-metalfx", label: "Toggle MetalFX", isMutating: false, isEnabled: gp.busy == nil) {
                let on = !(profile.metalFX == true)
                gp.updateProfile(profile.id) { $0.metalFX = on ? true : nil }
            })
            actions.append(StageAction(id: "perf-x87", label: "Toggle x87sidecar", isMutating: false, isEnabled: gp.busy == nil) {
                let on = !(profile.x87Acceleration == true)
                gp.updateProfile(profile.id) { $0.x87Acceleration = on ? true : nil }
            })
            actions.append(StageAction(id: "perf-metalhud", label: "Toggle Metal HUD", isMutating: false, isEnabled: gp.busy == nil) {
                let on = !profile.metalHUD
                gp.updateProfile(profile.id) { $0.metalHUD = on }
            })
            let canMutate = gp.maintenanceBlockReason(profileID: profile.id, appID: recipe.steamAppID) == nil
            actions.append(StageAction(id: "perf-snapshot", label: "Snapshot Now", isMutating: true, isEnabled: canMutate) {
                gp.job("Snapshot \(profile.id)") { k, _ in try k.snapshot(profile.id).name }
            })
            actions.append(StageAction(id: "perf-copy-report", label: "Copy Diagnostic Report", isMutating: false, isEnabled: true) {
                let report = gp.gameport.diagnosticReport(profileID: profile.id)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                gp.say("✓ Copied redacted diagnostic report")
            })
            let plan = gp.uninstallPlan(profileID: profile.id, steamAppID: recipe.steamAppID)
            if !plan.isEmpty {
                actions.append(StageAction(id: "perf-uninstall", label: "Uninstall…", isMutating: true, isEnabled: canMutate) {
                    preserveSavesOnUninstall = true
                    confirmFocus = .cancel
                    confirmation = .uninstall(
                        title: recipe.title,
                        profileID: profile.id,
                        steamAppID: recipe.steamAppID,
                        plan: plan
                    )
                })
            }
        }

        return actions
    }

    private var epicGogStageActions: [StageAction] {
        var actions: [StageAction] = []
        if !gp.epicInstalled {
            actions.append(StageAction(id: "epic-install", label: "Install legendary", isMutating: true, isEnabled: gp.busy == nil) {
                gp.job("Installing Epic legendary") { k, p in _ = try await k.epic.install(progress: p); return "Installed legendary" }
            })
        } else if !gp.epicSignedIn {
            actions.append(StageAction(id: "epic-signin", label: L10n.text("Sign In to Epic"), isMutating: true, isEnabled: gp.busy == nil) {
                NSWorkspace.shared.open(EpicStorefront.loginURL)
                authPrompt = .epic
            })
        } else {
            actions.append(StageAction(id: "epic-refresh", label: "Refresh Library", isMutating: true, isEnabled: gp.busy == nil) {
                gp.refreshEpicLibrary()
            })
            actions.append(StageAction(id: "epic-signout", label: "Sign Out Epic", isMutating: true, isEnabled: gp.busy == nil) {
                try? gp.gameport.epic.signOut()
                gp.refresh()
            })
        }

        if !gp.gogInstalled {
            actions.append(StageAction(id: "gog-install", label: "Install gogdl", isMutating: true, isEnabled: gp.busy == nil) {
                gp.job("Installing GOG gogdl") { k, p in _ = try await k.gog.install(progress: p); return "Installed gogdl" }
            })
        } else if !gp.gogSignedIn {
            actions.append(StageAction(id: "gog-signin", label: L10n.text("Sign In to GOG"), isMutating: true, isEnabled: gp.busy == nil) {
                NSWorkspace.shared.open(GOGStorefront.loginURL)
                authPrompt = .gog
            })
        } else {
            actions.append(StageAction(id: "gog-signout", label: "Sign Out GOG", isMutating: true, isEnabled: gp.busy == nil) {
                gp.gameport.gog.signOut()
                gp.refresh()
            })
        }

        for (idx, game) in mergedEpicAndGOGGames.enumerated() {
            if game.isInstalled {
                actions.append(StageAction(id: "storefront-card-\(idx)", label: "Play \(game.title)", isMutating: true, isEnabled: gp.busy == nil) {
                    gp.launchStorefrontGame(game)
                })
            } else if game.store == .epic {
                actions.append(StageAction(id: "storefront-card-\(idx)", label: "Download \(game.title)", isMutating: true, isEnabled: gp.busy == nil) {
                    gp.downloadEpicGame(game)
                })
            }
        }
        return actions
    }

    private var crossOverStageActions: [StageAction] {
        gp.crossOverGames.enumerated().map { idx, item in
            StageAction(id: "crossover-card-\(idx)", label: "1-Click Play \(item.title)", isMutating: true, isEnabled: gp.busy == nil) {
                gp.launchCrossOverGame(item)
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 16) {
            Button {
                SoundEffectService.shared.play(.back)
                router.back()
            } label: {
                Label(L10n.text("Back"), systemImage: "chevron.left")
                    .font(.headline)
            }
            .buttonStyle(.bordered)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("Windows Games · GamePort")).font(.title2.bold()).foregroundStyle(.white)
                Text(L10n.format("%lld ready · %lld catalog · %lld engines", [Int64(gp.profiles.count), Int64(gp.recipes.count), Int64(gp.installedEngines.count)]))
                    .font(.caption).foregroundStyle(.white.opacity(0.65))
            }

            Spacer()

            if gp.installedEngines.isEmpty || gp.steamBase == nil {
                Button {
                    gp.job(L10n.text("1-Click Setup")) { k, p in try await k.guidedSetup(progress: p) }
                } label: {
                    Label(L10n.text("1-Click Setup"), systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(gp.busy != nil)
            }

            Button { showAddSteam = true } label: {
                Label(L10n.text("Add Steam Game…"), systemImage: "plus")
            }
            .buttonStyle(.bordered)

            Button {
                router.openSettings(.gamePort)
            } label: {
                Label(L10n.text("Engines & SSD"), systemImage: "gearshape")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    // MARK: - Left Catalog Column

    private var leftCatalogColumn: some View {
        VStack(spacing: 10) {
            TextField(L10n.format("Search %lld Windows games…", [Int64(gp.recipes.count)]), text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 14).padding(.top, 12)

            ScrollViewReader { tabProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FilterTab.allCases) { t in
                            let active = tab == t && query.isEmpty
                            Button(L10n.text(t.rawValue)) {
                                tab = t
                                query = ""
                                focusPane = .catalog
                                stageActionIndex = 0
                                SoundEffectService.shared.play(.click)
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(active ? Color.accentColor : Color.white.opacity(0.1), in: Capsule())
                            .foregroundStyle(.white)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .id(t)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .onChange(of: tab) { _, newTab in
                    withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                        tabProxy.scrollTo(newTab, anchor: .center)
                    }
                }
            }

            ScrollViewReader { listProxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if tab == .epicGog && query.isEmpty {
                            let allStoreGames = mergedEpicAndGOGGames
                            if allStoreGames.isEmpty {
                                Text("Sign in to Epic or GOG on the right to see your games here.")
                                    .font(.caption).foregroundStyle(.white.opacity(0.6)).padding(14)
                            } else {
                                ForEach(Array(allStoreGames.enumerated()), id: \.element.id) { index, g in
                                    let isSelected = min(max(selectedEpicGogIndex, 0), allStoreGames.count - 1) == index
                                    Button {
                                        selectedEpicGogIndex = index
                                        focusPane = .catalog
                                        SoundEffectService.shared.play(.focus)
                                    } label: {
                                        HStack(spacing: 10) {
                                            SeleneDecorativeIcon(g.isInstalled ? "play.circle.fill" : "arrow.down.circle")
                                                .foregroundStyle(g.isInstalled ? .green : .purple)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(g.title).font(.callout.weight(isSelected ? .bold : .medium)).foregroundStyle(.white).lineLimit(1)
                                                Text("\(g.store.displayName) · \(g.isInstalled ? "Installed" : "Owned")")
                                                    .font(.caption2).foregroundStyle(.white.opacity(0.6))
                                            }
                                            Spacer()
                                        }
                                        .padding(8)
                                        .background(isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(SeleneTheme.focus, lineWidth: 2)
                                                .opacity(isSelected && focusPane == .catalog ? 1 : 0)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .id("cat-epicgog-\(index)")
                                }
                            }
                        } else if tab == .crossOver && query.isEmpty {
                            if gp.crossOverGames.isEmpty {
                                Text(gp.crossOverInstallation != nil
                                     ? "CrossOver detected — no Steam/Battle.net/Epic/GOG bottle games found yet."
                                     : "CrossOver.app not installed. PowerKit engines handle everything automatically.")
                                    .font(.caption).foregroundStyle(.white.opacity(0.6)).padding(14)
                            } else {
                                ForEach(Array(gp.crossOverGames.enumerated()), id: \.element.id) { index, item in
                                    let isSelected = min(max(selectedCrossOverIndex, 0), gp.crossOverGames.count - 1) == index
                                    Button {
                                        selectedCrossOverIndex = index
                                        gp.launchCrossOverGame(item)
                                    } label: {
                                        HStack(spacing: 10) {
                                            SeleneDecorativeIcon("shippingbox.fill").foregroundStyle(.orange)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title).font(.callout.weight(isSelected ? .bold : .medium)).foregroundStyle(.white).lineLimit(1)
                                                Text("Bottle: \(item.bottleName)").font(.caption2).foregroundStyle(.orange.opacity(0.85))
                                            }
                                            Spacer()
                                            SeleneDecorativeIcon("play.fill").font(.caption).foregroundStyle(.white.opacity(0.75))
                                        }
                                        .padding(8)
                                        .background(isSelected ? Color.orange.opacity(0.24) : Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(SeleneTheme.focus, lineWidth: 2)
                                                .opacity(isSelected && focusPane == .catalog ? 1 : 0)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .id("cat-crossover-\(index)")
                                }
                            }
                        } else {
                            ForEach(filteredRecipes) { recipe in
                                catalogRow(recipe)
                                    .id("cat-recipe-\(recipe.id)")
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 16)
                }
                .onChange(of: catalogScrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                        listProxy.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
    }

    private func catalogRow(_ recipe: Recipe) -> some View {
        let isSelected = selectedRecipe?.id == recipe.id
        let hasProfile = gp.profile(for: recipe) != nil
        let fps = recipe.steamAppID.flatMap { gp.communityVerdicts[$0]?.first?.avgFPS }
        return Button {
            selectedRecipeID = recipe.id
            focusPane = .catalog
            stageActionIndex = 0
            SoundEffectService.shared.play(.focus)
        } label: {
            HStack(spacing: 10) {
                posterThumb(appID: recipe.steamAppID)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recipe.title)
                        .font(.callout.weight(isSelected ? .bold : .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if hasProfile {
                            Text("Ready").font(.caption2.bold()).foregroundStyle(.green)
                        }
                        Text(recipe.renderer.rawValue.uppercased())
                            .font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.6))
                        if let fps {
                            Text("· \(Int(fps.rounded())) FPS").font(.caption2).foregroundStyle(.cyan)
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.18) : Color.white.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(SeleneTheme.focus, lineWidth: 2)
                    .opacity(isSelected && focusPane == .catalog ? 1 : 0)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func posterThumb(appID: Int?) -> some View {
        if let appID, let url = GamePortConsoleModel.steamPosterURL(appID: appID) {
            BoundedRemoteImage(url: url, maxPixelSize: 256, client: .steamCDN) {
                Color.white.opacity(0.08)
            }
            .frame(width: 34, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .frame(width: 34, height: 48)
                .overlay(SeleneDecorativeIcon("gamecontroller").font(.caption).foregroundStyle(.white.opacity(0.5)))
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

            ScrollViewReader { stageProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        heroBanner(recipe: recipe, profile: profile)

                        // Primary Action Row
                        actionRow(recipe: recipe, profile: profile)

                        // Live Launch Progress + Self-Healing Recovery Card
                        if let profile {
                            launchCard(profile: profile, recipe: recipe)
                        }

                        // Smart External Launchers (Obelisk for Linux-EAC, Siliconium for CoD, Mac Steam, CrossOver)
                        externalBar(recipe: recipe, ac: ac)

                        // Clean-Room Steam Bridge (Zero Windows Steam)
                        if let profile, recipe.launch != .battlenet, recipe.steamAppID != nil {
                            bridgeCard(profile: profile, recipe: recipe, ac: ac)
                        }

                        // 1-Click CrossOver Bottle Quick-Launch Strip (when CrossOver bottles have games)
                        if !gp.crossOverGames.isEmpty {
                            crossOverBottlesStrip
                        }

                        // 1-Click Epic / GOG / Heroic Quick-Launch Strip
                        if !gp.storefrontGames.isEmpty {
                            storefrontGamesStrip
                        }

                        // Compatibility + Live RAM-Tier Verdicts
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                SeleneDecorativeIcon(evidence.level == .blocked ? "xmark.octagon.fill" : "checkmark.shield.fill")
                                    .foregroundStyle(evidence.level == .blocked ? .red : .green)
                                Text(evidence.title).font(.headline).foregroundStyle(.white)
                            }
                            if let detail = evidence.detail {
                                Text(detail).font(.callout).foregroundStyle(.white.opacity(0.75))
                            }
                            if !verdicts.isEmpty {
                                Divider().background(SeleneTheme.ink15)
                                Text("Community RAM-Tier Results").font(.caption.bold()).foregroundStyle(.cyan)
                                ForEach(verdicts.prefix(4)) { v in
                                    Text("• \(v.summary)").font(.caption).foregroundStyle(.white.opacity(0.85))
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

                        // Performance Pack + Lab + Snapshots (when profile exists)
                        if let profile {
                            performancePackCard(profile: profile, recipe: recipe)
                        }

                        if !recipe.notes.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Game Notes").font(.headline).foregroundStyle(.white)
                                ForEach(recipe.notes, id: \.self) { note in
                                    Text("• \(note)").font(.callout).foregroundStyle(.white.opacity(0.75))
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding(24)
                }
                .onChange(of: focusedStageActionID) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                        stageProxy.scrollTo("stage-\(id)", anchor: .center)
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                SeleneDecorativeIcon("desktopcomputer").font(.largeTitle).foregroundStyle(.white.opacity(0.5))
                Text("Select any Windows game to configure or play").foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private func heroBanner(recipe: Recipe, profile: Profile?) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let appID = recipe.steamAppID, let url = GamePortConsoleModel.steamHeroURL(appID: appID) {
                BoundedRemoteImage(url: url, maxPixelSize: 1600, client: .steamCDN) {
                    Color.white.opacity(0.06)
                }
                .frame(height: 190)
                .clipped()
                .overlay(
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                )
            } else {
                Color.white.opacity(0.07).frame(height: 130)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(recipe.title).font(.largeTitle.bold()).foregroundStyle(.white)
                HStack(spacing: 10) {
                    if let appID = recipe.steamAppID {
                        Text("Steam \(appID)").font(.caption.monospaced()).foregroundStyle(.white.opacity(0.8))
                    }
                    Text("Renderer: \((profile?.renderer ?? recipe.renderer).displayName)")
                        .font(.caption).foregroundStyle(.white.opacity(0.85))
                    if let profile {
                        Text("· Engine: \(profile.engineID)").font(.caption.monospaced()).foregroundStyle(.cyan)
                    }
                }
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func actionRow(recipe: Recipe, profile: Profile?) -> some View {
        HStack(spacing: 12) {
            if gp.installedEngines.isEmpty {
                Button {
                    gp.job("1-Click Setup") { k, p in try await k.guidedSetup(progress: p) }
                } label: {
                    Label("Set up GamePort first", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .overlay(stageFocusOverlay("primary-setup"))
                .id("stage-primary-setup")
            } else if let profile {
                if recipe.launch == .battlenet {
                    let bnInstalled = (try? gp.gameport.battleNet(for: profile.id).isInstalled) == true
                    if bnInstalled {
                        Button {
                            gp.job("Opening Battle.net (\(recipe.title))") { k, p in
                                _ = try k.openBattleNet(profile.id, progress: p)
                                return "Battle.net opened"
                            }
                        } label: {
                            Label("Open Battle.net", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .overlay(stageFocusOverlay("primary-battlenet-open"))
                        .id("stage-primary-battlenet-open")
                    } else {
                        Button {
                            gp.job("Installing Battle.net") { k, p in
                                _ = try await k.battleNet(for: profile.id).install(progress: p)
                                return "Battle.net installer launched"
                            }
                        } label: {
                            Label("Install Battle.net", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .overlay(stageFocusOverlay("primary-battlenet-install"))
                        .id("stage-primary-battlenet-install")
                    }
                } else {
                    Button {
                        gp.launchGame(profile: profile, recipe: recipe)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .overlay(stageFocusOverlay("primary-play"))
                    .id("stage-primary-play")

                    Button {
                        gp.job("Opening Steam") { k, p in _ = try k.openSteam(profile.id, progress: p); return "Steam opened" }
                    } label: {
                        Label("Open Steam", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .overlay(stageFocusOverlay("primary-open-steam"))
                    .id("stage-primary-open-steam")
                }

                Button {
                    gp.job("Stopping \(recipe.title)") { k, _ in try k.stop(profile.id); return "Stopped" }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered).controlSize(.large)
                .overlay(stageFocusOverlay("primary-stop"))
                .id("stage-primary-stop")

                if recipe.steamAppID != nil {
                    Button {
                        gp.job("Lab Benchmark (\(recipe.title))") { k, p in
                            let res = try await k.lab(profile.id, seconds: 45, progress: p)
                            if let stats = res.steady ?? res.whole {
                                return String(format: "%.0f FPS on %@ (%@)", stats.averageFPS, res.renderer.rawValue, res.verdict.rawValue)
                            }
                            return "Lab finished: \(res.verdict.rawValue)"
                        }
                    } label: {
                        Label("Benchmark FPS", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .overlay(stageFocusOverlay("primary-benchmark"))
                    .id("stage-primary-benchmark")
                }
            } else {
                Button {
                    gp.job("Setting up \(recipe.title)") { k, p in
                        try k.createProfile(recipeID: recipe.id, progress: p).id
                    }
                } label: {
                    Label("Set up Windows Environment", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .overlay(stageFocusOverlay("primary-create-profile"))
                .id("stage-primary-create-profile")
            }
        }
        .disabled(gp.busy != nil)
    }

    @ViewBuilder
    private func launchCard(profile: Profile, recipe: Recipe) -> some View {
        switch gp.launchState {
        case .startingSteam(let id) where id == profile.id:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Starting Windows Steam…").foregroundStyle(.white)
            }.padding(12).background(Color.blue.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
        case .waitingForGame(let id, let title) where id == profile.id:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Launching \(title)…").foregroundStyle(.white)
            }.padding(12).background(Color.blue.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
        case .preparing(let id, _) where id == profile.id:
            GameLaunchStatusPanel(profile: profile, recipe: recipe)
        case .running(let id, let sec, let fps) where id == profile.id:
            HStack(spacing: 8) {
                SeleneDecorativeIcon("play.circle.fill").foregroundStyle(.green)
                let fpsText = fps.map { " · \(Int($0.rounded())) FPS" } ?? ""
                Text("Running (\(sec)s)\(fpsText)").foregroundStyle(.white)
            }.padding(12).background(Color.green.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
        case .needsAttention(let id, let diagnosis) where id == profile.id:
            VStack(alignment: .leading, spacing: 10) {
                Label(diagnosis.headline, systemImage: "wrench.and.screwdriver.fill")
                    .font(.headline).foregroundStyle(.orange)
                Text(diagnosis.explanation).font(.callout).foregroundStyle(.white.opacity(0.8))
                ForEach(Array(diagnosis.actions.enumerated()), id: \.element.id) { index, action in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title).font(.callout.bold()).foregroundStyle(.white)
                            Text(action.detail).font(.caption).foregroundStyle(.white.opacity(0.7))
                        }
                        Spacer()
                        Button("Fix & Retry") {
                            gp.applyRecovery(action, to: profile, recipe: recipe, retry: true)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .overlay(stageFocusOverlay("recovery-fix-\(index)"))
                        .id("stage-recovery-fix-\(index)")
                    }
                }
                HStack {
                    Button("Copy Diagnostic Report") {
                        let report = gp.gameport.diagnosticReport(profileID: profile.id, diagnosis: diagnosis)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        gp.say("✓ Copied redacted diagnostic report")
                    }
                    .controlSize(.small)
                    .overlay(stageFocusOverlay("recovery-copy-report"))
                    .id("stage-recovery-copy-report")
                    Spacer()
                    Button("Dismiss") { gp.launchState = .idle }
                        .controlSize(.small)
                        .overlay(stageFocusOverlay("recovery-dismiss"))
                        .id("stage-recovery-dismiss")
                }
            }
            .padding(14)
            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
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
            VStack(alignment: .leading, spacing: 8) {
                if showObelisk {
                    HStack {
                        Label("Linux-supported anti-cheat (\(ac?.antiCheats.joined(separator: ", ") ?? "EAC/BattlEye")): can also run via Obelisk.",
                              systemImage: "shield.lefthalf.filled")
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        if let app = gp.externalEnv.obeliskApp {
                            Button("Run with Obelisk") { NSWorkspace.shared.open(app) }.controlSize(.small)
                        } else if let url = URL(string: ExternalEnvironment.obeliskWebsite) {
                            Link("Get Obelisk…", destination: url).font(.caption.bold())
                        }
                    }
                    .padding(4)
                    .overlay(stageFocusOverlay("ext-obelisk"))
                    .id("stage-ext-obelisk")
                }
                if showSiliconium {
                    HStack {
                        Label("Also supported by Siliconium (Plutonium / IW4X / CoD4X / BOIII).",
                              systemImage: "bolt.circle.fill")
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        if let app = gp.externalEnv.siliconiumApp {
                            Button("Run with Siliconium") { NSWorkspace.shared.open(app) }.controlSize(.small)
                        } else if let url = URL(string: ExternalEnvironment.siliconiumWebsite) {
                            Link("Get Siliconium…", destination: url).font(.caption.bold())
                        }
                    }
                    .padding(4)
                    .overlay(stageFocusOverlay("ext-siliconium"))
                    .id("stage-ext-siliconium")
                }
                if let macGame, let url = URL(string: "steam://rungameid/\(macGame.appID)") {
                    HStack {
                        Label("Installed in Mac Steam.", systemImage: "desktopcomputer")
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Button("Play in Mac Steam") { NSWorkspace.shared.open(url) }.controlSize(.small)
                    }
                    .padding(4)
                    .overlay(stageFocusOverlay("ext-mac-steam"))
                    .id("stage-ext-mac-steam")
                }
                if let cxBottle, let appID = recipe.steamAppID, gp.externalEnv.crossoverApp != nil {
                    HStack {
                        Label("Installed in CrossOver bottle \"\(cxBottle.name)\".", systemImage: "shippingbox")
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Button("1-Click Play via CrossOver") {
                            gp.launchCrossOverGame(CrossOverBottleLaunchItem(
                                bottleName: cxBottle.name,
                                bottlePath: cxBottle.path,
                                title: recipe.title,
                                kind: .steam(appID: appID)
                            ))
                        }.controlSize(.small)
                    }
                    .padding(4)
                    .overlay(stageFocusOverlay("ext-crossover"))
                    .id("stage-ext-crossover")
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private func bridgeCard(profile: Profile, recipe: Recipe, ac: AntiCheatEntry?) -> some View {
        if let appID = recipe.steamAppID, gp.bridgeStatus.overlayInstalled {
            let vac = SteamBridge.vacDecision(for: ac)
            let downloadedExe = gp.gameport.steamDepot.downloadedExecutable(appID: appID, preferredName: recipe.title)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Label("Zero Windows Steam (GamePort Bridge)", systemImage: "bolt.horizontal.circle.fill")
                        .font(.callout.bold()).foregroundStyle(.cyan)
                    Spacer()
                    if case .blocked = vac {
                        Text("VAC game · use Windows Steam").font(.caption).foregroundStyle(.orange)
                    } else if let exe = downloadedExe {
                        Button("Play via Bridge") {
                            gp.launchViaBridge(profile: profile, recipe: recipe, executable: exe)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!gp.bridgeStatus.isReadyToLaunch || gp.busy != nil)
                        .overlay(stageFocusOverlay("bridge-play"))
                        .id("stage-bridge-play")
                    } else {
                        Button(gp.steamDownload?.appID == appID && gp.steamDownload?.isActive == true ? "Show Download" : "Download Game") {
                            gp.startSteamDownload(appID: appID, title: recipe.title, origin: .console)
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .overlay(stageFocusOverlay("bridge-download"))
                        .id("stage-bridge-download")
                    }
                }
                if case .allowed = vac {
                    Text(downloadedExe != nil
                         ? "Depot ready (\(downloadedExe!.lastPathComponent)). \(gp.bridgeStatus.isReadyToLaunch ? "Connected to native Mac Steam." : "Install & run native Mac Steam.app to launch.")"
                         : "Downloads the Windows game in-app (sign in once with the Steam Mobile App QR code) without running Windows Steam.")
                    .font(.caption).foregroundStyle(.white.opacity(0.72))
                }
            }
            .padding(12)
            .background(Color.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var crossOverBottlesStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("1-Click CrossOver Bottle Games (\(gp.crossOverGames.count))", systemImage: "shippingbox.fill")
                .font(.caption.bold()).foregroundStyle(.orange)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(gp.crossOverGames.prefix(12)) { item in
                        Button {
                            gp.launchCrossOverGame(item)
                        } label: {
                            HStack(spacing: 6) {
                                SeleneDecorativeIcon("play.fill").font(.caption2)
                                Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                                Text("· \(item.bottleName)").font(.caption2).foregroundStyle(.white.opacity(0.65))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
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
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Epic Games, GOG & Heroic").font(.largeTitle.bold()).foregroundStyle(.white)
                    Text("Download Windows games natively at full macOS speed and launch straight on CrossOver.app (0 MB) or GamePort PowerKit — zero Epic Games Launcher or GOG Galaxy in RAM.")
                        .font(.callout).foregroundStyle(.white.opacity(0.75))

                    HStack(spacing: 12) {
                        // Epic Games card
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Epic Games (legendary \(EpicStorefront.version))", systemImage: "gamecontroller.fill")
                                .font(.headline).foregroundStyle(.purple)
                            Text(gp.epicSignedIn ? "Connected\(gp.epicAccount.map { " as \($0)" } ?? "") · \(gp.epicLibrary.count) Windows titles" : (gp.epicInstalled ? "Installed · Ready to sign in" : "Native arm64 binary · 13.5 MB"))
                                .font(.caption).foregroundStyle(.white.opacity(0.75))
                            HStack {
                                if !gp.epicInstalled {
                                    Button("Install legendary") {
                                        gp.job("Installing Epic legendary") { k, p in _ = try await k.epic.install(progress: p); return "Installed legendary" }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .overlay(stageFocusOverlay("epic-install"))
                                    .id("stage-epic-install")
                                } else if !gp.epicSignedIn {
                                    Button(L10n.text("Sign In to Epic")) {
                                        NSWorkspace.shared.open(EpicStorefront.loginURL)
                                        authPrompt = .epic
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .overlay(stageFocusOverlay("epic-signin"))
                                    .id("stage-epic-signin")
                                } else {
                                    Button("Refresh Library") { gp.refreshEpicLibrary() }
                                        .buttonStyle(.bordered)
                                        .overlay(stageFocusOverlay("epic-refresh"))
                                        .id("stage-epic-refresh")
                                    Button("Sign Out") { try? gp.gameport.epic.signOut(); gp.refresh() }
                                        .buttonStyle(.bordered)
                                        .overlay(stageFocusOverlay("epic-signout"))
                                        .id("stage-epic-signout")
                                }
                            }.disabled(gp.busy != nil)
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))

                        // GOG card
                        VStack(alignment: .leading, spacing: 8) {
                            Label("GOG (gogdl \(GOGStorefront.version) · DRM-Free)", systemImage: "opticaldisc.fill")
                                .font(.headline).foregroundStyle(.cyan)
                            Text(gp.gogSignedIn ? "Connected · DRM-free native downloads" : (gp.gogInstalled ? "Installed · Ready to sign in" : "Native arm64 binary · 11.1 MB"))
                                .font(.caption).foregroundStyle(.white.opacity(0.75))
                            HStack {
                                if !gp.gogInstalled {
                                    Button("Install gogdl") {
                                        gp.job("Installing GOG gogdl") { k, p in _ = try await k.gog.install(progress: p); return "Installed gogdl" }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .overlay(stageFocusOverlay("gog-install"))
                                    .id("stage-gog-install")
                                } else if !gp.gogSignedIn {
                                    Button(L10n.text("Sign In to GOG")) {
                                        NSWorkspace.shared.open(GOGStorefront.loginURL)
                                        authPrompt = .gog
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .overlay(stageFocusOverlay("gog-signin"))
                                    .id("stage-gog-signin")
                                } else {
                                    TextField("GOG Game ID", text: $gogDownloadID).textFieldStyle(.roundedBorder).frame(maxWidth: 130)
                                    Button("Download") {
                                        let id = gogDownloadID
                                        gogDownloadID = ""
                                        gp.downloadGOGGame(gameID: id)
                                    }.buttonStyle(.borderedProminent).disabled(gogDownloadID.trimmingCharacters(in: .whitespaces).isEmpty)
                                    Button("Sign Out") { gp.gameport.gog.signOut(); gp.refresh() }
                                        .buttonStyle(.bordered)
                                        .overlay(stageFocusOverlay("gog-signout"))
                                        .id("stage-gog-signout")
                                }
                            }.disabled(gp.busy != nil)
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }

                    let games = mergedEpicAndGOGGames
                    if !games.isEmpty {
                        Text("Your Epic, GOG & Heroic Library (\(games.count))").font(.headline).foregroundStyle(.white)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                            ForEach(Array(games.enumerated()), id: \.element.id) { idx, game in
                                VStack(alignment: .leading, spacing: 8) {
                                    if let url = game.artworkURL, RemoteMediaURL.isPublicHTTPS(url) {
                                        BoundedRemoteImage(url: url, maxPixelSize: 600) {
                                            Color.white.opacity(0.08)
                                        }
                                        .frame(height: 120).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                    Text(game.title).font(.callout.bold()).foregroundStyle(.white).lineLimit(1)
                                    Text(game.store.displayName).font(.caption2).foregroundStyle(.white.opacity(0.65))
                                    HStack {
                                        if game.isInstalled {
                                            Button {
                                                gp.launchStorefrontGame(game)
                                            } label: {
                                                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(.borderedProminent).controlSize(.small)
                                        } else if game.store == .epic {
                                            Button {
                                                gp.downloadEpicGame(game)
                                            } label: {
                                                Label("Download", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(.bordered).controlSize(.small)
                                        }
                                    }.disabled(gp.busy != nil)
                                }
                                .padding(12)
                                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(stageFocusOverlay("storefront-card-\(idx)", cornerRadius: 12))
                                .id("stage-storefront-card-\(idx)")
                            }
                        }
                    }
                }
                .padding(24)
            }
            .onChange(of: focusedStageActionID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                    proxy.scrollTo("stage-\(id)", anchor: .center)
                }
            }
        }
    }

    private var crossOverStage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("CrossOver Mode (0 MB Engine & 1-Click Bottles)").font(.largeTitle.bold()).foregroundStyle(.white)
                    if let cx = gp.crossOverInstallation {
                        HStack(spacing: 12) {
                            SeleneDecorativeIcon("checkmark.seal.fill").font(.title2).foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("CrossOver \(cx.version ?? "") connected at \(cx.appURL.path)").font(.headline).foregroundStyle(.white)
                                Text("Available as a 0 MB system engine for all PowerKit, Epic, GOG & Steam Bridge games — plus 1-click bottle launch below.")
                                    .font(.caption).foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        HStack(spacing: 12) {
                            SeleneDecorativeIcon("sparkles").font(.title2).foregroundStyle(.cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("CrossOver.app not installed — GamePort PowerKit is active").font(.headline).foregroundStyle(.white)
                                Text("You don't need CrossOver! GamePort PowerKit runs your games with free built-in engines, DXMT/DXVK/D3DMetal, and APFS snapshots.")
                                    .font(.caption).foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if !gp.crossOverGames.isEmpty {
                        Text("Discovered CrossOver Bottle Games (\(gp.crossOverGames.count))").font(.headline).foregroundStyle(.white)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                            ForEach(Array(gp.crossOverGames.enumerated()), id: \.element.id) { idx, item in
                                VStack(alignment: .leading, spacing: 8) {
                                    if case .steam(let appID) = item.kind, let url = GamePortConsoleModel.steamHeroURL(appID: appID) {
                                        BoundedRemoteImage(url: url, maxPixelSize: 600, client: .steamCDN) {
                                            Color.orange.opacity(0.12)
                                        }
                                        .frame(height: 100).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                    Text(item.title).font(.callout.bold()).foregroundStyle(.white).lineLimit(1)
                                    Text("Bottle: \(item.bottleName)").font(.caption2).foregroundStyle(.orange)
                                    Button {
                                        gp.launchCrossOverGame(item)
                                    } label: {
                                        Label("1-Click Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.borderedProminent).controlSize(.small)
                                }
                                .padding(12)
                                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(stageFocusOverlay("crossover-card-\(idx)", cornerRadius: 12))
                                .id("stage-crossover-card-\(idx)")
                            }
                        }
                    }
                }
                .padding(24)
            }
            .onChange(of: focusedStageActionID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                    proxy.scrollTo("stage-\(id)", anchor: .center)
                }
            }
        }
    }

    private var storefrontGamesStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("1-Click Epic / GOG / Heroic Games (\(gp.storefrontGames.count))", systemImage: "gamecontroller.fill")
                .font(.caption.bold()).foregroundStyle(.purple)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(gp.storefrontGames.prefix(12)) { game in
                        Button {
                            gp.launchStorefrontGame(game)
                        } label: {
                            HStack(spacing: 6) {
                                SeleneDecorativeIcon("play.fill").font(.caption2)
                                Text(game.title).font(.caption.weight(.semibold)).lineLimit(1)
                                Text("· \(game.store.displayName)").font(.caption2).foregroundStyle(.white.opacity(0.65))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.purple.opacity(0.22), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func performancePackCard(profile: Profile, recipe: Recipe) -> some View {
        let snaps = gp.snapshots(for: profile)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Apple Silicon Performance Pack & Safety Net").font(.headline).foregroundStyle(.white)
            HStack(spacing: 16) {
                Picker("Renderer", selection: Binding<Renderer>(
                    get: { profile.renderer ?? recipe.renderer },
                    set: { r in gp.updateProfile(profile.id) { $0.renderer = r } }
                )) {
                    ForEach(Renderer.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                .frame(maxWidth: 220)
                .padding(4)
                .overlay(stageFocusOverlay("perf-renderer"))
                .id("stage-perf-renderer")

                Picker("Scaling", selection: Binding<Int>(
                    get: { profile.retinaMode == nil ? 0 : (profile.retinaMode == true ? 2 : 1) },
                    set: { v in gp.updateProfile(profile.id) { $0.retinaMode = v == 0 ? nil : (v == 2) } }
                )) {
                    Text("Auto").tag(0)
                    Text("1× Native (Faster)").tag(1)
                    Text("Retina HiDPI").tag(2)
                }
                .frame(maxWidth: 220)
                .padding(4)
                .overlay(stageFocusOverlay("perf-scaling"))
                .id("stage-perf-scaling")

                Picker("Runner", selection: Binding<ExecutionRunner>(
                    get: { profile.executionRunner ?? .rosetta },
                    set: { r in gp.updateProfile(profile.id) { $0.executionRunner = r == .rosetta ? nil : r } }
                )) {
                    ForEach(ExecutionRunner.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 200)
                .padding(4)
                .overlay(stageFocusOverlay("perf-runner"))
                .id("stage-perf-runner")
            }

            HStack(spacing: 20) {
                Toggle("P-Cores", isOn: Binding(
                    get: { profile.performanceCores ?? true },
                    set: { on in gp.updateProfile(profile.id) { $0.performanceCores = on } }
                ))
                .padding(4)
                .overlay(stageFocusOverlay("perf-pcores"))
                .id("stage-perf-pcores")

                Toggle("MetalFX", isOn: Binding(
                    get: { profile.metalFX == true },
                    set: { on in gp.updateProfile(profile.id) { $0.metalFX = on ? true : nil } }
                ))
                .padding(4)
                .overlay(stageFocusOverlay("perf-metalfx"))
                .id("stage-perf-metalfx")

                Toggle("x87sidecar", isOn: Binding(
                    get: { profile.x87Acceleration == true },
                    set: { on in gp.updateProfile(profile.id) { $0.x87Acceleration = on ? true : nil } }
                ))
                .padding(4)
                .overlay(stageFocusOverlay("perf-x87"))
                .id("stage-perf-x87")

                Toggle("Metal HUD", isOn: Binding(
                    get: { profile.metalHUD },
                    set: { on in gp.updateProfile(profile.id) { $0.metalHUD = on } }
                ))
                .padding(4)
                .overlay(stageFocusOverlay("perf-metalhud"))
                .id("stage-perf-metalhud")
            }.foregroundStyle(.white)

            Divider().background(SeleneTheme.ink15)

            let blockReason = gp.maintenanceBlockReason(profileID: profile.id, appID: recipe.steamAppID)
            let canMutate = blockReason == nil
            let uninstallPlan = gp.uninstallPlan(profileID: profile.id, steamAppID: recipe.steamAppID)

            HStack {
                Text("APFS Snapshots (\(snaps.count))").font(.callout.bold()).foregroundStyle(.white)
                Spacer()
                Button("Snapshot Now") {
                    gp.job("Snapshot \(profile.id)") { k, _ in try k.snapshot(profile.id).name }
                }
                .controlSize(.small).disabled(!canMutate)
                .overlay(stageFocusOverlay("perf-snapshot"))
                .id("stage-perf-snapshot")
                Button("Copy Diagnostic Report") {
                    let report = gp.gameport.diagnosticReport(profileID: profile.id)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    gp.say("✓ Copied redacted diagnostic report")
                }
                .controlSize(.small)
                .overlay(stageFocusOverlay("perf-copy-report"))
                .id("stage-perf-copy-report")
                if !uninstallPlan.isEmpty {
                    Button("Uninstall…", role: .destructive) {
                        preserveSavesOnUninstall = true
                        confirmFocus = .cancel
                        confirmation = .uninstall(
                            title: recipe.title,
                            profileID: profile.id,
                            steamAppID: recipe.steamAppID,
                            plan: uninstallPlan
                        )
                    }
                    .controlSize(.small).disabled(!canMutate)
                    .overlay(stageFocusOverlay("perf-uninstall"))
                    .id("stage-perf-uninstall")
                }
            }

            GamePortSnapshotListView(
                snapshots: snaps,
                disabled: !canMutate,
                blockReason: blockReason?.explanation,
                style: .console,
                onRestore: { snapshot in
                    gp.restoreSnapshot(
                        snapshot,
                        for: profile,
                        title: recipe.title,
                        appID: recipe.steamAppID
                    )
                },
                onRequestDelete: { snapshot in
                    confirmFocus = .cancel
                    confirmation = .deleteSnapshot(profile, snapshot, recipe.steamAppID)
                }
            )
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Steam Store Search

    private func runSteamSearch() {
        let q = steamSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let id = SteamStore.parseAppID(q) {
            searchingSteam = true
            Task {
                let title = (try? await SteamStore.fetchTitle(appID: id)) ?? "Steam Game \(id)"
                await MainActor.run {
                    steamResults = [SteamStore.SearchResult(id: id, name: title)]
                    searchingSteam = false
                }
            }
            return
        }
        searchingSteam = true
        Task {
            let results = (try? await SteamStore.search(q)) ?? []
            await MainActor.run {
                steamResults = results
                searchingSteam = false
            }
        }
    }
}
