import Foundation

/// One live process as the system reports it, reduced to what identifies an installed app.
public struct NativeProcessObservation: Equatable, Sendable {
    public let pid: Int32
    public let bundleURL: URL?
    public let executableURL: URL?
    public init(pid: Int32, bundleURL: URL?, executableURL: URL?) {
        self.pid = pid; self.bundleURL = bundleURL; self.executableURL = executableURL
    }

    /// The same process with its paths resolved (symlinks, `..`), the form `SteamPlayState` compares.
    /// A process's paths don't change while it lives, so callers resolve each pid once.
    public func canonical() -> NativeProcessObservation {
        NativeProcessObservation(pid: pid, bundleURL: bundleURL.map(SteamPlayState.canonical),
                                 executableURL: executableURL.map(SteamPlayState.canonical))
    }
}

/// A Steam installation's primary app with its bundle and executable paths already resolved to
/// canonical form (`resolvingSymlinksInPath().standardizedFileURL.path`), safe to compare against
/// `SteamProcessIndex` with zero filesystem I/O.
public struct SteamPlayTarget: Equatable, Sendable {
    public let bundlePath: String
    public let executablePath: String

    public init(bundlePath: String, executablePath: String) {
        self.bundlePath = bundlePath
        self.executablePath = executablePath
    }

    /// Resolves an installation's raw URLs once (intended for background snapshots).
    public init(resolving application: CatalogNativeApplication) {
        self.bundlePath = SteamPlayState.canonical(application.url).path
        self.executablePath = SteamPlayState.canonical(application.executableURL).path
    }

    /// Resolves raw bundle and executable URLs once (intended for background snapshots).
    public init(resolvingBundleURL bundleURL: URL, executableURL: URL) {
        self.bundlePath = SteamPlayState.canonical(bundleURL).path
        self.executablePath = SteamPlayState.canonical(executableURL).path
    }

    /// Matches a canonical process observation whose paths are already normalized (no filesystem access).
    public func matches(_ process: NativeProcessObservation) -> Bool {
        guard let url = process.bundleURL, url.standardizedFileURL.path == bundlePath else { return false }
        guard let executableURL = process.executableURL else { return true }
        return executableURL.standardizedFileURL.path == executablePath
    }
}

/// Raw primary application URLs captured on `@MainActor` for a Steam catalog game,
/// ready to be canonicalized off the main thread.
public struct SteamPlayRawTarget: Equatable, Sendable {
    public let gameID: UUID
    public let bundleURL: URL
    public let executableURL: URL

    public init(gameID: UUID, bundleURL: URL, executableURL: URL) {
        self.gameID = gameID
        self.bundleURL = bundleURL
        self.executableURL = executableURL
    }
}

/// Pre-indexed snapshot of canonical `NativeProcessObservation` records for O(1) lookup by PID
/// and O(1) candidate lookup by canonical bundle path, avoiding repeated `standardizedFileURL.path`
/// extraction and O(G * P) scans during `SteamPlayState.observe(_:target:now:)`.
public struct SteamProcessIndex: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let observation: NativeProcessObservation
        let bundlePath: String?
        let executablePath: String?
    }

    private let byPID: [Int32: Entry]
    private let byBundlePath: [String: [Entry]]
    public let count: Int

    public init(canonicalProcesses: [NativeProcessObservation]) {
        var byPID: [Int32: Entry] = [:]
        byPID.reserveCapacity(canonicalProcesses.count)
        var byBundlePath: [String: [Entry]] = [:]
        byBundlePath.reserveCapacity(canonicalProcesses.count)

        for process in canonicalProcesses {
            let bundlePath = process.bundleURL?.standardizedFileURL.path
            let executablePath = process.executableURL?.standardizedFileURL.path
            let entry = Entry(observation: process, bundlePath: bundlePath, executablePath: executablePath)
            if byPID[process.pid] == nil {
                byPID[process.pid] = entry
            }
            if let bundlePath {
                byBundlePath[bundlePath, default: []].append(entry)
            }
        }

        self.byPID = byPID
        self.byBundlePath = byBundlePath
        self.count = canonicalProcesses.count
    }

    /// O(1) lookup of a live process by PID.
    public func process(forPID pid: Int32) -> NativeProcessObservation? {
        byPID[pid]?.observation
    }

    /// O(1) lookup of all processes sharing a canonical bundle path, in observation order.
    public func candidates(forBundlePath bundlePath: String) -> [NativeProcessObservation] {
        byBundlePath[bundlePath]?.map(\.observation) ?? []
    }

    /// O(1) bundle-path lookup followed by executable check within only that bundle's processes.
    public func firstMatch(for target: SteamPlayTarget) -> NativeProcessObservation? {
        firstMatchEntry(for: target)?.observation
    }

    func entry(forPID pid: Int32) -> Entry? {
        byPID[pid]
    }

    func firstMatchEntry(for target: SteamPlayTarget) -> Entry? {
        guard let candidates = byBundlePath[target.bundlePath] else { return nil }
        for entry in candidates {
            if let executablePath = entry.executablePath {
                if executablePath == target.executablePath { return entry }
            } else {
                return entry
            }
        }
        return nil
    }
}

