import Darwin
import Foundation
import GamePortKit
import NXLibraryCore

/// Pending download awaiting user confirmation because the target GamePort drive is low on free space.
struct PendingDiskSpaceDownload: Identifiable, Equatable {
    let id = UUID()
    let entry: DownloadQueueEntry
    let check: DownloadDiskSpaceCheck
}

/// Unified, non-blocking FIFO download queue manager for Steam (`DepotDownloader`),
/// Epic Games (`legendary`), and GOG (`gogdl`).
///
/// Runs at most one active download worker at a time, keeps `gp.busy` free so the rest of
/// Arcane Portal stays interactive, persists queued and paused items across restarts, and
/// cleanly terminates active child processes on pause, cancel, or app quit.
@MainActor
final class DownloadQueueManager: ObservableObject {
    @Published private(set) var state: DownloadQueueState
    @Published var isPresented = false
    @Published var presentedOrigin: DownloadOrigin = .spotlight
    @Published private(set) var activeQRCode: SteamQRCode?
    @Published var diskSpacePrompt: PendingDiskSpaceDownload?

    private enum StopIntent {
        case pause
        case cancel
    }

    private let persistence: DownloadQueuePersistence
    private var gameportProvider: () -> GamePort
    private var isMovingStorageProvider: () -> Bool
    private var logHandler: (String) -> Void
    private var refreshHandler: () -> Void
    private var failureHandler: (UUID, String, String) -> Void

    private var activeTask: Task<Void, Never>?
    private var activeEntryID: UUID?
    private var stopIntent: StopIntent?
    private var estimator = DownloadTelemetryEstimator()
    private var lastDirectorySampleDate: Date = .distantPast
    private var directorySizeTask: Task<Void, Never>?
    private var sampledSteamBytes: Int64?

    /// Optional per-entry error callbacks (e.g. Spotlight game error banners for Epic downloads).
    private var entryErrorCallbacks: [UUID: @MainActor (Error) -> Void] = [:]

    init(
        persistence: DownloadQueuePersistence = DownloadQueuePersistence(),
        gameportProvider: @escaping () -> GamePort = { GamePort() },
        isMovingStorageProvider: @escaping () -> Bool = { false },
        logHandler: @escaping (String) -> Void = { _ in },
        refreshHandler: @escaping () -> Void = {},
        failureHandler: @escaping (UUID, String, String) -> Void = { _, _, _ in }
    ) {
        self.persistence = persistence
        self.gameportProvider = gameportProvider
        self.isMovingStorageProvider = isMovingStorageProvider
        self.logHandler = logHandler
        self.refreshHandler = refreshHandler
        self.failureHandler = failureHandler
        self.state = DownloadQueueState(entries: persistence.load())
    }

    func configure(
        gameportProvider: @escaping () -> GamePort,
        isMovingStorageProvider: @escaping () -> Bool,
        logHandler: @escaping (String) -> Void,
        refreshHandler: @escaping () -> Void,
        failureHandler: @escaping (UUID, String, String) -> Void = { _, _, _ in }
    ) {
        self.gameportProvider = gameportProvider
        self.isMovingStorageProvider = isMovingStorageProvider
        self.logHandler = logHandler
        self.refreshHandler = refreshHandler
        self.failureHandler = failureHandler
    }

    // MARK: - Derived state

    var entries: [DownloadQueueEntry] { state.entries }
    var activeEntry: DownloadQueueEntry? { state.activeEntry }
    var hasActiveDownload: Bool { state.hasActiveDownload }
    var queuedEntries: [DownloadQueueEntry] { state.queuedEntries }
    var pausedEntries: [DownloadQueueEntry] { state.pausedEntries }
    var completedEntries: [DownloadQueueEntry] { state.completedEntries }
    var failedEntries: [DownloadQueueEntry] { state.failedEntries }

    /// True when the compact status bar should be visible (active, queued, paused, or failed items).
    var hasVisibleActivity: Bool {
        diskSpacePrompt != nil || entries.contains { $0.status.isPending || $0.status == .failed }
    }

