import Foundation

/// Live events emitted by an active download worker back to `DownloadQueueCoordinator`.
public enum DownloadWorkerEvent: Sendable {
    case preparing(statusLine: String)
    case status(String)
    case awaitingSignIn(statusLine: String)
    case signedIn(account: String, statusLine: String)
    case progress(DownloadTelemetry)
    case updateChecked(changed: Bool)
}

/// Successful completion payload from an active download worker.
public struct DownloadWorkerOutcome: Sendable, Equatable {
    public let executablePath: String?
    public let updateChanged: Bool?

    public init(executablePath: String? = nil, updateChanged: Bool? = nil) {
        self.executablePath = executablePath
        self.updateChanged = updateChanged
    }
}

/// Cooperative stop handle passed to a single owned download worker.
/// Workers register their owned-process stop hooks so pause/cancel/shutdown terminate strictly
/// the child process owned by this worker launch.
public final class DownloadWorkerHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var stopRequested = false
    private var stopAction: (@Sendable () -> Void)?
    private var syncStopAction: (@Sendable (TimeInterval) -> Void)?

    public init() {}

    public var isStopRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    /// Registers the stop callbacks for the currently owned process.
    /// If a stop was already requested before registration, immediately invokes `action`.
    public func registerStop(
        _ action: @escaping @Sendable () -> Void,
        sync: (@Sendable (TimeInterval) -> Void)? = nil
    ) {
        lock.lock()
        stopAction = action
        syncStopAction = sync
        let alreadyRequested = stopRequested
        lock.unlock()

        if alreadyRequested {
            action()
        }
    }

    public func requestStop() {
        lock.lock()
        stopRequested = true
        let action = stopAction
        lock.unlock()
        action?()
    }

    public func terminateSynchronously(gracePeriod: TimeInterval = 2.0) {
        lock.lock()
        stopRequested = true
        let sync = syncStopAction
        let fallback = stopAction
        lock.unlock()
        if let sync {
            sync(gracePeriod)
        } else {
            fallback?()
        }
    }
}

/// Deterministic `@MainActor` FIFO download queue coordinator enforcing:
/// - At most one live download worker at any time.
/// - Explicit `.stopping` state on pause/cancel until the owned worker confirms exit.
/// - No pumping of the next download until the previous owned worker has exited.
/// - Safe same-entry resume both while `.stopping` and after `.paused`.
/// - Token-gated rejection of stale events and stale completions.
@MainActor
public final class DownloadQueueCoordinator {
    public typealias WorkerRunner = @Sendable (
        DownloadQueueEntry,
        DownloadWorkerHandle,
        @escaping @MainActor (DownloadWorkerEvent) -> Void
    ) async throws -> DownloadWorkerOutcome

    private struct ActiveWorker {
        let entryID: UUID
        let token: UUID
        let handle: DownloadWorkerHandle
        var task: Task<Void, Never>?
        var stopIntent: DownloadStopIntent?
        var resumeAfterStop: Bool = false
        var exitWaiters: [CheckedContinuation<Void, Never>] = []
    }

    public private(set) var state: DownloadQueueState
    private var workerRunner: WorkerRunner
    private var activeWorker: ActiveWorker?
    private var isTerminating = false

    public var canStartWorker: (() -> Bool)?
    public var errorMessageFormatter: ((DownloadQueueEntry, Error) -> String)?
    public var onStateChanged: (() -> Void)?
    public var onWorkerCompleted: ((DownloadQueueEntry, DownloadWorkerOutcome) -> Void)?
    public var onWorkerFailed: ((DownloadQueueEntry, Error, String) -> Void)?
    public var onWorkerPaused: ((DownloadQueueEntry) -> Void)?
    public var onWorkerCancelled: ((DownloadQueueEntry) -> Void)?

    public init(
        initialEntries: [DownloadQueueEntry] = [],
        workerRunner: @escaping WorkerRunner
    ) {
        self.state = DownloadQueueState(entries: initialEntries)
        self.workerRunner = workerRunner
    }

    public func setWorkerRunner(_ runner: @escaping WorkerRunner) {
        self.workerRunner = runner
    }

    public var activeEntryID: UUID? { activeWorker?.entryID }
    public var activeWorkerToken: UUID? { activeWorker?.token }
    public var activeStopIntent: DownloadStopIntent? { activeWorker?.stopIntent }
    public var isStoppingActiveWorker: Bool { activeWorker?.stopIntent != nil }

    // MARK: - Queue Commands

    @discardableResult
    public func enqueue(_ entry: DownloadQueueEntry, autoPump: Bool = true) -> DownloadQueueState.EnqueueResult {
        let result = state.enqueue(entry)
        if case .enqueued = result {
            notifyStateChanged()
            if autoPump {
                pumpQueue()
            }
        }
        return result
    }

