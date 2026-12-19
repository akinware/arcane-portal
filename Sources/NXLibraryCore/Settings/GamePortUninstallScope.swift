import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A single GamePort-owned filesystem folder that can be removed when uninstalling a Windows game.
public struct GamePortUninstallTarget: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case profile
        case steamDepot
    }

    public let kind: Kind
    public let url: URL
    public let label: String

    public init(kind: Kind, url: URL, label: String) {
        self.kind = kind
        self.url = url
        self.label = label
    }
}

/// Whether an uninstall moves GamePort-owned folders to the Trash or permanently deletes them.
public enum GamePortUninstallMode: Equatable, Sendable {
    case trash
    case permanent
}

/// Outcome of an executed Windows game uninstall, including the location of any preserved saves.
public struct GamePortUninstallResult: Equatable, Sendable {
    public let removedURLs: [URL]
    public let preservedSavesURL: URL?

    public init(removedURLs: [URL], preservedSavesURL: URL? = nil) {
        self.removedURLs = removedURLs
        self.preservedSavesURL = preservedSavesURL
    }
}

/// Resolved set of GamePort-owned directories to remove for a Windows game uninstall.
public struct GamePortUninstallPlan: Equatable, Sendable {
    public let targets: [GamePortUninstallTarget]

    public init(targets: [GamePortUninstallTarget]) {
        self.targets = targets
    }

    public var isEmpty: Bool { targets.isEmpty }
    public var includesProfile: Bool { targets.contains { $0.kind == .profile } }
    public var displayPaths: [String] { targets.map(\.url.path) }

    /// Returns a filtered plan containing only targets that still exist on disk.
    public func existingTargets(fileManager: FileManager = .default) -> GamePortUninstallPlan {
        GamePortUninstallPlan(targets: targets.filter { fileManager.fileExists(atPath: $0.url.path) })
    }
}

/// Reasons why snapshot mutation or uninstall is currently blocked for a Windows game.
public enum GamePortMaintenanceBlockReason: Equatable, Sendable {
    case busy(String)
    case gameActive
    case downloadActive

    public var explanation: String {
        switch self {
        case .busy(let task):
            return "Wait for \(task) to finish before making changes."
        case .gameActive:
            return "Stop the running or launching game before modifying snapshots or uninstalling."
        case .downloadActive:
            return "Wait for or cancel the active Steam download before modifying snapshots or uninstalling."
        }
    }
}

/// Errors thrown when snapshot restore or uninstall cannot proceed safely.
public enum GamePortUninstallError: LocalizedError, Equatable, Sendable {
    case outsideGamePortRoot(String)
    case driveUnavailable(String)
    case profileStillRunning(String)
    case savePreservationFailed(String)
    case trashFailed(remaining: GamePortUninstallPlan, reason: String, preservedSavesURL: URL? = nil)

    public var errorDescription: String? {
        switch self {
        case .outsideGamePortRoot(let path):
            return "Refused to remove \(path) because it is outside GamePort's managed folder."
        case .driveUnavailable(let path):
            return "The drive containing \(path) is not connected. Reconnect it and try again."
        case .profileStillRunning:
            return "Could not stop the running game for this profile. Close it or use Stop All Windows Apps in Settings, then try again."
        case .savePreservationFailed(let reason):
            return "Could not preserve Windows saves before uninstalling: \(reason)"
        case .trashFailed(_, let reason, _):
            return reason
        }
    }
}

/// Ownership validation, uninstall target discovery, save preservation, and safety guards for GamePort profile/depot cleanup.
public enum GamePortUninstallScope {
    /// Returns true only when `candidate` resolves strictly inside `root` (never `root` itself,
    /// never a sibling directory sharing a string prefix, and never a symlink escaping `root`).
    public static func isOwnedPath(_ candidate: URL, within root: URL) -> Bool {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let rootComponents = resolvedRoot.pathComponents
        let candidateComponents = resolvedCandidate.pathComponents
        guard !rootComponents.isEmpty, candidateComponents.count > rootComponents.count else {
            return false
        }
        return Array(candidateComponents.prefix(rootComponents.count)) == rootComponents
    }

