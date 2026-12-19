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
/// Delegates queue execution to `DownloadQueueCoordinator` so at most one owned worker
/// is live at a time, pause/cancel transition through `.stopping` until the owned child
/// process confirms exit, and unrelated processes are never signalled by name/title match.
@MainActor
final class DownloadQueueManager: ObservableObject {
    @Published private(set) var state: DownloadQueueState
    @Published var isPresented = false
    @Published var presentedOrigin: DownloadOrigin = .spotlight
    @Published private(set) var activeQRCode: SteamQRCode?
    @Published var diskSpacePrompt: PendingDiskSpaceDownload?

    private let persistence: DownloadQueuePersistence
    private let coordinator: DownloadQueueCoordinator
    private var gameportProvider: () -> GamePort
    private var isMovingStorageProvider: () -> Bool
    private var logHandler: (String) -> Void
    private var refreshHandler: () -> Void
    private var failureHandler: (UUID, String, String) -> Void

    private var estimator = DownloadTelemetryEstimator()
    private var lastDirectorySampleDate: Date = .distantPast
    private var directorySizeTask: Task<Void, Never>?
    private var sampledSteamBytes: Int64?

    private struct EpicInstallBaseline {
        let baseDir: URL
        let configDir: URL
        let beforeNames: Set<String>
    }

    /// Optional per-entry error callbacks (e.g. Spotlight game error banners for Epic downloads).
    private var entryErrorCallbacks: [UUID: @MainActor (Error) -> Void] = [:]
    /// Snapshots of Epic `gamesDir` taken before fresh installs so cancellation removes only newly created partial dirs.
    private var epicInstallBaselines: [UUID: EpicInstallBaseline] = [:]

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

        let loaded = persistence.load()
        self.state = DownloadQueueState(entries: loaded)
        self.coordinator = DownloadQueueCoordinator(initialEntries: loaded) { _, _, _ in
            DownloadWorkerOutcome()
        }
        wireCoordinator()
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

