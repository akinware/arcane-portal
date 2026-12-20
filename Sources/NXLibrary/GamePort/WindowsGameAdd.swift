import AppKit
import GamePortKit
import NXLibraryCore
import UniformTypeIdentifiers

/// A Windows file the player picked in Add Game, before it is added: what it is and what the game is called.
struct WindowsGameDraft: Equatable {
    var file: URL
    /// The file installs the game (run it, then play what it installed); otherwise it is the game itself.
    var isInstaller: Bool
    var title: String

    init(file: URL) {
        self.file = file
        isInstaller = WindowsProgramFile.looksLikeInstaller(file)
        title = WindowsProgramFile.suggestedTitle(for: file)
    }

    /// An `.msi` is always an installer.
    var canBeTheGame: Bool { file.pathExtension.lowercased() == "exe" }

    /// A file a Windows game can be added from (`.exe`, `.msi`).
    static func accepts(_ file: URL) -> Bool {
        WindowsProgramFile.extensions.contains(file.pathExtension.lowercased())
    }
}

/// The profile a background job made, handed back to the main actor.
@MainActor
private final class AddedProfile {
    var id: String?
}

extension GamePortConsoleModel {
    /// The open panel for a Windows game's installer or program.
    static func chooseWindowsFile(message: String, programsOnly: Bool = false, in folder: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = L10n.text("Choose")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let extensions = programsOnly ? ["exe"] : Array(WindowsProgramFile.extensions).sorted()
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        if let folder { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Adds the game in its own new Windows environment: runs its installer and waits for it to close, or plays
    /// its program where it is. Returns the job's title (the status line says how it went), or nil when GamePort is
    /// busy with something else. `added` gets the new game's tile once it is in the library.
    @discardableResult
    func addWindowsGame(_ draft: WindowsGameDraft, added: @escaping @MainActor (UnifiedHubGame?) -> Void) -> String? {
        guard busy == nil else { return nil }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // The suggested name untouched: GamePort names the game after the folder its installer made.
        let named = title.isEmpty || title == WindowsProgramFile.suggestedTitle(for: draft.file) ? nil : title
        let name = named ?? draft.file.lastPathComponent
        let jobTitle = draft.isInstaller ? "Installing \(name)" : "Adding \(name)"
        let newProfile = AddedProfile()
        let engineID = preferredWindowsEngineID()
        job(jobTitle, then: { [weak self] in
            added(newProfile.id.flatMap { id in self?.unifiedGamesByID[UnifiedHubGame.stableUUID(for: "hub:profile:\(id)")] })
        }) { kit, progress in
            if draft.isInstaller {
                let result = try kit.installWindowsGame(installer: draft.file, title: named, engineID: engineID, progress: progress)
                await MainActor.run { newProfile.id = result.profile.id }
                guard let program = result.profile.program else {
                    return "\(result.profile.title) is in the library. The installer added no program GamePort could find: choose it in the game's Options."
                }
                return "\(result.profile.title) is in the library: Play starts \(program.path)"
            }
            let profile = try kit.addWindowsGame(executable: draft.file, title: named, engineID: engineID, progress: progress)
            await MainActor.run { newProfile.id = profile.id }
            return "\(profile.title) is in the library"
        }
        return jobTitle
    }

    /// Options → Choose Program: the `.exe` Play starts in a game added by hand.
    func chooseProgram(for profile: Profile) {
        let current = profile.program?.file(prefix: gameport.profiles.prefix(profile.id)).deletingLastPathComponent()
        let driveC = gameport.profiles.prefix(profile.id).appendingPathComponent("drive_c", isDirectory: true)
        guard let file = Self.chooseWindowsFile(message: L10n.format("Choose the program that starts %@.", [profile.title]),
                                                programsOnly: true, in: current ?? driveC) else { return }
        job("Choosing the program of \(profile.title)") { kit, _ in
            let updated = try kit.setProgram(profile.id, executable: file)
            return "Play starts \(updated.program?.path ?? file.lastPathComponent)"
        }
    }

    /// Options → Run EXE in Prefix: runs a patch, mod installer, or helper `.exe`/`.msi` inside the game's Windows prefix.
    /// Never modifies `profile.program` for recipe-backed profiles (`profile.recipeID != nil`).
    func runInstaller(in profile: Profile) {
        let driveC = prefixDriveC(for: profile)
        let startFolder = FileManager.default.fileExists(atPath: driveC.path) ? driveC : nil
        guard let file = Self.chooseWindowsFile(
            message: L10n.format("Choose an installer to run for %@.", [profile.title]),
            in: startFolder
        ) else { return }
        clearGameError(forProfileID: profile.id)
        job(
            "Running \(file.lastPathComponent)",
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not run \(file.lastPathComponent) inside \(profile.title)'s prefix. Try again."
                )
                self.setGameError(
                    forProfileID: profile.id,
                    title: "Could not run \(file.lastPathComponent)",
                    message: message,
                    retry: { [weak self] in self?.runInstaller(in: profile) }
                )
            }
        ) { kit, progress in
            let added = try kit.runInstaller(profile.id, installer: file, progress: progress)
            if profile.recipeID == nil, profile.program == nil, let first = added.first {
                let updated = try kit.setProgram(profile.id, executable: first)
                return "Play starts \(updated.program?.path ?? first.lastPathComponent)"
            }
            return added.isEmpty ? "\(file.lastPathComponent) closed" : "\(file.lastPathComponent) closed and added \(added.count) program\(added.count == 1 ? "" : "s")"
        }
    }
}