/// Caches canonicalized process observations (by PID) and game targets (by game ID) across
/// background refresh passes so unchanged live PIDs and unchanged catalog installations avoid
/// repeated `URL.resolvingSymlinksInPath()` disk syscalls.
public struct SteamPlayResolutionCache: Equatable, Sendable {
    public struct CachedProcess: Equatable, Sendable {
        public let observed: NativeProcessObservation
        public let canonical: NativeProcessObservation

        public init(observed: NativeProcessObservation, canonical: NativeProcessObservation) {
            self.observed = observed
            self.canonical = canonical
        }
    }

    public struct CachedTarget: Equatable, Sendable {
        public let raw: SteamPlayRawTarget
        public let canonical: SteamPlayTarget

        public init(raw: SteamPlayRawTarget, canonical: SteamPlayTarget) {
            self.raw = raw
            self.canonical = canonical
        }
    }

    public private(set) var processes: [Int32: CachedProcess]
    public private(set) var targets: [UUID: CachedTarget]

    public init(processes: [Int32: CachedProcess] = [:], targets: [UUID: CachedTarget] = [:]) {
        self.processes = processes
        self.targets = targets
    }

    /// Returns the canonical observation for a single live process, reusing the cached entry when
    /// its raw `(pid, bundleURL, executableURL)` is unchanged and canonicalizing only on a cache miss.
    public func canonicalProcess(
        for observed: NativeProcessObservation,
        canonicalize: (URL) -> URL = SteamPlayState.canonical
    ) -> NativeProcessObservation {
        if let cached = processes[observed.pid], cached.observed == observed {
            return cached.canonical
        }
        return NativeProcessObservation(
            pid: observed.pid,
            bundleURL: observed.bundleURL.map(canonicalize),
            executableURL: observed.executableURL.map(canonicalize)
        )
    }