    private func wireCoordinator() {
        coordinator.canStartWorker = { [weak self] in
            guard let self else { return false }
            return !self.isMovingStorageProvider()
        }

        coordinator.errorMessageFormatter = { entry, error in
            let fallback: String
            switch entry.storefront {
            case .steam:
                fallback = "Could not download \(entry.title). Check your connection and Steam sign-in, then try again."
            case .epic:
                fallback = "Could not download \(entry.title) from Epic Games. Check your connection and Epic sign-in, then try again."
            case .gog:
                fallback = "Could not download \(entry.title) from GOG. Check your connection and GOG sign-in, then try again."
            }
            return GamePortErrorPresentation.message(for: error, fallback: fallback)
        }

        coordinator.onStateChanged = { [weak self] in
            guard let self else { return }
            self.state = self.coordinator.state
            self.persist()
        }

        coordinator.onWorkerCompleted = { [weak self] entry, outcome in
            guard let self else { return }
            self.activeQRCode = nil
            self.stopDirectorySampling()
            self.entryErrorCallbacks.removeValue(forKey: entry.id)
            switch entry.storefront {
            case .steam:
                switch outcome.updateChanged {
                case false?: self.logHandler("✓ \(entry.title) is up to date")
                case true?: self.logHandler("✓ Updated \(entry.title)")
                case nil:
                    let exeName = outcome.executablePath.map { URL(fileURLWithPath: $0).lastPathComponent }
                    self.logHandler("✓ Downloaded \(entry.title)\(exeName.map { " (\($0))" } ?? "")")
                }
            case .epic:
                if let baseline = self.epicInstallBaselines.removeValue(forKey: entry.id) {
                    DownloadPartialInstallCleaner.clearPartialMarkers(
                        in: baseline.baseDir,
                        ownerKey: entry.deduplicationKey
                    )
                }
                self.logHandler("✓ Downloaded \(entry.title) (Epic Games)")
            case .gog:
                self.logHandler("✓ Downloaded \(entry.title) (GOG)")
            }
            self.refreshHandler()
        }

        coordinator.onWorkerFailed = { [weak self] entry, error, friendly in
            guard let self else { return }
            self.activeQRCode = nil
            self.stopDirectorySampling()
            self.logHandler("✗ \(entry.title): \(error)")
            if let callback = self.entryErrorCallbacks.removeValue(forKey: entry.id) {
                callback(error)
            }
            self.failureHandler(entry.id, entry.title, friendly)
            self.refreshHandler()
        }

        coordinator.onWorkerPaused = { [weak self] entry in
            guard let self else { return }
            self.activeQRCode = nil
            self.stopDirectorySampling()
            if entry.storefront == .epic, let baseline = self.epicInstallBaselines[entry.id] {
                DownloadPartialInstallCleaner.markNewChildDirectoriesAsPartial(
                    in: baseline.baseDir,
                    beforeNames: baseline.beforeNames,
                    ownerKey: entry.deduplicationKey
                )
            }
            self.logHandler("⏸ Paused \(entry.title)")
        }

        coordinator.onWorkerCancelled = { [weak self] entry in
            guard let self else { return }
            self.activeQRCode = nil
            self.stopDirectorySampling()
            self.entryErrorCallbacks.removeValue(forKey: entry.id)
            self.cleanupPartialInstall(for: entry)
            self.logHandler("✗ Cancelled download of \(entry.title)")
            self.refreshHandler()
            if self.entries.isEmpty && self.diskSpacePrompt == nil {
                self.isPresented = false
            }
        }

        coordinator.setWorkerRunner { [weak self] entry, handle, emit in
            guard let self else { throw CancellationError() }
            let kit = await MainActor.run { () -> GamePort in
                self.activeQRCode = nil
                self.estimator.reset()
                self.sampledSteamBytes = nil
                self.lastDirectorySampleDate = .distantPast
                self.stopDirectorySampling()
                return self.gameportProvider()
            }
            switch entry.storefront {
            case .steam:
                return try await self.runSteamWorker(entry: entry, kit: kit, handle: handle, emit: emit)
            case .epic:
                return try await self.runEpicWorker(entry: entry, kit: kit, handle: handle, emit: emit)
            case .gog:
                return try await self.runGOGWorker(entry: entry, kit: kit, handle: handle, emit: emit)
            }
        }
    }

    // MARK: - Derived state

    var entries: [DownloadQueueEntry] { state.entries }
    var activeEntry: DownloadQueueEntry? { state.activeEntry }
    var hasActiveDownload: Bool { state.hasActiveDownload }
    var isStoppingActiveDownload: Bool { coordinator.isStoppingActiveWorker }
    var queuedEntries: [DownloadQueueEntry] { state.queuedEntries }
    var pausedEntries: [DownloadQueueEntry] { state.pausedEntries }
    var completedEntries: [DownloadQueueEntry] { state.completedEntries }
    var failedEntries: [DownloadQueueEntry] { state.failedEntries }

    /// True when the compact status bar should be visible (active, stopping, queued, paused, or failed items).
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
            coordinator.clearFinished()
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
            if existing.status == .paused || (existing.status == .stopping && coordinator.activeStopIntent == .pause) {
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
        let hadActive = hasActiveDownload
        let result = coordinator.enqueue(entry, autoPump: false)
        switch result {
        case .alreadyPresent:
            present(from: origin)
            return
        case .enqueued(let id):
            if let onError { entryErrorCallbacks[id] = onError }
            if hadActive {
                logHandler("▶ Queued \(entry.title) (\(entry.storefront.displayName))")
            }
            present(from: origin)
            coordinator.pumpQueue()
        }
    }

    // MARK: - Queue Controls

    func pause(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        if entry.status.isActive && coordinator.activeEntryID == id {
            activeQRCode = nil
            stopDirectorySampling()
        }
        coordinator.pause(id: id, statusLine: L10n.text("Pausing…"))
    }

