import AppKit
import Foundation
import GamePortKit
import NXLibraryCore

/// Built-in Wine utilities that can be launched inside a profile's prefix through `GamePortKit`.
enum WineTool: String, Sendable, Equatable {
    case winecfg

    var displayName: String {
        switch self {
        case .winecfg: return "Wine Configuration (winecfg)"
        }
    }

    var arguments: [String] {
        switch self {
        case .winecfg: return ["winecfg"]
        }
    }

    var logName: String {
        switch self {
        case .winecfg: return "winecfg.log"
        }
    }
}

/// Errors surfaced when launching Wine prefix tools or resolving prefix folders.
enum WinePrefixToolError: LocalizedError, Equatable, Sendable {
    case winetricksNotInstalled(searchedPaths: [String])
    case driveCNotFound(path: String)
    case toolFailed(tool: String, exitCode: Int32, detail: String?)

    var errorDescription: String? {
        switch self {
        case .winetricksNotInstalled(let searchedPaths):
            return WinetricksVerbParser.missingBinaryMessage(searchedPaths: searchedPaths)
        case .driveCNotFound(let path):
            return "Could not find the Windows C: drive folder at \(path). Launch or set up the game once so its prefix is created, then try again."
        case .toolFailed(let tool, let exitCode, let detail):
            if let detail, !detail.isEmpty {
                return "\(tool) exited with code \(exitCode): \(detail)"
            }
            return "\(tool) exited with code \(exitCode). Check the Windows Games status log for details."
        }
    }
}

extension GamePort {
    /// Candidate locations for `winetricks` for `profileID`: the engine's declared `winetricks` component
    /// (from `EngineManifest.components`) followed by standard Homebrew and system install paths.
    func winetricksCandidateURLs(for profileID: String) throws -> [URL] {
        let runner = try runner(for: profileID)
        var candidates: [URL] = []
        if let component = runner.engine.manifest.components.first(where: { $0.name.lowercased() == "winetricks" }) {
            let relative = component.place ?? "tools/winetricks"
            candidates.append(runner.engine.root.appendingPathComponent(relative))
        }
        candidates.append(contentsOf: [
            URL(fileURLWithPath: "/opt/homebrew/bin/winetricks"),
            URL(fileURLWithPath: "/usr/local/bin/winetricks"),
            URL(fileURLWithPath: "/usr/bin/winetricks"),
        ])
        return candidates
    }

    /// Resolves the `winetricks` binary for `profileID`, or `nil` if not installed.
    func locateWinetricks(for profileID: String) throws -> URL? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        for url in try winetricksCandidateURLs(for: profileID) {
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                return url
            }
        }
        return nil
    }

    /// Launches a Wine utility (`winecfg`) inside `profileID`'s prefix using `GamePortKit`'s `WineRunner`,
    /// keeping `WINEPREFIX`, `WINE`, and `WINESERVER` owned by `GamePortKit`.
    func runWineTool(_ profileID: String, tool: WineTool, progress: ProgressHandler? = nil) throws {
        let runner = try runner(for: profileID)
        progress?("Launching \(tool.displayName)…")
        let process = try runner.spawn(tool.arguments, sync: SyncMode.none, logName: tool.logName)
        process.waitUntilExit()
        try runner.waitForServer()
        if process.terminationStatus != 0 {
            throw WinePrefixToolError.toolFailed(
                tool: tool.displayName,
                exitCode: process.terminationStatus,
                detail: nil
            )
        }
    }

    /// Executes `winetricks` verbs inside `profileID`'s prefix using the environment built by `GamePortKit`'s `WineRunner`.
    func runWinetricks(_ profileID: String, verbs: [String], progress: ProgressHandler? = nil) throws {
        let validated = try WinetricksVerbParser.validate(verbs)
        let runner = try runner(for: profileID)
        let candidates = try winetricksCandidateURLs(for: profileID)
        guard let winetricksURL = try locateWinetricks(for: profileID) else {
            throw WinePrefixToolError.winetricksNotInstalled(searchedPaths: candidates.map(\.path))
        }

        var env = try runner.environment(sync: SyncMode.none)
        env["WINE"] = runner.engine.wine.path
        env["WINESERVER"] = runner.engine.wineServer.path
        let wineBinDir = runner.engine.wine.deletingLastPathComponent().path
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = [wineBinDir, "/opt/homebrew/bin", "/usr/local/bin", basePath].joined(separator: ":")

        try FileManager.default.createDirectory(at: runner.logs, withIntermediateDirectories: true)
        let logURL = runner.logs.appendingPathComponent("winetricks.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer { try? logHandle.close() }

        progress?("Running Winetricks (\(validated.joined(separator: " ")))…")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [winetricksURL.path, "-q"] + validated
        process.environment = env
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        process.waitUntilExit()
        try runner.waitForServer()

        if process.terminationStatus != 0 {
            let tail = Self.lastMeaningfulLine(in: logURL)
            throw WinePrefixToolError.toolFailed(
                tool: "Winetricks",
                exitCode: process.terminationStatus,
                detail: tail
            )
        }
    }

    private static func lastMeaningfulLine(in logURL: URL) -> String? {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = lines.last else { return nil }
        return last.count > 220 ? String(last.prefix(220)) + "…" : last
    }
}

