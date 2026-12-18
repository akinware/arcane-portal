import Foundation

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
    case profileStillRunning(String)
    case trashFailed(remaining: GamePortUninstallPlan, reason: String)

    public var errorDescription: String? {
        switch self {
        case .outsideGamePortRoot(let path):
            return "Refused to remove \(path) because it is outside GamePort's managed folder."
        case .profileStillRunning:
            return "Could not stop the running game for this profile. Close it or use Stop All Windows Apps in Settings, then try again."
        case .trashFailed(_, let reason):
            return reason
        }
    }
}

/// Ownership validation, uninstall target discovery, and safety guards for GamePort profile/depot cleanup.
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
                    throw GamePortUninstallError.trashFailed(remaining: remaining, reason: reason)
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
}