    func pauseActive() {
        guard let active = activeEntry else { return }
        pause(id: active.id)
    }

    func resume(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        guard entry.status == .paused || (entry.status == .stopping && coordinator.activeStopIntent == .pause) else { return }
        if isMovingStorageProvider() {
            logHandler("✗ Wait for the GamePort storage move to finish before resuming \(entry.title).")
            return
        }
        logHandler("▶ Resuming \(entry.title)")
        coordinator.resume(id: id, restartingStatusLine: L10n.text("Restarting…"))
    }

    func cancel(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        entryErrorCallbacks.removeValue(forKey: id)
        if entry.status.isActive && coordinator.activeEntryID == id {
            activeQRCode = nil
            stopDirectorySampling()
        }
        coordinator.cancel(id: id, statusLine: L10n.text("Cancelling…"))
    }

    func cancelActive() {
        guard let active = activeEntry else { return }
        cancel(id: active.id)
    }

    func retry(id: UUID) {
        guard let entry = state.entry(id: id) else { return }
        logHandler("▶ Retrying \(entry.title)")
        coordinator.retry(id: id)
    }

    func remove(id: UUID) {
        cancel(id: id)
    }

    func clearFinished() {
        coordinator.clearFinished()
        if entries.isEmpty && diskSpacePrompt == nil {
            isPresented = false
        }
    }

    /// Cleanly terminates strictly the owned active child process on `NSApplication.willTerminateNotification`
    /// while persisting paused/queued entries (with any active item saved as `.paused`) for next launch.
    func terminateForAppExit(gameport _: GamePort) {
        persist()
        stopDirectorySampling()
        let activeEpic = activeEntry.flatMap { $0.storefront == .epic ? $0 : nil }
        coordinator.terminateForAppExit(gracePeriod: 2.0)
        if let activeEpic, let baseline = epicInstallBaselines[activeEpic.id] {
            DownloadPartialInstallCleaner.markNewChildDirectoriesAsPartial(
                in: baseline.baseDir,
                beforeNames: baseline.beforeNames,
                ownerKey: activeEpic.deduplicationKey
            )
        }
    }

    // MARK: - Storefront Workers (strictly owned child processes)