    /// Returns true when `url` is on the startup volume or on a currently mounted `/Volumes/<name>` drive
    /// (rejecting `/Volumes` itself and stale mount-point directories left behind when a drive disconnects).
    public static func isVolumeReachable(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        guard standardized.path != "/Volumes" else { return false }
        let parts = standardized.pathComponents
        guard parts.count >= 3, parts[1] == "Volumes" else { return true }
        #if canImport(Darwin)
        var volume = stat()
        var volumes = stat()
        guard stat("/Volumes/\(parts[2])", &volume) == 0, stat("/Volumes", &volumes) == 0 else {
            return false
        }
        return volume.st_dev != volumes.st_dev
        #else
        return true
        #endif
    }

    /// Windows user-profile directory inside a GamePort profile (`prefix/drive_c/users`) where game saves live.
    public static func profileSavesDirectory(for profileDirectory: URL) -> URL {
        profileDirectory.standardizedFileURL.appendingPathComponent("prefix/drive_c/users", isDirectory: true)
    }

    /// Managed directory under `gamePortRoot` where preserved Windows saves are stored by default on uninstall.
    public static func preservedSavesRoot(within gamePortRoot: URL) -> URL {
        gamePortRoot.standardizedFileURL.appendingPathComponent("preserved-saves", isDirectory: true)
    }

    /// Builds an uninstall plan containing only existing GamePort-owned profile and downloaded Steam depot folders.
    /// External directories (Mac Steam, CrossOver, Highball, storefront installs) are always excluded.
    public static func plan(
        gamePortRoot: URL,
        profileDirectory: URL?,
        depotDirectory: URL?,
        fileManager: FileManager = .default
    ) -> GamePortUninstallPlan {
        var targets: [GamePortUninstallTarget] = []
        var seenPaths = Set<String>()

        func appendIfOwned(_ url: URL?, kind: GamePortUninstallTarget.Kind, label: String) {
            guard let url else { return }
            let standardized = url.standardizedFileURL
            guard fileManager.fileExists(atPath: standardized.path),
                  isOwnedPath(standardized, within: gamePortRoot) else { return }
            let canonical = standardized.resolvingSymlinksInPath().path
            guard seenPaths.insert(canonical).inserted else { return }
            targets.append(GamePortUninstallTarget(kind: kind, url: standardized, label: label))
        }

        appendIfOwned(profileDirectory, kind: .profile, label: "GamePort profile")
        appendIfOwned(depotDirectory, kind: .steamDepot, label: "Downloaded Steam depot")

        return GamePortUninstallPlan(targets: targets)
    }

    /// Evaluates whether snapshot restore/delete or game uninstall must be blocked.
    public static func blockReason(
        busy: String?,
        activeLaunchProfileID: String?,
        isLaunchActive: Bool,
        targetProfileID: String?,
        activeDownloadAppID: Int?,
        isDownloadActive: Bool,
        targetAppID: Int?
    ) -> GamePortMaintenanceBlockReason? {
        if let busy, !busy.isEmpty {
            return .busy(busy)
        }
        if isLaunchActive, let targetProfileID, activeLaunchProfileID == targetProfileID {
            return .gameActive
        }
        if isDownloadActive, let targetAppID, activeDownloadAppID == targetAppID {
            return .downloadActive
        }
        return nil
    }

    /// Verifies that every target in `plan` is strictly inside `gamePortRoot` before any removal begins.
    public static func validateOwnedTargets(
        _ plan: GamePortUninstallPlan,
        within gamePortRoot: URL
    ) throws {
        for target in plan.targets {
            guard isOwnedPath(target.url, within: gamePortRoot) else {
                throw GamePortUninstallError.outsideGamePortRoot(target.url.path)
            }
        }
    }