    public func pause(id: UUID, statusLine: String = "Pausing…") {
        guard let entry = state.entry(id: id) else { return }
        if entry.status == .queued {
            _ = state.markPaused(id)
            notifyStateChanged()
            if let paused = state.entry(id: id) {
                onWorkerPaused?(paused)
            }
            return
        }
        guard activeWorker?.entryID == id else { return }
        // Cancel takes precedence over pause if already stopping for cancel.
        if activeWorker?.stopIntent == .cancel { return }
        if activeWorker?.stopIntent == .pause {
            activeWorker?.resumeAfterStop = false
            _ = state.markStopping(id, statusLine: statusLine)
            notifyStateChanged()
            return
        }
        activeWorker?.stopIntent = .pause
        activeWorker?.resumeAfterStop = false
        _ = state.markStopping(id, statusLine: statusLine)
        notifyStateChanged()
        // Signal only the owned worker; do NOT clear activeWorker or pump until exit confirms.
        activeWorker?.handle.requestStop()
    }

    public func cancel(id: UUID, statusLine: String = "Cancelling…") {
        guard state.entry(id: id) != nil else { return }
        if activeWorker?.entryID == id {
            if activeWorker?.stopIntent == .cancel { return }
            activeWorker?.stopIntent = .cancel
            activeWorker?.resumeAfterStop = false
            _ = state.markStopping(id, statusLine: statusLine)
            notifyStateChanged()
            // Signal only the owned worker; wait for confirmed exit before removing & pumping.
            activeWorker?.handle.requestStop()
            return
        }
        if let removed = state.remove(id) {
            notifyStateChanged()
            onWorkerCancelled?(removed)
        }
    }

    public func resume(id: UUID, restartingStatusLine: String = "Restarting…") {
        if activeWorker?.entryID == id, activeWorker?.stopIntent == .pause {
            // Same-entry resume requested while the previous owned worker is still stopping:
            // defer re-queuing until the previous worker confirms exit so only one worker runs.
            activeWorker?.resumeAfterStop = true
            _ = state.updateEntry(id) { item in
                item.telemetry.statusLine = restartingStatusLine
            }
            notifyStateChanged()
            return
        }
        guard state.resume(id) else { return }
        notifyStateChanged()
        pumpQueue()
    }

    public func retry(id: UUID) {
        guard state.retry(id) else { return }
        notifyStateChanged()
        pumpQueue()
    }

    public func clearFinished() {
        state.clearFinished()
        notifyStateChanged()
    }

    /// Starts the next FIFO `.queued` entry strictly when no worker is live or stopping.
    public func pumpQueue() {
        guard !isTerminating, activeWorker == nil, !state.hasActiveDownload else { return }
        if let canStartWorker, !canStartWorker() { return }
        guard let nextID = state.nextRunnableID(), let entry = state.entry(id: nextID) else { return }

        let token = UUID()
        let handle = DownloadWorkerHandle()
        _ = state.markPreparing(nextID)
        activeWorker = ActiveWorker(entryID: nextID, token: token, handle: handle)
        notifyStateChanged()

        let runner = self.workerRunner
        let snapshot = state.entry(id: nextID) ?? entry

        let task = Task { @MainActor [weak self] in
            let emit: @MainActor (DownloadWorkerEvent) -> Void = { [weak self] event in
                self?.applyWorkerEvent(event, token: token, entryID: nextID)
            }
            let result: Result<DownloadWorkerOutcome, Error>
            do {
                let outcome = try await runner(snapshot, handle, emit)
                result = .success(outcome)
            } catch {
                result = .failure(error)
            }
            self?.completeWorker(token: token, entryID: nextID, result: result)
        }
        activeWorker?.task = task
    }

    /// Suspends until the currently active or stopping worker has confirmed exit.
    public func waitForActiveWorkerExit() async {
        guard activeWorker != nil else { return }
        await withCheckedContinuation { continuation in
            activeWorker?.exitWaiters.append(continuation)
        }
    }

    /// Returns entries suitable for persistence (excluding an entry that is currently stopping for cancel).
    public func entriesForPersistence() -> [DownloadQueueEntry] {
        if let worker = activeWorker, worker.stopIntent == .cancel {
            return state.entries.filter { $0.id != worker.entryID }
        }
        return state.entries
    }

    /// Synchronously terminates strictly the owned active worker on app exit
    /// and prevents any further queued items from being pumped during shutdown.
    public func terminateForAppExit(gracePeriod: TimeInterval = 2.0) {
        isTerminating = true
        guard let worker = activeWorker else { return }
        if worker.stopIntent == nil {
            activeWorker?.stopIntent = .pause
            activeWorker?.resumeAfterStop = false
        }
        worker.handle.terminateSynchronously(gracePeriod: gracePeriod)
    }

