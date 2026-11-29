import SwiftUI
import NXLibraryCore

/// Add a Windows game, on Add game's first step: an installer (`.exe`, `.msi`) or a game's own `.exe` gets a
/// Windows environment of its own (`GamePortConsoleModel.addWindowsGame`) and lands in the library.
extension AddGameView {
    /// The add is under way: its job is the one GamePort is running.
    private var windowsAdding: Bool { windowsJob != nil && hub.busy == windowsJob }

    /// How the last add ended, when it failed.
    private var windowsFailure: String? {
        guard windowsJob != nil, !windowsAdding, let line = hub.statusLog.last, line.hasPrefix("✗") else { return nil }
        return String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    var windowsRows: [AddGameRow] {
        let hasEngine = hub.preferredWindowsEngineID() != nil
        guard let draft = windowsDraft else {
            return [AddGameRow(id: "windowsGame", kind: .action(chooseWindowsFile), icon: .monitor,
                               title: L10n.text("Add a Windows game"),
                               about: hasEngine ? L10n.text("Its installer (.exe or .msi) or the game’s own .exe. It gets a Windows environment of its own.")
                                   : L10n.text("Set up Windows games first, in Windows Games."),
                               enabled: hasEngine)]
        }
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
