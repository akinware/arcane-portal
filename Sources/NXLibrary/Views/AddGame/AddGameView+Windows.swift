import SwiftUI
import GamePortKit
import NXLibraryCore

/// Store and verification filters for browsing GamePort's Windows recipe catalog inside Add Game.
enum WindowsCatalogFilter: String, CaseIterable {
    case all = "All"
    case verified = "Verified"
    case mySteam = "My Steam"
    case battlenet = "Battle.net"
    case ready = "Ready"
}

/// Add a Windows game, on Add game's first step: an installer (`.exe`, `.msi`) or a game's own `.exe`,
/// browsing GamePort's Windows recipe catalog, or searching the Steam Store to add any Windows Steam title.
extension AddGameView {
    /// The add is under way: its job is the one GamePort is running.
    private var windowsAdding: Bool { windowsJob != nil && hub.busy == windowsJob }

    /// How the last add ended, when it failed.
    private var windowsFailure: String? {
        guard windowsJob != nil, !windowsAdding, let line = hub.statusLog.last, line.hasPrefix("✗") else { return nil }
        return String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    private var filteredWindowsRecipes: [Recipe] {
        let base: [Recipe]
        switch windowsCatalogFilter {
        case .all:
            base = hub.recipes
        case .verified:
            base = hub.recipes.filter { $0.status == .verified }
        case .mySteam:
            base = hub.matchedOwnedSteamRecipes
        case .battlenet:
            base = hub.recipes.filter { $0.launch == .battlenet }
        case .ready:
            let installedIDs = Set(hub.profiles.compactMap(\.recipeID))
            base = hub.recipes.filter { installedIDs.contains($0.id) }
        }
        let q = windowsCatalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(base.prefix(40)) }
        let words = q.lowercased().split(separator: " ").map(String.init)
        return Array(base.filter { recipe in
            let hay = "\(recipe.title) \(recipe.id) \(recipe.steamAppID.map(String.init) ?? "")".lowercased()
            return words.allSatisfy { hay.contains($0) }
        }.prefix(40))
    }

    var windowsRows: [AddGameRow] {
        let hasEngine = hub.preferredWindowsEngineID() != nil
        if let draft = windowsDraft {
            return windowsDraftRows(draft: draft, hasEngine: hasEngine)
        }
        var rows: [AddGameRow] = [
            AddGameRow(id: "windowsGame", kind: .action(chooseWindowsFile), icon: .monitor,
                       title: L10n.text("Add a Windows game"),
                       about: hasEngine
                           ? L10n.text("Its installer (.exe or .msi) or the game’s own .exe. It gets a Windows environment of its own.")
                           : "Set up a Windows engine first in Settings → Windows (GamePort).",
                       enabled: hasEngine),
            AddGameRow(id: "windowsSteamSearch", kind: .action {
                editing = nil
                showAddSteam = true
            }, icon: .search,
                       title: "Search Steam for a Windows game…",
                       about: "Search the Steam Store or paste an App ID / URL to add any Windows Steam title.",
                       enabled: hub.busy == nil),
        ]
        if !hasEngine {
            rows.append(AddGameRow(id: "windowsEngineSetup", kind: .action {
                close {
                    porting.addGameDidLeave()
                    router.openSettings(.gamePort)
                }
            }, icon: .settings,
                                   title: "Set up Windows engines…",
                                   about: "Opens Settings → Windows (GamePort) for 1-Click Guided Setup, Epic, and GOG.",
                                   compact: true))
        }
        let catalogAbout = windowsCatalogOpen
            ? "Hide the Windows recipe catalog."
            : "Browse \(hub.recipes.count) supported Windows recipes by store or verification status."
        rows.append(AddGameRow(id: "windowsCatalogToggle", kind: .action {
            windowsCatalogOpen.toggle()
            if windowsCatalogOpen { hub.refresh() }
        }, icon: .collections,
                               title: windowsCatalogOpen ? "Hide Windows recipe catalog" : "Browse Windows recipe catalog",
                               about: catalogAbout,
                               compact: true))
        if windowsCatalogOpen {
            rows += windowsCatalogRows(hasEngine: hasEngine)
        }
        return rows
    }