    /// Resolves only uncached PIDs and uncached `(gameID, bundleURL, executableURL)` targets,
    /// preserving cache entries for unchanged live PIDs and catalog apps while pruning exited
    /// PIDs and removed games.
    public func resolve(
        rawProcesses: [NativeProcessObservation],
        rawTargets: [UUID: SteamPlayRawTarget],
        canonicalize: (URL) -> URL = SteamPlayState.canonical
    ) -> SteamPlayResolvedSnapshot {
        var nextProcesses: [Int32: CachedProcess] = [:]
        nextProcesses.reserveCapacity(rawProcesses.count)
        var canonicalList: [NativeProcessObservation] = []
        canonicalList.reserveCapacity(rawProcesses.count)
        var resolvedProcessCount = 0

        for observed in rawProcesses {
            let canonical: NativeProcessObservation
            if let cached = processes[observed.pid], cached.observed == observed {
                canonical = cached.canonical
            } else {
                canonical = NativeProcessObservation(
                    pid: observed.pid,
                    bundleURL: observed.bundleURL.map(canonicalize),
                    executableURL: observed.executableURL.map(canonicalize)
                )
                resolvedProcessCount += 1
            }
            nextProcesses[observed.pid] = CachedProcess(observed: observed, canonical: canonical)
            canonicalList.append(canonical)
        }

        var nextTargets: [UUID: CachedTarget] = [:]
        nextTargets.reserveCapacity(rawTargets.count)
        var resolvedTargets: [UUID: SteamPlayTarget] = [:]
        resolvedTargets.reserveCapacity(rawTargets.count)
        var resolvedTargetCount = 0

        for (gameID, raw) in rawTargets {
            let canonical: SteamPlayTarget
            if let cached = targets[gameID], cached.raw == raw {
                canonical = cached.canonical
            } else {
                canonical = SteamPlayTarget(
                    bundlePath: canonicalize(raw.bundleURL).path,
                    executablePath: canonicalize(raw.executableURL).path
                )
                resolvedTargetCount += 1
            }
            nextTargets[gameID] = CachedTarget(raw: raw, canonical: canonical)
            resolvedTargets[gameID] = canonical
        }

        let index = SteamProcessIndex(canonicalProcesses: canonicalList)
        let nextCache = SteamPlayResolutionCache(processes: nextProcesses, targets: nextTargets)
        return SteamPlayResolvedSnapshot(
            processIndex: index,
            targets: resolvedTargets,
            cache: nextCache,
            resolvedProcessCount: resolvedProcessCount,
            resolvedTargetCount: resolvedTargetCount
        )
    }
}

/// Completed background snapshot of indexed canonical processes, canonical game targets, and
/// updated resolution cache, ready to apply atomically on `@MainActor`.
public struct SteamPlayResolvedSnapshot: Equatable, Sendable {
    public let processIndex: SteamProcessIndex
    public let targets: [UUID: SteamPlayTarget]
    public let cache: SteamPlayResolutionCache
    public let resolvedProcessCount: Int
    public let resolvedTargetCount: Int

    public init(
        processIndex: SteamProcessIndex,
        targets: [UUID: SteamPlayTarget],
        cache: SteamPlayResolutionCache,
        resolvedProcessCount: Int,
        resolvedTargetCount: Int
    ) {
        self.processIndex = processIndex
        self.targets = targets
        self.cache = cache
        self.resolvedProcessCount = resolvedProcessCount
        self.resolvedTargetCount = resolvedTargetCount
    }
}

public enum SteamPlayFailure: Equatable, Sendable {
    /// No single available, recognized installation in an enabled source.
    case unavailable
    /// No Steam client registered on this Mac.
    case clientMissing
    /// The system did not hand the request to Steam.
    case handoffRejected
    /// Steam took the request but the game's own app never appeared in time.
    case notStarted
}