    /// Primary entry to highlight in the compact status bar or overlay header.
    var primaryEntry: DownloadQueueEntry? {
        activeEntry
            ?? queuedEntries.first
            ?? pausedEntries.first
            ?? failedEntries.first
            ?? completedEntries.first
    }

    func pendingEntry(storefront: DownloadStorefront, appID: String) -> DownloadQueueEntry? {
        state.pendingEntry(storefront: storefront, appID: appID)
    }

    func present(from origin: DownloadOrigin) {
        presentedOrigin = origin
        isPresented = true
    }

    func hide() {
        isPresented = false
        if !hasActiveDownload && diskSpacePrompt == nil && queuedEntries.isEmpty && pausedEntries.isEmpty && failedEntries.isEmpty {
            state.clearFinished()
            persist()
        }
    }

    // MARK: - Enqueue APIs

    func enqueueSteam(
        appID: Int,
        title: String,
        origin: DownloadOrigin,
        vacNote: Bool = false,
        update: Bool = false,
        expectedBytes: Int64? = nil
    ) {
        let entry = DownloadQueueEntry(
            storefront: .steam,
            appID: String(appID),
            title: title,
            origin: origin,
            vacNote: vacNote,
            isUpdate: update,
            expectedBytes: expectedBytes
        )
        enqueueWithChecks(entry, origin: origin)
    }

    func enqueueEpic(
        _ game: StorefrontGame,
        origin: DownloadOrigin,
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        let entry = DownloadQueueEntry(
            storefront: .epic,
            appID: game.appID,
            title: game.title,
            origin: origin,
            expectedBytes: game.sizeBytes
        )
        enqueueWithChecks(entry, origin: origin, onError: onError)
    }

    func enqueueGOG(
        gameID: String,
        title: String? = nil,
        origin: DownloadOrigin,
        expectedBytes: Int64? = nil,
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        let cleanID = gameID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        let entry = DownloadQueueEntry(
            storefront: .gog,
            appID: cleanID,
            title: title ?? "GOG \(cleanID)",
            origin: origin,
            expectedBytes: expectedBytes
        )
        enqueueWithChecks(entry, origin: origin, onError: onError)
    }

    private func enqueueWithChecks(
        _ entry: DownloadQueueEntry,
        origin: DownloadOrigin,
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        if isMovingStorageProvider() {
            logHandler("✗ Wait for the GamePort storage move to finish before downloading \(entry.title).")
            return
        }

        if let existing = state.pendingEntry(storefront: entry.storefront, appID: entry.appID) {
            if existing.status == .paused {
                resume(id: existing.id)
            }
            present(from: origin)
            return
        }

        let kit = gameportProvider()
        let isCustom = StoragePreference.load().customRoot != nil && StoragePreference.offlineRoot() == nil
        let info = StorageInfo.inspect(kit.paths.root, isCustom: isCustom)
        let check = DownloadDiskSpaceCheck.evaluate(
            freeBytes: info.freeBytes,
            requiredBytes: entry.expectedBytes,
            volumeName: info.volumeName
        )

        if check.severity.requiresConfirmation {
            if let onError { entryErrorCallbacks[entry.id] = onError }
            diskSpacePrompt = PendingDiskSpaceDownload(entry: entry, check: check)
            present(from: origin)
            if let msg = check.severity.message {
                logHandler("✗ \(msg)")
            }
            return
        }

        commitEnqueue(entry, origin: origin, onError: onError)
    }

    func confirmDiskSpacePrompt() {
        guard let prompt = diskSpacePrompt else { return }
        let callback = entryErrorCallbacks[prompt.entry.id]
        diskSpacePrompt = nil
        commitEnqueue(prompt.entry, origin: prompt.entry.origin, onError: callback)
    }

    func cancelDiskSpacePrompt() {
        if let prompt = diskSpacePrompt {
            entryErrorCallbacks.removeValue(forKey: prompt.entry.id)
        }
        diskSpacePrompt = nil
        if entries.isEmpty {
            isPresented = false
        }
    }