extension GamePortConsoleModel {
    /// Resolves the `drive_c` folder for any GamePort profile.
    func prefixDriveC(for profile: Profile) -> URL {
        gameport.profiles.prefix(profile.id).appendingPathComponent("drive_c", isDirectory: true)
    }

    /// Resolves the `drive_c` folder for any GamePort profile or CrossOver bottle.
    /// Keeps `installPlace(for:)` focused on game install locations for Details size and store metadata.
    func prefixDriveC(for game: UnifiedHubGame) -> URL? {
        switch game.kind {
        case .profile(let profile, _):
            return prefixDriveC(for: profile)
        case .crossOverBottle(let item):
            return item.bottlePath.appendingPathComponent("drive_c", isDirectory: true)
        case .ownedSteam, .highball, .storefront:
            return nil
        }
    }

    /// Opens a GamePort profile's `drive_c` folder in Finder (falling back to the prefix folder if `drive_c` is not created yet).
    func openDriveC(for profile: Profile) {
        let driveC = prefixDriveC(for: profile)
        let prefix = gameport.profiles.prefix(profile.id)
        if FileManager.default.fileExists(atPath: driveC.path) {
            clearGameError(forProfileID: profile.id)
            NSWorkspace.shared.open(driveC)
            say("✓ Opened C: drive in Finder (\(driveC.path))")
        } else if FileManager.default.fileExists(atPath: prefix.path) {
            clearGameError(forProfileID: profile.id)
            NSWorkspace.shared.open(prefix)
            say("✓ Opened prefix folder in Finder (\(prefix.path))")
        } else {
            let err = WinePrefixToolError.driveCNotFound(path: driveC.path)
            say("✗ \(err.localizedDescription)")
            setGameError(
                forProfileID: profile.id,
                title: "C: Drive not found",
                message: err.localizedDescription
            )
        }
    }

    /// Opens a GamePort profile's or CrossOver bottle's `drive_c` folder in Finder.
    func openDriveC(for game: UnifiedHubGame) {
        switch game.kind {
        case .profile(let profile, _):
            openDriveC(for: profile)
        case .crossOverBottle(let item):
            let driveC = item.bottlePath.appendingPathComponent("drive_c", isDirectory: true)
            if FileManager.default.fileExists(atPath: driveC.path) {
                clearGameError(for: game)
                NSWorkspace.shared.open(driveC)
                say("✓ Opened C: drive in Finder (\(driveC.path))")
            } else if FileManager.default.fileExists(atPath: item.bottlePath.path) {
                clearGameError(for: game)
                NSWorkspace.shared.open(item.bottlePath)
                say("✓ Opened CrossOver bottle in Finder (\(item.bottlePath.path))")
            } else {
                let err = WinePrefixToolError.driveCNotFound(path: driveC.path)
                say("✗ \(err.localizedDescription)")
                setGameError(for: game, title: "C: Drive not found", message: err.localizedDescription)
            }
        case .ownedSteam, .highball, .storefront:
            break
        }
    }