    // MARK: - Internal Token-Gated Transitions (also exercised directly by stale-completion tests)

    func applyWorkerEvent(_ event: DownloadWorkerEvent, token: UUID, entryID: UUID) {
        guard let worker = activeWorker,
              worker.token == token,
              worker.entryID == entryID,
              worker.stopIntent == nil else {
            return
        }
        switch event {
        case .preparing(let statusLine):
            _ = state.markPreparing(entryID, statusLine: statusLine)
        case .status(let msg):
            _ = state.updateEntry(entryID) { item in
                item.telemetry.statusLine = msg
                if item.status == .queued { item.status = .preparing }
            }
        case .awaitingSignIn(let statusLine):
            _ = state.markAwaitingSignIn(entryID, statusLine: statusLine)
        case .signedIn(let account, let statusLine):
            _ = state.updateEntry(entryID) { item in
                item.account = account
                item.status = .preparing
                item.telemetry.statusLine = statusLine
            }
        case .progress(let telemetry):
            _ = state.markDownloading(entryID, telemetry: telemetry)
        case .updateChecked(let changed):
            _ = state.updateEntry(entryID) { item in
                item.updateChanged = changed
            }
        }
        notifyStateChanged()
    }

    func completeWorker(
        token: UUID,
        entryID: UUID,
        result: Result<DownloadWorkerOutcome, Error>
    ) {
        // Reject stale completions from any previous or superseded worker launch.
        guard let worker = activeWorker,
              worker.token == token,
              worker.entryID == entryID else {
            return
        }

        let waiters = worker.exitWaiters
        let stopIntent = worker.stopIntent
        let resumeAfterStop = worker.resumeAfterStop
        activeWorker = nil

        switch stopIntent {
        case .pause?:
            if resumeAfterStop {
                _ = state.markQueuedFromStopping(entryID)
            } else {
                _ = state.markPaused(entryID)
                if let paused = state.entry(id: entryID) {
                    onWorkerPaused?(paused)
                }
            }
        case .cancel?:
            if let removed = state.remove(entryID) {
                onWorkerCancelled?(removed)
            }
        case nil:
            switch result {
            case .success(let outcome):
                _ = state.markCompleted(
                    entryID,
                    executablePath: outcome.executablePath,
                    updateChanged: outcome.updateChanged
                )
                if let completed = state.entry(id: entryID) {
                    onWorkerCompleted?(completed, outcome)
                }
            case .failure(let error):
                let entrySnapshot = state.entry(id: entryID)
                let message = entrySnapshot.flatMap { errorMessageFormatter?($0, error) }
                    ?? error.localizedDescription
                _ = state.markFailed(entryID, message: message)
                if let failed = state.entry(id: entryID) {
                    onWorkerFailed?(failed, error, message)
                }
            }
        }

        notifyStateChanged()
        waiters.forEach { $0.resume() }
        // Only now that the previous owned worker has confirmed exit may we pump the next item.
        pumpQueue()
    }

    private func notifyStateChanged() {
        onStateChanged?()
    }
}

/// Tracks and cleans up incomplete partial install directories strictly on cancellation,
/// while preserving partial files across pause/relaunch and never deleting pre-existing installs.
public enum DownloadPartialInstallCleaner {
    public static let partialMarkerName = ".arcane-download-partial"

    /// Creates `directory` and writes `.arcane-download-partial` with `ownerKey` if the directory
    /// did not already exist (or already carried a partial marker from an earlier paused run).
    /// Returns `true` if `directory` is owned as a fresh partial download.
    @discardableResult
    public static func preparePartialDirectory(
        _ directory: URL,
        ownerKey: String,
        fileManager: FileManager = .default
    ) throws -> Bool {
        let marker = directory.appendingPathComponent(partialMarkerName)
        let existedBefore = fileManager.fileExists(atPath: directory.path)
        let hadMarker = fileManager.fileExists(atPath: marker.path)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if !existedBefore || hadMarker {
            if !hadMarker {
                let data = Data("\(ownerKey)\n".utf8)
                fileManager.createFile(atPath: marker.path, contents: data)
            }
            return true
        }
        return false
    }

    /// Removes `.arcane-download-partial` from `directory` after a download completes cleanly.
    public static func markCompleted(_ directory: URL, fileManager: FileManager = .default) {
        let marker = directory.appendingPathComponent(partialMarkerName)
        if fileManager.fileExists(atPath: marker.path) {
            try? fileManager.removeItem(at: marker)
        }
    }