    private func windowsDraftRows(draft: WindowsGameDraft, hasEngine: Bool) -> [AddGameRow] {
        var rows = [AddGameRow(id: "windowsHeading", kind: .heading, title: L10n.text("Windows game"))]
        let file = draft.file.lastPathComponent
        if windowsAdding {
            // The installer's own window is up once GamePort says it runs it; before, the environment is being made.
            let installing = draft.isInstaller && hub.statusLog.last?.contains("Running \(file)") == true
            rows.append(AddGameRow(id: "windowsWorking", kind: .note,
                                   title: installing ? L10n.format("Finish %@ in its window. The game is added when it closes.", [file])
                                       : L10n.text("Preparing its Windows environment. The first time takes a minute or two.")))
            if let line = hub.statusLog.last?.trimmingCharacters(in: .whitespaces), !line.isEmpty {
                rows.append(AddGameRow(id: "windowsStatus", kind: .note, title: line))
            }
            return rows
        }
        let busy = hub.busy
        rows.append(AddGameRow(id: "windowsAdd", kind: .action(addWindowsDraft), icon: .add,
                               title: draft.isInstaller ? L10n.text("Install and add to library") : L10n.text("Add to library"),
                               about: busy.map { L10n.format("Windows Games is busy: %@", [$0]) }
                                   ?? (draft.isInstaller ? L10n.format("Runs %@ in a new Windows environment.", [file])
                                       : L10n.text("Plays it where it is, in a new Windows environment.")),
                               enabled: busy == nil && hasEngine))
        if let failure = windowsFailure {
            rows.append(AddGameRow(id: "windowsFailed", kind: .warning(action: nil),
                                   title: L10n.text("The game was not added"), about: failure))
        }
        rows.append(AddGameRow(id: "windowsTitle",
                               kind: .field(Binding(get: { windowsDraft?.title ?? "" }, set: { windowsDraft?.title = $0 }),
                                            placeholder: L10n.text("Game name")),
                               title: L10n.text("Name"), compact: true))
        if draft.canBeTheGame {
            let values = [L10n.text("Installs the game"), L10n.text("Is the game")]
            rows.append(AddGameRow(id: "windowsKind",
                                   kind: .choice(values: values, index: draft.isInstaller ? 0 : 1,
                                                 select: { windowsDraft?.isInstaller = $0 == 0 }),
                                   title: file, compact: true))
        }
        rows.append(AddGameRow(id: "windowsChange", kind: .action(chooseWindowsFile), icon: .folder,
                               title: L10n.text("Choose another file"),
                               about: (draft.file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                               compact: true))
        return rows
    }

    private func windowsCatalogRows(hasEngine: Bool) -> [AddGameRow] {
        var rows: [AddGameRow] = [
            AddGameRow(id: "windowsCatalogHeading", kind: .heading, title: "Windows recipe catalog"),
        ]
        let filters = WindowsCatalogFilter.allCases
        let filterIndex = filters.firstIndex(of: windowsCatalogFilter) ?? 0
        rows.append(AddGameRow(
            id: "windowsCatalogFilter",
            kind: .choice(values: filters.map(\.rawValue), index: filterIndex, select: { index in
                guard filters.indices.contains(index) else { return }
                windowsCatalogFilter = filters[index]
            }),
            title: "Filter",
            about: "Filter recipes by store or verification status.",
            compact: true
        ))
        rows.append(AddGameRow(
            id: "windowsCatalogSearch",
            kind: .field($windowsCatalogQuery, placeholder: "Title, recipe ID, or Steam App ID"),
            title: "Search catalog",
            compact: true
        ))
        let matches = filteredWindowsRecipes
        if matches.isEmpty {
            rows.append(AddGameRow(
                id: "windowsCatalogEmpty",
                kind: .note,
                title: "No Windows recipes match this filter. Try another filter or search the Steam Store above."
            ))
            return rows
        }
        let busy = hub.busy
        if let busy {
            let detail = hub.statusLog.last?.trimmingCharacters(in: .whitespaces)
            let statusText = (detail.map { !$0.isEmpty } == true) ? "\(busy) · \(detail!)" : busy
            rows.append(AddGameRow(id: "windowsCatalogBusy", kind: .note, title: statusText))
        }
        for recipe in matches {
            let existingProfile = hub.profile(for: recipe)
            let fps = recipe.steamAppID.flatMap { hub.communityVerdicts[$0]?.first?.avgFPS }
            var parts: [String] = []
            if existingProfile != nil { parts.append("Ready") }
            else if recipe.status == .verified { parts.append("Verified") }
            if recipe.launch == .battlenet { parts.append("Battle.net") }
            else if let appID = recipe.steamAppID { parts.append("Steam \(appID)") }
            parts.append(recipe.renderer.rawValue.uppercased())
            if let fps { parts.append("\(Int(fps.rounded())) FPS") }
            rows.append(AddGameRow(
                id: "windowsRecipe:\(recipe.id)",
                kind: .action { addOrOpenWindowsRecipe(recipe) },
                icon: existingProfile != nil ? .check : .add,
                title: recipe.title,
                about: parts.joined(separator: " · "),
                enabled: existingProfile != nil || (hasEngine && busy == nil),
                compact: true,
                checked: existingProfile != nil
            ))
        }
        return rows
    }

    private func addOrOpenWindowsRecipe(_ recipe: Recipe) {
        if let profile = hub.profile(for: recipe) {
            let gameID = UnifiedHubGame.stableUUID(for: "hub:profile:\(profile.id)")
            close { leave() }
            router.requestSpotlightSelect(gameID)
            return
        }
        guard hub.preferredWindowsEngineID() != nil, hub.busy == nil else { return }
        editing = nil
        let recipeID = recipe.id
        let title = recipe.title
        hub.job("Setting up \(title)", then: {
            guard let created = hub.profiles.first(where: { $0.recipeID == recipeID }) else { return }
            let gameID = UnifiedHubGame.stableUUID(for: "hub:profile:\(created.id)")
            if router.route == .addGame { close { leave() } }
            router.requestSpotlightSelect(gameID)
        }) { kit, progress in
            try kit.createProfile(recipeID: recipeID, progress: progress).id
        }
    }

    func runWindowsSteamSearch() {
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

    func addSteamSearchResult(_ item: SteamStore.SearchResult) {
        do {
            let added = try hub.gameport.addCustomSteamGame(appID: item.id, title: item.name, renderer: .dxmt)
            hub.refresh()
            showAddSteam = false
            hub.say("✓ \(L10n.format("Added %@", [added.title]))")
            windowsCatalogOpen = true
            windowsCatalogFilter = .all
            windowsCatalogQuery = added.title
            focusedID = "windowsRecipe:\(added.id)"
        } catch {
            hub.say("✗ \(error)")
        }
    }

    func chooseWindowsFile() {
        guard let file = GamePortConsoleModel.chooseWindowsFile(
            message: L10n.text("Choose the game’s installer, or the .exe that starts it."),
            in: windowsDraft?.file.deletingLastPathComponent()) else { return }
        pickWindowsFile(file)
    }

    func pickWindowsFile(_ file: URL) {
        windowsJob = nil
        windowsDraft = WindowsGameDraft(file: file)
        focusedID = "windowsAdd"
    }

    private func addWindowsDraft() {
        guard let draft = windowsDraft else { return }
        editing = nil
        windowsJob = hub.addWindowsGame(draft) { game in
            windowsDraft = nil
            windowsJob = nil
            guard let game else { return }
            if router.route == .addGame { close { leave() } }
            router.requestSpotlightSelect(game.id)
        }
        focusedID = nil
    }
}