    private func commitEnqueue(
        _ entry: DownloadQueueEntry,
        origin: DownloadOrigin,
        onError: (@MainActor (Error) -> Void)?
    ) {
        let result = state.enqueue(entry)
        switch result {
        case .alreadyPresent:
            present(from: origin)
            return
        case .enqueued(let id):
            if let onError { entryErrorCallbacks[id] = onError }
            if hasActiveDownload {
                logHandler("▶ Queued \(entry.title) (\(entry.storefront.displayName))")
            }
            persist()
            present(from: origin)
            pumpQueue()
        }
    }

    // MARK: - Queue Controls

    func pause(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        if entry.status == .queued {
            _ = state.markPaused(id)
            logHandler("⏸ Paused \(entry.title)")
            persist()
            return
        }
        guard entry.status.isActive, activeEntryID == id else { return }
        stopIntent = .pause
        activeQRCode = nil
        _ = state.markPaused(id)
        logHandler("⏸ Paused \(entry.title)")
        persist()
        terminateActiveWorker(for: entry, timeout: 2)
        pumpQueue()
    }

    func pauseActive() {
        guard let active = activeEntry else { return }
        pause(id: active.id)
    }

    func resume(id: UUID) {
        guard let entry = state.entry(id: id), entry.status == .paused else { return }
        if isMovingStorageProvider() {
            logHandler("✗ Wait for the GamePort storage move to finish before resuming \(entry.title).")
            return
        }
        _ = state.resume(id)
        logHandler("▶ Resuming \(entry.title)")
        persist()
        pumpQueue()
    }

    func cancel(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        entryErrorCallbacks.removeValue(forKey: id)
        if entry.status.isActive && activeEntryID == id {
            stopIntent = .cancel
            activeQRCode = nil
            _ = state.remove(id)
            logHandler("✗ Cancelled download of \(entry.title)")
            persist()
            terminateActiveWorker(for: entry, timeout: 2)
            refreshHandler()
            pumpQueue()
        } else {
            _ = state.remove(id)
            logHandler("✗ Removed \(entry.title) from download queue")
            persist()
        }
        if entries.isEmpty && diskSpacePrompt == nil {
            isPresented = false
        }
    }

    func cancelActive() {
        guard let active = activeEntry else { return }
        cancel(id: active.id)
    }

    func retry(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        guard state.retry(id) else { return }
        logHandler("▶ Retrying \(entry.title)")
        persist()
        pumpQueue()
    }

    func remove(id: UUID) {
        cancel(id: id)
    }

    func clearFinished() {
        state.clearFinished()
        persist()
        if entries.isEmpty && diskSpacePrompt == nil {
            isPresented = false
        }
    }

    /// Cleanly terminates any running child download process on `NSApplication.willTerminateNotification`
    /// while persisting paused/queued entries (with any active item saved as `.paused`) for next launch.
    func terminateForAppExit(gameport: GamePort) {
        persist()
        guard let active = activeEntry else { return }
        stopIntent = .pause
        activeTask?.cancel()
        activeTask = nil
        directorySizeTask?.cancel()
        directorySizeTask = nil
        activeEntryID = nil
        Self.stopStorefrontProcess(for: active, gameport: gameport, timeout: 2)
    }

    // MARK: - Queue Execution (single active worker)

    private func pumpQueue() {
        guard activeTask == nil, !hasActiveDownload else { return }
        guard !isMovingStorageProvider() else { return }
        guard let nextID = state.nextRunnableID(), let entry = state.entry(id: nextID) else { return }

        stopIntent = nil
        activeEntryID = nextID
        activeQRCode = nil
        estimator.reset()
        sampledSteamBytes = nil
        lastDirectorySampleDate = .distantPast

        let kit = gameportProvider()
        switch entry.storefront {
        case .steam:
            startSteamWorker(entry: entry, kit: kit)
        case .epic:
            startEpicWorker(entry: entry, kit: kit)
        case .gog:
            startGOGWorker(entry: entry, kit: kit)
        }
    }