    /// Verifies that `gamePortRoot` and every planned target are reachable on a connected volume and still
    /// present on disk before stopping or removing anything.
    public static func validateTargetsAvailable(
        _ plan: GamePortUninstallPlan,
        within gamePortRoot: URL,
        fileManager: FileManager = .default,
        isVolumeReachable: ((URL) -> Bool)? = nil
    ) throws {
        let reachable = isVolumeReachable ?? Self.isVolumeReachable
        guard reachable(gamePortRoot), fileManager.fileExists(atPath: gamePortRoot.path) else {
            throw GamePortUninstallError.driveUnavailable(gamePortRoot.path)
        }
        for target in plan.targets {
            guard reachable(target.url), fileManager.fileExists(atPath: target.url.path) else {
                throw GamePortUninstallError.driveUnavailable(target.url.path)
            }
        }
    }

    /// Copies `prefix/drive_c/users` from `profileDirectory` into `<gamePortRoot>/preserved-saves/<profile>/<stamp>/users`
    /// before profile removal. Returns `nil` when the profile has no `drive_c/users` folder yet.
    /// Throws `savePreservationFailed` (after cleaning up any partial copy) if copying fails.
    @discardableResult
    public static func preserveProfileSaves(
        from profileDirectory: URL,
        within gamePortRoot: URL,
        fileManager: FileManager = .default,
        stamp: String? = nil
    ) throws -> URL? {
        guard isOwnedPath(profileDirectory, within: gamePortRoot) else {
            throw GamePortUninstallError.outsideGamePortRoot(profileDirectory.path)
        }
        let savesSource = profileSavesDirectory(for: profileDirectory)
        guard fileManager.fileExists(atPath: savesSource.path) else {
            return nil
        }
        guard isOwnedPath(savesSource, within: gamePortRoot) else {
            throw GamePortUninstallError.outsideGamePortRoot(savesSource.path)
        }

        let profileName = profileDirectory.standardizedFileURL.lastPathComponent
        let baseStamp = stamp ?? Self.makeTimestamp()
        let profileBackupsDir = preservedSavesRoot(within: gamePortRoot)
            .appendingPathComponent(profileName, isDirectory: true)
        var snapshotDir = profileBackupsDir.appendingPathComponent(baseStamp, isDirectory: true)
        if fileManager.fileExists(atPath: snapshotDir.path) {
            snapshotDir = profileBackupsDir.appendingPathComponent("\(baseStamp)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        }
        let destination = snapshotDir.appendingPathComponent("users", isDirectory: true)
        do {
            try fileManager.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
            try fileManager.copyItem(at: savesSource, to: destination)
            return destination
        } catch {
            try? fileManager.removeItem(at: snapshotDir)
            let reason = GamePortErrorPresentation.message(
                for: error,
                fallback: "Could not copy Windows saves out of the profile."
            )
            throw GamePortUninstallError.savePreservationFailed(reason)
        }
    }

    /// Executes a validated Windows game uninstall in strict safety order:
    /// 1. Ownership check (`validateOwnedTargets`)
    /// 2. Drive/target availability check (`validateTargetsAvailable`)
    /// 3. Profile stop check (`stopProfile`) when removing a profile
    /// 4. Default Windows save preservation (`preserveProfileSaves`) when `preserveSaves == true`
    /// 5. Trash-first removal (`.trash`) or confirmed permanent removal (`.permanent`).
    @discardableResult
    public static func execute(
        _ plan: GamePortUninstallPlan,
        within gamePortRoot: URL,
        mode: GamePortUninstallMode = .trash,
        preserveSaves: Bool = true,
        alreadyPreservedSavesURL: URL? = nil,
        fileManager: FileManager = .default,
        isVolumeReachable: ((URL) -> Bool)? = nil,
        stopProfile: (() throws -> Bool)? = nil,
        trashHandler: ((URL) throws -> URL?)? = nil
    ) throws -> GamePortUninstallResult {
        try validateOwnedTargets(plan, within: gamePortRoot)
        try validateTargetsAvailable(
            plan,
            within: gamePortRoot,
            fileManager: fileManager,
            isVolumeReachable: isVolumeReachable
        )

        if let profileTarget = plan.targets.first(where: { $0.kind == .profile }),
           let stopProfile {
            let stopped = try stopProfile()
            guard stopped else {
                throw GamePortUninstallError.profileStillRunning(profileTarget.url.lastPathComponent)
            }
        }

        var preservedURL = alreadyPreservedSavesURL
        if preserveSaves,
           preservedURL == nil,
           let profileTarget = plan.targets.first(where: { $0.kind == .profile }) {
            preservedURL = try preserveProfileSaves(
                from: profileTarget.url,
                within: gamePortRoot,
                fileManager: fileManager
            )
        }

        switch mode {
        case .trash:
            do {
                let trashed = try trashOwnedTargets(
                    plan,
                    within: gamePortRoot,
                    fileManager: fileManager,
                    trashHandler: trashHandler
                )
                return GamePortUninstallResult(removedURLs: trashed, preservedSavesURL: preservedURL)
            } catch let GamePortUninstallError.trashFailed(remaining, reason, _) {
                throw GamePortUninstallError.trashFailed(
                    remaining: remaining,
                    reason: reason,
                    preservedSavesURL: preservedURL
                )
            }
        case .permanent:
            let removed = try removeOwnedTargets(
                plan,
                within: gamePortRoot,
                fileManager: fileManager
            )
            return GamePortUninstallResult(removedURLs: removed, preservedSavesURL: preservedURL)
        }
    }

    /// Moves each target in `plan` to the Trash after verifying that every path is strictly inside `gamePortRoot`.
    /// If moving any target to the Trash fails, throws `GamePortUninstallError.trashFailed` with the targets
    /// still remaining on disk so the UI can offer permanent deletion as a fallback.
    @discardableResult
    public static func trashOwnedTargets(
        _ plan: GamePortUninstallPlan,
        within gamePortRoot: URL,
        fileManager: FileManager = .default,
        trashHandler: ((URL) throws -> URL?)? = nil
    ) throws -> [URL] {
        try validateOwnedTargets(plan, within: gamePortRoot)
        var trashed: [URL] = []
        for target in plan.targets {
            if fileManager.fileExists(atPath: target.url.path) {
                do {
                    if let trashHandler {
                        _ = try trashHandler(target.url)
                    } else {
                        var resultingURL: NSURL?
                        try fileManager.trashItem(at: target.url, resultingItemURL: &resultingURL)
                    }
                    trashed.append(target.url)
                } catch {
                    let remaining = plan.existingTargets(fileManager: fileManager)
                    let reason = GamePortErrorPresentation.message(
                        for: error,
                        fallback: "Could not move the folder to the Trash."
                    )
                    throw GamePortUninstallError.trashFailed(
                        remaining: remaining,
                        reason: reason,
                        preservedSavesURL: nil
                    )
                }
            }
        }
        return trashed
    }

    /// Permanently removes each target in `plan` after re-verifying that every path is strictly inside `gamePortRoot`.
    @discardableResult
    public static func removeOwnedTargets(
        _ plan: GamePortUninstallPlan,
        within gamePortRoot: URL,
        fileManager: FileManager = .default
    ) throws -> [URL] {
        try validateOwnedTargets(plan, within: gamePortRoot)
        var removed: [URL] = []
        for target in plan.targets {
            if fileManager.fileExists(atPath: target.url.path) {
                try fileManager.removeItem(at: target.url)
                removed.append(target.url)
            }
        }
        return removed
    }

    private static func makeTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