/// A Steam game's Play and its real session, as pure state. Handing the request to Steam
/// starts nothing: the session starts when the installation's own app is seen running and
/// ends when that process goes, whatever Steam itself does. A game started from Steam
/// directly is followed the same way. Requests carry a generation, so a late answer to an
/// older Play never changes a newer one.
public struct SteamPlayState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Waiting for the game's app; a rejected hand-off changes this to `.failed`.
        case starting(since: Date)
        case running(pid: Int32)
        case failed(SteamPlayFailure)
    }

    public enum Request: Equatable, Sendable {
        case handOff(URL, generation: Int)
        case resume(pid: Int32)
        /// Play pressed again while the first request is still on its way: nothing new is sent.
        case wait
        case refuse(SteamPlayFailure)
    }

    public enum Change: Equatable, Sendable {
        case started(pid: Int32)
        case ended(pid: Int32)
    }

    /// Steam may install an update or show its own window before the game starts.
    public static let startDeadline: TimeInterval = 300

    public private(set) var phase: Phase = .idle
    public private(set) var generation = 0
    /// Canonical bundle and executable paths of the app the running session saw start: it lasts while that process
    /// lives, whatever the catalog says about the installation since (removed in a refresh, or now named at another path).
    private var runningBundlePath: String?
    private var runningExecutablePath: String?

    public init() {}

    /// Steam's Downloads page, for a game Steam is still installing. With `launchURL`, the only URLs Arcane sends.
    public static let downloadsURL = URL(string: "steam://open/downloads")!

    /// Built from a validated numeric AppID, nothing else.
    public static func launchURL(appID: UInt32) -> URL? {
        appID > 0 ? URL(string: "steam://run/\(appID)") : nil
    }

    public mutating func requestPlay(target: CatalogLaunchTarget?, clientAvailable: Bool, now: Date) -> Request {
        switch phase {
        case .running(let pid): return .resume(pid: pid)
        case .starting: return .wait
        case .idle, .failed: break
        }
        guard case .steam(let appID)? = target, let url = Self.launchURL(appID: appID) else {
            phase = .failed(.unavailable); return .refuse(.unavailable)
        }
        guard clientAvailable else { phase = .failed(.clientMissing); return .refuse(.clientMissing) }
        generation += 1
        phase = .starting(since: now)
        return .handOff(url, generation: generation)
    }

    /// The system's answer to the hand-off. Only the current request's answer counts.
    public mutating func handoffFinished(accepted: Bool, generation: Int) {
        guard generation == self.generation, case .starting = phase else { return }
        if !accepted { phase = .failed(.handoffRejected) }
    }

    /// The player gave up waiting, or dismissed a failure.
    public mutating func cancel() {
        switch phase {
        case .starting, .failed: phase = .idle; generation += 1
        case .idle, .running: break
        }
    }

    /// Verifies a single running process before Play handles `.resume`: if the process is gone or
    /// its canonical bundle/executable identity no longer matches the running session (for example
    /// when the OS recycled the PID for another app), ends the session and returns `.ended(pid:)`.
    public mutating func reconcileRunningProcess(
        _ canonicalProcess: NativeProcessObservation?,
        now: Date
    ) -> Change? {
        guard case .running = phase else { return nil }
        let processes = canonicalProcess.map { [$0] } ?? []
        return observe(SteamProcessIndex(canonicalProcesses: processes), target: nil, now: now)
    }

    /// Reads an indexed process snapshot and an already-canonicalized target with zero filesystem I/O.
    /// A running session ends when its process is gone or its PID is reused by another bundle or executable;
    /// otherwise the installation's own app, once seen, starts one. Waiting too long fails without a session.
    public mutating func observe(_ index: SteamProcessIndex, target: SteamPlayTarget?, now: Date) -> Change? {
        if case .running(let pid) = phase {
            // Same pid and still the app it started as: a pid the system reused for another program is not the game.
            if let process = index.entry(forPID: pid), matchesRunningIdentity(process) {
                return nil
            }
            phase = .idle
            runningBundlePath = nil
            runningExecutablePath = nil
            return .ended(pid: pid)
        }
        if let target, let match = index.firstMatchEntry(for: target) {
            phase = .running(pid: match.observation.pid)
            runningBundlePath = match.bundlePath
            runningExecutablePath = match.executablePath
            return .started(pid: match.observation.pid)
        }
        if case .starting(let since) = phase, now.timeIntervalSince(since) > Self.startDeadline {
            phase = .failed(.notStarted)
        }
        return nil
    }

    private func matchesRunningIdentity(_ process: SteamProcessIndex.Entry) -> Bool {
        if let runningBundlePath, process.bundlePath != runningBundlePath {
            return false
        }
        if let runningExecutablePath,
           let processExecutablePath = process.executablePath,
           processExecutablePath != runningExecutablePath {
            return false
        }
        return true
    }

    /// Reads the process list, given in `canonical()` form. A running session ends when its process is
    /// gone; otherwise the installation's own app, once seen, starts one. Waiting too long fails without a session.
    public mutating func observe(_ processes: [NativeProcessObservation], application: CatalogNativeApplication?,
                                 now: Date) -> Change? {
        let index = SteamProcessIndex(canonicalProcesses: processes)
        let target: SteamPlayTarget?
        if case .running = phase {
            target = nil
        } else {
            target = application.map(SteamPlayTarget.init(resolving:))
        }
        return observe(index, target: target, now: now)
    }

    /// Symlinks and `..` resolved: two names for one app compare equal.
    public static func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    /// Both URLs are canonical already: no filesystem access.
    static func same(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }
}