    private nonisolated func runSteamWorker(
        entry: DownloadQueueEntry,
        kit: GamePort,
        handle: DownloadWorkerHandle,
        emit: @escaping @MainActor (DownloadWorkerEvent) -> Void
    ) async throws -> DownloadWorkerOutcome {
        guard let appID = entry.steamAppID else {
            throw GamePortError.invalid("Invalid Steam AppID \(entry.appID)")
        }
        let tool = kit.steamQRDownloader.tool
        let depots = kit.steamQRDownloader.depots
        let destination = depots.depotDirectory(appID: appID)
        let preferredAccount = ExternalDiscovery.macSteamAccountName()
        let silent = tool.cachedAccount(preferred: preferredAccount) != nil

        let initialStatus = await MainActor.run { () -> String in
            let msg = silent
                ? L10n.text("Signing in to Steam…")
                : L10n.text("Requesting a sign-in QR code…")
            self.logHandler(entry.isUpdate
                ? "▶ Checking \(entry.title) for updates (Steam \(appID))"
                : "▶ Downloading \(entry.title) (Steam \(appID))")
            return msg
        }
        await emit(.preparing(statusLine: initialStatus))

        if !tool.isInstalled {
            if handle.isStopRequested { throw CancellationError() }
            await emit(.preparing(statusLine: "Installing DepotDownloader \(DepotDownloaderTool.version)…"))
            try await tool.install { msg in
                Task { @MainActor in
                    emit(.preparing(statusLine: msg))
                }
            }
        }
        if handle.isStopRequested { throw CancellationError() }

        let fm = FileManager.default
        let manifest = SteamDepotManager.appManifestURL(appID: appID, in: destination)
        let updating = fm.fileExists(atPath: manifest.path)
        if updating || entry.isUpdate {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } else {
            try DownloadPartialInstallCleaner.preparePartialDirectory(destination, ownerKey: entry.deduplicationKey)
        }
        try fm.createDirectory(at: tool.homeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination.appendingPathComponent(".DepotDownloader"), withIntermediateDirectories: true)

        let before = SteamDepotManager.downloadedManifests(in: destination)

        var login: DepotDownloaderTool.Login
        if let acct = tool.cachedAccount(preferred: preferredAccount) {
            login = .remembered(account: acct)
        } else {
            login = .qrCode
        }

        var attempt = 0
        while true {
            attempt += 1
            if handle.isStopRequested { throw CancellationError() }
            if case .remembered(let acct) = login {
                await emit(.status("Signing in as \(acct) (remembered)…"))
            }

            let arguments = DepotDownloaderTool.arguments(appID: appID, directory: destination, login: login, validate: false)
            var env = ProcessInfo.processInfo.environment
            env["HOME"] = tool.homeDir.path
            env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
            env["DOTNET_NOLOGO"] = "1"

            let logURL = tool.logsDir.appendingPathComponent("\(appID).log")
            try? fm.createDirectory(at: tool.logsDir, withIntermediateDirectories: true)
            let redacted = Self.redactedSteamArguments(arguments)
            fm.createFile(atPath: logURL.path, contents: Data("$ DepotDownloader \(redacted.joined(separator: " "))\n".utf8))
            let logFile = try? FileHandle(forWritingTo: logURL)
            logFile?.seekToEndOfFile()
            defer { try? logFile?.close() }

            let owned = OwnedDownloadProcess()
            handle.registerStop(
                { owned.requestStop(gracePeriod: 2.0) },
                sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
            )

            let parserBox = SteamParserBox(before: before, manifest: manifest, destination: destination, logFile: logFile)
            let procResult = try await owned.run(
                executableURL: tool.binaryURL,
                arguments: arguments,
                environment: env,
                currentDirectoryURL: tool.toolDir
            ) { [weak self] line in
                let parsed = parserBox.consume(line)
                if parsed.needsQRStop {
                    // Stop strictly this owned process because DepotDownloader would block on stdin.
                    owned.requestStop(gracePeriod: 1.0)
                }
                for event in parsed.events {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.forwardSteamEvent(event, entryID: entry.id, depotDir: destination, emit: emit)
                    }
                }
            }

            if handle.isStopRequested || (procResult.wasStopped && parserBox.needsQR == nil) {
                throw CancellationError()
            }

            if let account = parserBox.signedInAccount, login != .anonymous {
                tool.rememberAccount(account)
            }

            if let needsQR = parserBox.needsQR {
                if case .remembered(let acct) = login, attempt == 1 {
                    tool.forgetAccount(acct)
                    await emit(.status("Remembered sign-in expired (\(needsQR)). Showing a QR code…"))
                    login = .qrCode
                    continue
                }
                throw SteamQRDownloadError.signInFailed(needsQR)
            }

            if procResult.terminationStatus == 0 && parserBox.fatal == nil {
                var updateChanged: Bool?
                if updating {
                    let changed = SteamDepotManager.downloadedManifests(in: destination) != before
                    updateChanged = changed
                    await emit(.updateChecked(changed: changed))
                }
                let exe = SteamDepotManager.mainExecutable(appID: appID, in: destination, preferredName: entry.title, paths: kit.paths)
                try SteamDepotManager.markDownloadComplete(
                    appID: appID,
                    name: entry.title,
                    in: destination
                )
                DownloadPartialInstallCleaner.markCompleted(destination)
                return DownloadWorkerOutcome(executablePath: exe?.path, updateChanged: updateChanged)
            }

            if parserBox.lastError?.hasPrefix("Unable to login to Steam3") == true, arguments.contains("-username") {
                if case .remembered(let acct) = login, attempt == 1 {
                    tool.forgetAccount(acct)
                    await emit(.status("Remembered sign-in expired. Showing a QR code…"))
                    login = .qrCode
                    continue
                }
            }

            let detail = parserBox.failureDetail()
            let message = [detail, "log: \(logURL.path)"].compactMap { $0 }.joined(separator: " — ")
            throw SteamQRDownloadError.failed(status: procResult.terminationStatus, detail: message)
        }
    }

    private func forwardSteamEvent(
        _ event: SteamQRDownloadEvent,
        entryID: UUID,
        depotDir: URL,
        emit: @MainActor (DownloadWorkerEvent) -> Void
    ) {
        guard coordinator.activeEntryID == entryID, !coordinator.isStoppingActiveWorker else { return }
        switch event {
        case .installingTool(let msg):
            emit(.preparing(statusLine: msg))
        case .status(let msg):
            emit(.status(msg))
        case .qrCode(let code):
            activeQRCode = code
            emit(.awaitingSignIn(statusLine: L10n.text("Waiting for approval in the Steam Mobile App…")))
        case .waitingForMobileApproval:
            emit(.awaitingSignIn(statusLine: L10n.text("Waiting for approval in the Steam Mobile App…")))
        case .signedIn(let acct):
            activeQRCode = nil
            emit(.signedIn(account: acct, statusLine: L10n.format("Signed in as %@ — preparing download…", [acct])))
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
            emit(.progress(telemetry))
        case .updateChecked(let changed):
            emit(.updateChecked(changed: changed))
        case .completed:
            break
        }
    }

    private nonisolated func runEpicWorker(
        entry: DownloadQueueEntry,
        kit: GamePort,
        handle: DownloadWorkerHandle,
        emit: @escaping @MainActor (DownloadWorkerEvent) -> Void
    ) async throws -> DownloadWorkerOutcome {
        guard kit.epic.isInstalled else { throw GamePortError.missing("legendary is not installed") }
        guard kit.epic.isSignedIn else { throw GamePortError.missing("Sign in to Epic Games first") }
        let targetBase = kit.epic.gamesDir
        let configDir = kit.epic.configDir
        try FileManager.default.createDirectory(at: targetBase, withIntermediateDirectories: true)
        if !DownloadPartialInstallCleaner.isEpicAppInstalled(appID: entry.appID, configDir: configDir) {
            let beforeNames = DownloadPartialInstallCleaner.snapshotChildNames(in: targetBase)
            await MainActor.run {
                if self.epicInstallBaselines[entry.id] == nil {
                    self.epicInstallBaselines[entry.id] = EpicInstallBaseline(
                        baseDir: targetBase,
                        configDir: configDir,
                        beforeNames: beforeNames
                    )
                }
            }
        }

        let initialStatus = await MainActor.run { () -> String in
            self.logHandler("▶ Downloading \(entry.title) (Epic Games)")
            return L10n.text("Starting Epic Games download…")
        }
        await emit(.preparing(statusLine: initialStatus))

        let args = ["install", entry.appID, "--platform", "Windows", "--base-path", targetBase.path, "-y"]
        var env = ProcessInfo.processInfo.environment
        env["LEGENDARY_CONFIG_PATH"] = kit.epic.configDir.path

        let owned = OwnedDownloadProcess()
        handle.registerStop(
            { owned.requestStop(gracePeriod: 2.0) },
            sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
        )

        let procResult = try await owned.run(
            executableURL: kit.epic.binaryURL,
            arguments: args,
            environment: env
        ) { [weak self] line in
            guard !line.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.forwardStorefrontProgressLine(line, storefront: .epic, entryID: entry.id, emit: emit)
            }
        }

        if handle.isStopRequested || procResult.wasStopped {
            throw CancellationError()
        }
        guard procResult.terminationStatus == 0 else {
            throw GamePortError.process("legendary install \(entry.appID)", procResult.terminationStatus)
        }
        return DownloadWorkerOutcome()
    }

    private nonisolated func runGOGWorker(
        entry: DownloadQueueEntry,
        kit: GamePort,
        handle: DownloadWorkerHandle,
        emit: @escaping @MainActor (DownloadWorkerEvent) -> Void
    ) async throws -> DownloadWorkerOutcome {
        guard kit.gog.isInstalled else { throw GamePortError.missing("gogdl is not installed") }
        guard kit.gog.isSignedIn else { throw GamePortError.missing("Sign in to GOG first") }
        let cleanID = entry.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.allSatisfy(\.isNumber) else {
            throw GamePortError.invalid("GOG game ID must be numeric")
        }
        let dest = kit.gog.gamesDir.appendingPathComponent(cleanID, isDirectory: true)
        try DownloadPartialInstallCleaner.preparePartialDirectory(dest, ownerKey: entry.deduplicationKey)

        let initialStatus = await MainActor.run { () -> String in
            self.logHandler("▶ Downloading \(entry.title) (GOG)")
            return L10n.text("Starting GOG download…")
        }
        await emit(.preparing(statusLine: initialStatus))

        let args = [
            "--auth-config-path", kit.gog.authConfigURL.path,
            "download", cleanID,
            "--platform", "windows",
            "--path", dest.path,
        ]

        let owned = OwnedDownloadProcess()
        handle.registerStop(
            { owned.requestStop(gracePeriod: 2.0) },
            sync: { grace in owned.terminateSynchronously(gracePeriod: grace) }
        )

        let procResult = try await owned.run(
            executableURL: kit.gog.binaryURL,
            arguments: args
        ) { [weak self] line in
            guard !line.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.forwardStorefrontProgressLine(line, storefront: .gog, entryID: entry.id, emit: emit)
            }
        }

        if handle.isStopRequested || procResult.wasStopped {
            throw CancellationError()
        }
        guard procResult.terminationStatus == 0 else {
            throw GamePortError.process("gogdl download \(cleanID)", procResult.terminationStatus)
        }
        DownloadPartialInstallCleaner.markCompleted(dest)
        return DownloadWorkerOutcome()
    }

    private func forwardStorefrontProgressLine(
        _ line: String,
        storefront: DownloadStorefront,
        entryID: UUID,
        emit: @MainActor (DownloadWorkerEvent) -> Void
    ) {
        guard coordinator.activeEntryID == entryID, !coordinator.isStoppingActiveWorker else { return }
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
            emit(.progress(telemetry))
        } else if line.contains("Finished") || line.contains("Done") || line.contains("ERROR") {
            emit(.status(line))
        }
    }

    // MARK: - Helpers

    private func scheduleSteamDirectorySample(depotDir: URL, entryID: UUID) {
        let now = Date()
        guard now.timeIntervalSince(lastDirectorySampleDate) >= 2.5, directorySizeTask == nil else { return }
        lastDirectorySampleDate = now
        directorySizeTask = Task.detached(priority: .utility) { [weak self] in
            let bytes = Self.quickDirectorySize(at: depotDir, maxFiles: 12_000)
            await MainActor.run {
                guard let self else { return }
                self.directorySizeTask = nil
                if self.coordinator.activeEntryID == entryID, let bytes {
                    self.sampledSteamBytes = bytes
                }
            }
        }
    }

    private func stopDirectorySampling() {
        directorySizeTask?.cancel()
        directorySizeTask = nil
    }

    private func persist() {
        persistence.save(coordinator.entriesForPersistence())
    }

    /// Removes incomplete partial install artifacts strictly after cancellation confirms worker exit.
    private func cleanupPartialInstall(for entry: DownloadQueueEntry) {
        let kit = gameportProvider()
        switch entry.storefront {
        case .steam:
            guard !entry.isUpdate, let appID = entry.steamAppID else { return }
            let destination = kit.steamQRDownloader.depots.depotDirectory(appID: appID)
            let manifest = SteamDepotManager.appManifestURL(appID: appID, in: destination)
            _ = DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(
                destination,
                ownerKey: entry.deduplicationKey,
                completedSentinel: manifest
            )
        case .gog:
            let cleanID = entry.appID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else { return }
            let dest = kit.gog.gamesDir.appendingPathComponent(cleanID, isDirectory: true)
            _ = DownloadPartialInstallCleaner.removePartialDirectoryIfOwned(
                dest,
                ownerKey: entry.deduplicationKey
            )
        case .epic:
            let baseline = epicInstallBaselines.removeValue(forKey: entry.id)
            let baseDir = baseline?.baseDir ?? kit.epic.gamesDir
            let configDir = baseline?.configDir ?? kit.epic.configDir
            _ = DownloadPartialInstallCleaner.cleanupCancelledEpicInstall(
                appID: entry.appID,
                ownerKey: entry.deduplicationKey,
                baseDir: baseDir,
                configDir: configDir,
                beforeNames: baseline?.beforeNames
            )
        }
    }

    private nonisolated static func redactedSteamArguments(_ arguments: [String]) -> [String] {
        var out = arguments
        if let i = out.firstIndex(of: "-username"), i + 1 < out.count {
            out[i + 1] = "<account>"
        }
        return out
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

/// Thread-safe holder for `DepotDownloaderOutputParser` state during a single owned Steam worker run.
private final class SteamParserBox: @unchecked Sendable {
    private let lock = NSLock()
    private var parser = DepotDownloaderOutputParser()
    private let before: Set<String>
    private let manifest: URL
    private let destination: URL
    private let logFile: FileHandle?
    private var manifestRemoved = false
    private var recent: [String] = []
    private var _needsQR: String?
    private var _fatal: String?

    init(before: Set<String>, manifest: URL, destination: URL, logFile: FileHandle?) {
        self.before = before
        self.manifest = manifest
        self.destination = destination
        self.logFile = logFile
    }

    var signedInAccount: String? {
        lock.lock()
        defer { lock.unlock() }
        return parser.signedInAccount
    }

    var lastError: String? {
        lock.lock()
        defer { lock.unlock() }
        return parser.lastError
    }

    var needsQR: String? {
        lock.lock()
        defer { lock.unlock() }
        return _needsQR
    }

    var fatal: String? {
        lock.lock()
        defer { lock.unlock() }
        return _fatal
    }

    func failureDetail() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return _fatal
            ?? parser.lastError
            ?? recent.last(where: { !$0.hasPrefix("Disconnected from Steam") })
            ?? recent.last
    }

    func consume(_ text: String) -> (events: [SteamQRDownloadEvent], needsQRStop: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isQRArt = !trimmed.isEmpty && trimmed.allSatisfy { $0 == "█" || $0 == " " }
        if !isQRArt {
            if let data = (text + "\n").data(using: .utf8) {
                logFile?.write(data)
            }
            if !trimmed.isEmpty, !trimmed.hasPrefix("Pre-allocating "), !trimmed.contains("% ") {
                recent.append(trimmed)
                if recent.count > 12 { recent.removeFirst(recent.count - 12) }
            }
        }

        let out = parser.consume(text)
        for event in out.events {
            if case .downloading = event, !manifestRemoved,
               SteamDepotManager.downloadedManifests(in: destination) != before {
                manifestRemoved = true
                try? FileManager.default.removeItem(at: manifest)
            }
        }

        var needsQRStop = false
        switch out.failure {
        case .needsQRLogin(let why)?:
            _needsQR = why
            needsQRStop = true
        case .fatal(let why)?:
            _fatal = why
        case nil:
            break
        }
        return (out.events, needsQRStop)
    }
}