    /// Removes `directory` on cancellation ONLY if it carries `.arcane-download-partial` matching
    /// `ownerKey` (and, when `completedSentinel` is supplied, only if that sentinel does not exist).
    /// Returns `true` when an orphaned partial directory was removed.
    @discardableResult
    public static func removePartialDirectoryIfOwned(
        _ directory: URL,
        ownerKey: String,
        completedSentinel: URL? = nil,
        fileManager: FileManager = .default
    ) -> Bool {
        if let completedSentinel, fileManager.fileExists(atPath: completedSentinel.path) {
            return false
        }
        guard matchesPartialMarker(in: directory, ownerKey: ownerKey, fileManager: fileManager) else {
            return false
        }
        do {
            try fileManager.removeItem(at: directory)
            return true
        } catch {
            return false
        }
    }

    /// Snapshots immediate child entry names in a shared storefront directory (e.g. Epic `base-path`).
    public static func snapshotChildNames(in directory: URL, fileManager: FileManager = .default) -> Set<String> {
        Set((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    /// Returns `true` when `appID` is already registered in `configDir/installed.json`.
    public static func isEpicAppInstalled(
        appID: String,
        configDir: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let installedURL = configDir.appendingPathComponent("installed.json")
        guard let data = try? Data(contentsOf: installedURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return json[appID] != nil
    }

    /// Marks newly created child directories under `baseDir` (compared to `beforeNames`) with
    /// `.arcane-download-partial` tagged with `ownerKey`.
    @discardableResult
    public static func markNewChildDirectoriesAsPartial(
        in baseDir: URL,
        beforeNames: Set<String>,
        ownerKey: String,
        fileManager: FileManager = .default
    ) -> [URL] {
        let added = snapshotChildNames(in: baseDir, fileManager: fileManager)
            .subtracting(beforeNames)
            .sorted()
        var marked: [URL] = []
        for name in added {
            let child = baseDir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue {
                let marker = child.appendingPathComponent(partialMarkerName)
                if !fileManager.fileExists(atPath: marker.path) {
                    fileManager.createFile(atPath: marker.path, contents: Data("\(ownerKey)\n".utf8))
                }
                marked.append(child)
            }
        }
        return marked
    }

    /// Clears `.arcane-download-partial` markers matching `ownerKey` inside `baseDir` upon completion.
    public static func clearPartialMarkers(
        in baseDir: URL,
        ownerKey: String,
        fileManager: FileManager = .default
    ) {
        for name in snapshotChildNames(in: baseDir, fileManager: fileManager) {
            let child = baseDir.appendingPathComponent(name)
            if matchesPartialMarker(in: child, ownerKey: ownerKey, fileManager: fileManager) {
                markCompleted(child, fileManager: fileManager)
            }
        }
    }

    /// Removes partial Epic install directories (newly created vs. `beforeNames` and/or marked with
    /// `ownerKey`) plus `configDir/tmp/<appID>.resume`, strictly when `appID` is not installed.
    @discardableResult
    public static func cleanupCancelledEpicInstall(
        appID: String,
        ownerKey: String,
        baseDir: URL,
        configDir: URL,
        beforeNames: Set<String>? = nil,
        fileManager: FileManager = .default
    ) -> [URL] {
        guard !isEpicAppInstalled(appID: appID, configDir: configDir, fileManager: fileManager) else {
            return []
        }
        var removed: [URL] = []
        var removedNames = Set<String>()
        let currentNames = snapshotChildNames(in: baseDir, fileManager: fileManager)

        if let beforeNames {
            for name in currentNames.subtracting(beforeNames).sorted() {
                let child = baseDir.appendingPathComponent(name)
                if (try? fileManager.removeItem(at: child)) != nil {
                    removed.append(child)
                    removedNames.insert(name)
                }
            }
        }

        for name in currentNames.subtracting(removedNames).sorted() {
            let child = baseDir.appendingPathComponent(name)
            if matchesPartialMarker(in: child, ownerKey: ownerKey, fileManager: fileManager),
               (try? fileManager.removeItem(at: child)) != nil {
                removed.append(child)
            }
        }

        let resumeFile = configDir
            .appendingPathComponent("tmp", isDirectory: true)
            .appendingPathComponent("\(appID).resume")
        if fileManager.fileExists(atPath: resumeFile.path),
           (try? fileManager.removeItem(at: resumeFile)) != nil {
            removed.append(resumeFile)
        }
        return removed
    }

    private static func matchesPartialMarker(
        in directory: URL,
        ownerKey: String,
        fileManager: FileManager
    ) -> Bool {
        let marker = directory.appendingPathComponent(partialMarkerName)
        guard let data = try? Data(contentsOf: marker),
              let content = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return content == ownerKey
    }
}