    private func startSteamWorker(entry: DownloadQueueEntry, kit: GamePort) {
        guard let appID = entry.steamAppID else {
            finishWithFailure(id: entry.id, title: entry.title, error: GamePortError.invalid("Invalid Steam AppID \(entry.appID)"))
            return
        }
        let downloader = kit.steamQRDownloader
        let account = ExternalDiscovery.macSteamAccountName()
        let silent = downloader.canSignInSilently(preferredAccount: account)
        let initialStatus = silent
            ? L10n.text("Signing in to Steam…")
            : L10n.text("Requesting a sign-in QR code…")
        _ = state.markPreparing(entry.id, statusLine: initialStatus)
        persist()
        logHandler(entry.isUpdate
            ? "▶ Checking \(entry.title) for updates (Steam \(appID))"
            : "▶ Downloading \(entry.title) (Steam \(appID))")

        let depotDir = kit.steamDepot.depotDirectory(appID: appID)
        let entryID = entry.id
        let title = entry.title

        activeTask = Task { [weak self] in
            let stream = downloader.download(appID: appID, title: title, preferredAccount: account)
            do {
                for try await event in stream {
                    guard let self, self.activeEntryID == entryID else { return }
                    self.applySteamEvent(event, entryID: entryID, title: title, depotDir: depotDir)
                }
                guard let self, self.activeEntryID == entryID else { return }
                self.finishActiveSlotAndPump()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.activeEntryID == entryID else { return }
                if self.stopIntent != nil { return }
                self.finishWithFailure(
                    id: entryID,
                    title: title,
                    error: error,
                    fallback: "Could not download \(title). Check your connection and Steam sign-in, then try again."
                )
            }
        }
    }

    private func applySteamEvent(_ event: SteamQRDownloadEvent, entryID: UUID, title: String, depotDir: URL) {
        switch event {
        case .installingTool(let msg):
            _ = state.markPreparing(entryID, statusLine: msg)
        case .status(let msg):
            _ = state.updateEntry(entryID) { item in
                item.telemetry.statusLine = msg
                if item.status == .queued { item.status = .preparing }
            }
        case .qrCode(let code):
            activeQRCode = code
            _ = state.markAwaitingSignIn(entryID, statusLine: L10n.text("Waiting for approval in the Steam Mobile App…"))
        case .waitingForMobileApproval:
            _ = state.markAwaitingSignIn(entryID, statusLine: L10n.text("Waiting for approval in the Steam Mobile App…"))
        case .signedIn(let acct):
            activeQRCode = nil
            _ = state.updateEntry(entryID) { item in
                item.account = acct
                item.status = .preparing
                item.telemetry.statusLine = L10n.format("Signed in as %@ — preparing download…", [acct])
            }
        case .downloading(let pct, let detail):
            activeQRCode = nil
            scheduleSteamDirectorySample(depotDir: depotDir, entryID: entryID)
            let now = Date()
            let totalBytes = state.entry(id: entryID)?.expectedBytes
            let sample = estimator.sample(
                now: now,
                downloadedBytes: sampledSteamBytes,
                totalBytes: totalBytes,
                percent: pct
            )
            var telemetry = state.entry(id: entryID)?.telemetry ?? DownloadTelemetry()
            telemetry.percent = pct
            telemetry.downloadedBytes = sampledSteamBytes
            telemetry.totalBytes = totalBytes
            telemetry.bytesPerSecond = sample.bytesPerSecond
            telemetry.etaSeconds = sample.etaSeconds
            telemetry.detail = detail
            _ = state.markDownloading(entryID, telemetry: telemetry, now: now)
        case .updateChecked(let changed):
            _ = state.updateEntry(entryID) { $0.updateChanged = changed }
        case .completed(_, let exe):
            activeQRCode = nil
            let changed = state.entry(id: entryID)?.updateChanged
            switch changed {
            case false?: logHandler("✓ \(title) is up to date")
            case true?: logHandler("✓ Updated \(title)")
            case nil: logHandler("✓ Downloaded \(title)\(exe.map { " (\($0.lastPathComponent))" } ?? "")")
            }
            _ = state.markCompleted(entryID, executablePath: exe?.path, updateChanged: changed)
            entryErrorCallbacks.removeValue(forKey: entryID)
            persist()
            refreshHandler()
        }
    }