    /// Launches `winecfg` inside `profile`'s prefix through `job(_:onError:_:)` so `busy` prevents concurrent mutations.
    func runWineConfig(for profile: Profile) {
        clearGameError(forProfileID: profile.id)
        job(
            "Wine Configuration (\(profile.title))",
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Could not launch Wine Configuration (winecfg) for \(profile.title). Check that the game's engine is installed and try again."
                )
                self.setGameError(
                    forProfileID: profile.id,
                    title: "Wine Configuration failed",
                    message: message,
                    retry: { [weak self] in self?.runWineConfig(for: profile) }
                )
            }
        ) { kit, progress in
            try kit.runWineTool(profile.id, tool: .winecfg, progress: progress)
            return "Wine Configuration closed for \(profile.title)"
        }
    }

    /// Checks whether `winetricks` is available for `profile` before opening the dialog or launching a job.
    func winetricksBinary(for profile: Profile) -> URL? {
        try? gameport.locateWinetricks(for: profile.id)
    }

    /// Reports a missing `winetricks` binary immediately via `statusLog` and `GamePortGameError` without starting a job.
    func reportMissingWinetricks(for profile: Profile) {
        let searched = (try? gameport.winetricksCandidateURLs(for: profile.id).map(\.path)) ?? []
        let message = WinetricksVerbParser.missingBinaryMessage(searchedPaths: searched)
        say("✗ \(message)")
        setGameError(
            forProfileID: profile.id,
            title: "Winetricks not installed",
            message: message
        )
    }

    /// Validates verbs, checks `winetricks` availability, optionally takes an APFS snapshot, and runs `winetricks`
    /// inside `profile`'s prefix through `job(_:onError:_:)`.
    func runWinetricks(for profile: Profile, verbInput: String, takeSnapshotFirst: Bool) {
        let verbs: [String]
        do {
            verbs = try WinetricksVerbParser.parse(verbInput)
        } catch {
            let message = GamePortErrorPresentation.message(
                for: error,
                fallback: "Enter one or more valid Winetricks verbs and try again."
            )
            say("✗ \(message)")
            setGameError(forProfileID: profile.id, title: "Invalid Winetricks verbs", message: message)
            return
        }

        guard winetricksBinary(for: profile) != nil else {
            reportMissingWinetricks(for: profile)
            return
        }

        clearGameError(forProfileID: profile.id)
        let joinedVerbs = verbs.joined(separator: " ")
        job(
            "Winetricks (\(profile.title))",
            onError: { [weak self] error in
                guard let self else { return }
                let message = GamePortErrorPresentation.message(
                    for: error,
                    fallback: "Winetricks could not install \(joinedVerbs) in \(profile.title). Check the status log and try again."
                )
                self.setGameError(
                    forProfileID: profile.id,
                    title: "Winetricks failed",
                    message: message,
                    retry: { [weak self] in
                        self?.runWinetricks(for: profile, verbInput: joinedVerbs, takeSnapshotFirst: takeSnapshotFirst)
                    }
                )
            }
        ) { kit, progress in
            if takeSnapshotFirst {
                progress("Taking APFS snapshot before Winetricks…")
                let snap = try kit.snapshot(profile.id)
                progress("Saved snapshot \(snap.name)")
            }
            try kit.runWinetricks(profile.id, verbs: verbs, progress: progress)
            return "Winetricks installed \(joinedVerbs) in \(profile.title)"
        }
    }
}