    private func scheduleSteamDirectorySample(depotDir: URL, entryID: UUID) {
        let now = Date()
        guard now.timeIntervalSince(lastDirectorySampleDate) >= 2.5, directorySizeTask == nil else { return }
        lastDirectorySampleDate = now
        directorySizeTask = Task.detached(priority: .utility) { [weak self] in
            let bytes = Self.quickDirectorySize(at: depotDir, maxFiles: 12_000)
            await MainActor.run {
                guard let self else { return }
                self.directorySizeTask = nil
                if self.activeEntryID == entryID, let bytes {
                    self.sampledSteamBytes = bytes
                }
            }
        }
    }

    private func startEpicWorker(entry: DownloadQueueEntry, kit: GamePort) {
        let entryID = entry.id
        let appName = entry.appID
        let title = entry.title
        _ = state.markPreparing(entryID, statusLine: L10n.text("Starting Epic Games download…"))
        persist()
        logHandler("▶ Downloading \(title) (Epic Games)")

        activeTask = Task { [weak self] in
            do {
                let progress: ProgressHandler = { [weak self] line in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeEntryID == entryID else { return }
                        self.applyStorefrontProgressLine(line, storefront: .epic, entryID: entryID)
                    }
                }
                _ = try await kit.epic.download(appName: appName, progress: progress)
                guard let self, self.activeEntryID == entryID else { return }
                self.logHandler("✓ Downloaded \(title) (Epic Games)")
                _ = self.state.markCompleted(entryID)
                self.entryErrorCallbacks.removeValue(forKey: entryID)
                self.persist()
                self.refreshHandler()
                self.finishActiveSlotAndPump()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.activeEntryID == entryID else { return }
                if self.stopIntent != nil { return }
                self.finishWithFailure(
                    id: entryID,
                    title: title,
                    error: error,
                    fallback: "Could not download \(title) from Epic Games. Check your connection and Epic sign-in, then try again."
                )
            }
        }
    }

    private func startGOGWorker(entry: DownloadQueueEntry, kit: GamePort) {
        let entryID = entry.id
        let gameID = entry.appID
        let title = entry.title
        _ = state.markPreparing(entryID, statusLine: L10n.text("Starting GOG download…"))
        persist()
        logHandler("▶ Downloading \(title) (GOG)")

        activeTask = Task { [weak self] in
            do {
                let progress: ProgressHandler = { [weak self] line in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeEntryID == entryID else { return }
                        self.applyStorefrontProgressLine(line, storefront: .gog, entryID: entryID)
                    }
                }
                _ = try await kit.gog.download(gameID: gameID, progress: progress)
                guard let self, self.activeEntryID == entryID else { return }
                self.logHandler("✓ Downloaded \(title) (GOG)")
                _ = self.state.markCompleted(entryID)
                self.entryErrorCallbacks.removeValue(forKey: entryID)
                self.persist()
                self.refreshHandler()
                self.finishActiveSlotAndPump()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.activeEntryID == entryID else { return }
                if self.stopIntent != nil { return }
                self.finishWithFailure(
                    id: entryID,
                    title: title,
                    error: error,
                    fallback: "Could not download \(title) from GOG. Check your connection and GOG sign-in, then try again."
                )
            }
        }
    }

    private func applyStorefrontProgressLine(_ line: String, storefront: DownloadStorefront, entryID: UUID) {
        let parsed = storefront == .epic
            ? DownloadProgressParser.parseLegendaryLine(line)
            : DownloadProgressParser.parseGOGLine(line)
        let now = Date()
        var telemetry = state.entry(id: entryID)?.telemetry ?? DownloadTelemetry()
        if let parsed {
            if let pct = parsed.percent { telemetry.percent = pct }
            if let done = parsed.downloadedBytes { telemetry.downloadedBytes = done }
            if let total = parsed.totalBytes { telemetry.totalBytes = total }
            let sample = estimator.sample(
                now: now,
                downloadedBytes: telemetry.downloadedBytes,
                totalBytes: telemetry.totalBytes ?? state.entry(id: entryID)?.expectedBytes,
                percent: telemetry.percent,
                explicitBytesPerSecond: parsed.bytesPerSecond,
                explicitETA: parsed.etaSeconds
            )
            telemetry.bytesPerSecond = sample.bytesPerSecond
            telemetry.etaSeconds = sample.etaSeconds
            telemetry.detail = parsed.detail ?? line
            telemetry.statusLine = nil
            _ = state.markDownloading(entryID, telemetry: telemetry, now: now)
        } else {
            telemetry.statusLine = line
            _ = state.updateEntry(entryID) { item in
                item.telemetry = telemetry
            }
        }
    }

    private func finishWithFailure(id: UUID, title: String, error: Error, fallback: String? = nil) {
        activeQRCode = nil
        let friendly = GamePortErrorPresentation.message(
            for: error,
            fallback: fallback ?? "Could not download \(title). Check your connection and try again."
        )
        _ = state.markFailed(id, message: friendly)
        logHandler("✗ \(title): \(error)")
        if let callback = entryErrorCallbacks.removeValue(forKey: id) {
            callback(error)
        }
        failureHandler(id, title, friendly)
        persist()
        refreshHandler()
        finishActiveSlotAndPump()
    }

    private func finishActiveSlotAndPump() {
        activeTask = nil
        directorySizeTask?.cancel()
        directorySizeTask = nil
        activeEntryID = nil
        stopIntent = nil
        pumpQueue()
    }

    private func terminateActiveWorker(for entry: DownloadQueueEntry, timeout: TimeInterval) {
        activeTask?.cancel()
        activeTask = nil
        directorySizeTask?.cancel()
        directorySizeTask = nil
        activeEntryID = nil
        let kit = gameportProvider()
        Task.detached(priority: .userInitiated) {
            Self.stopStorefrontProcess(for: entry, gameport: kit, timeout: timeout)
        }
    }

    private func persist() {
        persistence.save(state.entries)
    }

    // MARK: - Process Termination & Disk Sampling Helpers

    private nonisolated static func stopStorefrontProcess(for entry: DownloadQueueEntry, gameport: GamePort, timeout: TimeInterval) {
        switch entry.storefront {
        case .steam:
            if let appID = entry.steamAppID {
                let dir = gameport.steamDepot.depotDirectory(appID: appID)
                gameport.steamQRDownloader.tool.stopRunning(directory: dir, timeout: timeout)
            } else {
                gameport.steamQRDownloader.tool.stopRunning(directory: nil, timeout: timeout)
            }
        case .epic:
            stopMatchingProcesses(binaryPath: gameport.epic.binaryURL.path, argumentToken: entry.appID, timeout: timeout)
        case .gog:
            stopMatchingProcesses(binaryPath: gameport.gog.binaryURL.path, argumentToken: entry.appID, timeout: timeout)
        }
    }

    private nonisolated static func stopMatchingProcesses(binaryPath: String, argumentToken: String, timeout: TimeInterval) {
        let pids = matchingPIDs(binaryPath: binaryPath, argumentToken: argumentToken)
        guard !pids.isEmpty else { return }
        pids.forEach { kill($0, SIGTERM) }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, pids.contains(where: { kill($0, 0) == 0 }) {
            usleep(100_000)
        }
        pids.filter { kill($0, 0) == 0 }.forEach { kill($0, SIGKILL) }
    }

    private nonisolated static func matchingPIDs(binaryPath: String, argumentToken: String) -> [Int32] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axww", "-o", "pid=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return output.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " "),
                  let pid = Int32(line[..<space]) else { return nil }
            let command = line[space...].trimmingCharacters(in: .whitespaces)
            guard command.hasPrefix(binaryPath + " ") || command == binaryPath else { return nil }
            if !argumentToken.isEmpty {
                guard command.contains(" \(argumentToken) ") || command.hasSuffix(" \(argumentToken)") else { return nil }
            }
            return pid
        }
    }

    private nonisolated static func quickDirectorySize(at url: URL, maxFiles: Int) -> Int64? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else { return nil }
        var total: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if count > maxFiles { return nil }
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
