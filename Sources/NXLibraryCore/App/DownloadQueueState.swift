import Foundation

/// Storefront backend for a unified Windows game download entry.
public enum DownloadStorefront: String, Codable, Sendable, Equatable, CaseIterable {
    case steam
    case epic
    case gog

    public var displayName: String {
        switch self {
        case .steam: return "Steam"
        case .epic: return "Epic Games"
        case .gog: return "GOG"
        }
    }

    public var symbolName: String {
        switch self {
        case .steam: return "arrow.down.circle.fill"
        case .epic: return "gamecontroller.fill"
        case .gog: return "opticaldisc.fill"
        }
    }
}

/// Where the download overlay was opened from, so Spotlight and Windows Games Console never both draw it.
public enum DownloadOrigin: String, Codable, Sendable, Equatable {
    case spotlight
    case console
}

/// Stop intent requested for an active download worker while it is transitioning through `.stopping`.
public enum DownloadStopIntent: String, Codable, Sendable, Equatable {
    case pause
    case cancel
}

/// Lifecycle state of one item in the unified download queue.
public enum DownloadItemStatus: String, Codable, Sendable, Equatable {
    case queued
    case preparing
    case awaitingSignIn
    case downloading
    case stopping
    case paused
    case completed
    case failed
    case cancelled

    /// True while a worker process or sign-in flow is actively running or stopping for this item.
    public var isActive: Bool {
        switch self {
        case .preparing, .awaitingSignIn, .downloading, .stopping:
            return true
        case .queued, .paused, .completed, .failed, .cancelled:
            return false
        }
    }

    /// True while an active worker has been asked to stop and has not yet confirmed exit.
    public var isStopping: Bool {
        self == .stopping
    }

    /// True while the item is still pending completion (active, stopping, queued, or paused).
    public var isPending: Bool {
        switch self {
        case .queued, .preparing, .awaitingSignIn, .downloading, .stopping, .paused:
            return true
        case .completed, .failed, .cancelled:
            return false
        }
    }

    /// True when the item should be retained across an app restart so the player can resume it.
    public var isResumableAcrossRestart: Bool {
        isPending
    }
}

/// Live transfer telemetry for a download item.
public struct DownloadTelemetry: Codable, Sendable, Equatable {
    public var percent: Double?
    public var downloadedBytes: Int64?
    public var totalBytes: Int64?
    public var bytesPerSecond: Double?
    public var etaSeconds: TimeInterval?
    public var detail: String?
    public var statusLine: String?

    public init(
        percent: Double? = nil,
        downloadedBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        bytesPerSecond: Double? = nil,
        etaSeconds: TimeInterval? = nil,
        detail: String? = nil,
        statusLine: String? = nil
    ) {
        self.percent = percent
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.etaSeconds = etaSeconds
        self.detail = detail
        self.statusLine = statusLine
    }

    public var formattedSpeed: String? {
        guard let bps = bytesPerSecond, bps.isFinite, bps >= 1 else { return nil }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(bps.rounded()), countStyle: .file)
        return "\(formatted)/s"
    }

    public var formattedETA: String? {
        guard let eta = etaSeconds, eta.isFinite, eta > 0 else { return nil }
        return Self.formatDuration(eta)
    }

    public var formattedBytesProgress: String? {
        if let done = downloadedBytes, let total = totalBytes, total > 0 {
            let doneStr = ByteCountFormatter.string(fromByteCount: max(0, done), countStyle: .file)
            let totalStr = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(doneStr) / \(totalStr)"
        }
        if let done = downloadedBytes, done > 0 {
            return ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
        }
        return nil
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m \(secs)s"
        }
        return "\(secs)s"
    }
}

/// One game entry in the unified download queue across Steam, Epic, and GOG.
public struct DownloadQueueEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let storefront: DownloadStorefront
    public let appID: String
    public let title: String
    public var origin: DownloadOrigin
    public let vacNote: Bool
    public let isUpdate: Bool
    public var expectedBytes: Int64?
    public var status: DownloadItemStatus
    public var telemetry: DownloadTelemetry
    public var account: String?
    public var errorMessage: String?
    public var executablePath: String?
    public var updateChanged: Bool?
    public let enqueuedAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        storefront: DownloadStorefront,
        appID: String,
        title: String,
        origin: DownloadOrigin,
        vacNote: Bool = false,
        isUpdate: Bool = false,
        expectedBytes: Int64? = nil,
        status: DownloadItemStatus = .queued,
        telemetry: DownloadTelemetry = DownloadTelemetry(),
        account: String? = nil,
        errorMessage: String? = nil,
        executablePath: String? = nil,
        updateChanged: Bool? = nil,
        enqueuedAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.storefront = storefront
        self.appID = appID
        self.title = title
        self.origin = origin
        self.vacNote = vacNote
        self.isUpdate = isUpdate
        self.expectedBytes = expectedBytes
        self.status = status
        self.telemetry = telemetry
        self.account = account
        self.errorMessage = errorMessage
        self.executablePath = executablePath
        self.updateChanged = updateChanged
        self.enqueuedAt = enqueuedAt
        self.updatedAt = updatedAt
    }

    public var deduplicationKey: String {
        "\(storefront.rawValue):\(appID)"
    }

    public var steamAppID: Int? {
        storefront == .steam ? Int(appID) : nil
    }

    public var progressFraction: Double? {
        if let pct = telemetry.percent {
            return min(max(pct / 100.0, 0), 1)
        }
        if status == .completed {
            return 1.0
        }
        return nil
    }
}

/// Pre-install free-space evaluation against the GamePort root volume.
public struct DownloadDiskSpaceCheck: Sendable, Equatable {
    public static let defaultSafetyMarginBytes: Int64 = 2 * 1_073_741_824 // 2 GiB
    public static let defaultUnknownSizeWarningBytes: Int64 = 5 * 1_073_741_824 // 5 GiB

    public enum Severity: Sendable, Equatable {
        case ok
        case warning(String)
        case insufficient(String)

        public var requiresConfirmation: Bool {
            switch self {
            case .ok: return false
            case .warning, .insufficient: return true
            }
        }

        public var isInsufficient: Bool {
            if case .insufficient = self { return true }
            return false
        }

        public var message: String? {
            switch self {
            case .ok: return nil
            case .warning(let msg), .insufficient(let msg): return msg
            }
        }
    }

    public let severity: Severity
    public let freeBytes: Int64?
    public let requiredBytes: Int64?
    public let volumeName: String

    public init(severity: Severity, freeBytes: Int64?, requiredBytes: Int64?, volumeName: String) {
        self.severity = severity
        self.freeBytes = freeBytes
        self.requiredBytes = requiredBytes
        self.volumeName = volumeName
    }

    public static func evaluate(
        freeBytes: Int64?,
        requiredBytes: Int64?,
        volumeName: String,
        safetyMarginBytes: Int64 = defaultSafetyMarginBytes,
        unknownSizeWarningThresholdBytes: Int64 = defaultUnknownSizeWarningBytes
    ) -> DownloadDiskSpaceCheck {
        guard let free = freeBytes else {
            return DownloadDiskSpaceCheck(severity: .ok, freeBytes: nil, requiredBytes: requiredBytes, volumeName: volumeName)
        }
        let freeLabel = ByteCountFormatter.string(fromByteCount: max(0, free), countStyle: .file)

        if let required = requiredBytes, required > 0 {
            let needed = required + safetyMarginBytes
            if free < needed {
                let reqLabel = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                let marginLabel = ByteCountFormatter.string(fromByteCount: safetyMarginBytes, countStyle: .file)
                let msg = "Not enough free space on \(volumeName). Available: \(freeLabel); required: \(reqLabel) (plus \(marginLabel) headroom). Free up space or switch GamePort drives in Settings."
                return DownloadDiskSpaceCheck(severity: .insufficient(msg), freeBytes: free, requiredBytes: required, volumeName: volumeName)
            }
            return DownloadDiskSpaceCheck(severity: .ok, freeBytes: free, requiredBytes: required, volumeName: volumeName)
        }

        if free < safetyMarginBytes {
            let marginLabel = ByteCountFormatter.string(fromByteCount: safetyMarginBytes, countStyle: .file)
            let msg = "\(volumeName) has only \(freeLabel) free (below the \(marginLabel) safety margin). Free up space or switch GamePort drives in Settings before downloading."
            return DownloadDiskSpaceCheck(severity: .insufficient(msg), freeBytes: free, requiredBytes: nil, volumeName: volumeName)
        }

        if free < unknownSizeWarningThresholdBytes {
            let msg = "\(volumeName) is low on space (\(freeLabel) available). Large games may run out of space unless you free up space or switch GamePort drives."
            return DownloadDiskSpaceCheck(severity: .warning(msg), freeBytes: free, requiredBytes: nil, volumeName: volumeName)
        }

        return DownloadDiskSpaceCheck(severity: .ok, freeBytes: free, requiredBytes: nil, volumeName: volumeName)
    }
}

/// Parsed progress fields from `legendary` and `gogdl` stdout lines.
public struct ParsedDownloadProgress: Sendable, Equatable {
    public var percent: Double?
    public var downloadedBytes: Int64?
    public var totalBytes: Int64?
    public var bytesPerSecond: Double?
    public var etaSeconds: TimeInterval?
    public var detail: String?

    public init(
        percent: Double? = nil,
        downloadedBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        bytesPerSecond: Double? = nil,
        etaSeconds: TimeInterval? = nil,
        detail: String? = nil
    ) {
        self.percent = percent
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.etaSeconds = etaSeconds
        self.detail = detail
    }
}

/// Pure line parsers for Epic (`legendary`) and GOG (`gogdl`) progress output.
public enum DownloadProgressParser {
    /// Parses `legendary` lines such as:
    /// `[DLManager] INFO: = Progress: 45.2% (1234.5/2730.0 MiB), Running for 00:01:23, ETA: 00:01:40`
    /// `[DLManager] INFO:  - Download - 15.20 MiB/s (raw) / 14.80 MiB/s (decompressed)`
    public static func parseLegendaryLine(_ line: String) -> ParsedDownloadProgress? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var parsed = ParsedDownloadProgress()
        var foundAny = false

        if let pct = firstPercent(in: trimmed) {
            parsed.percent = pct
            foundAny = true
        }
        if let (done, total) = firstByteFraction(in: trimmed) {
            parsed.downloadedBytes = done
            parsed.totalBytes = total
            foundAny = true
        }
        if let speed = firstTransferRate(in: trimmed) {
            parsed.bytesPerSecond = speed
            foundAny = true
        }
        if let eta = firstETA(in: trimmed) {
            parsed.etaSeconds = eta
            foundAny = true
        }

        if foundAny {
            parsed.detail = trimmed
            return parsed
        }
        return nil
    }

    /// Parses `gogdl` lines such as:
    /// `Downloaded: 45.2% (1.23/2.73 GB) 12.5 MB/s ETA: 00:02:10`
    /// `Progress: 45.2% 1234.5/2730.0 MB`
    public static func parseGOGLine(_ line: String) -> ParsedDownloadProgress? {
        parseLegendaryLine(line)
    }

    public static func parseByteCount(value: Double, unit: String) -> Int64? {
        guard value.isFinite, value >= 0 else { return nil }
        let multiplier: Double
        switch unit.lowercased() {
        case "b": multiplier = 1
        case "kb": multiplier = 1_000
        case "kib": multiplier = 1_024
        case "mb": multiplier = 1_000_000
        case "mib": multiplier = 1_048_576
        case "gb": multiplier = 1_000_000_000
        case "gib": multiplier = 1_073_741_824
        case "tb": multiplier = 1_000_000_000_000
        case "tib": multiplier = 1_099_511_627_776
        default: return nil
        }
        return Int64((value * multiplier).rounded())
    }

    public static func parseDuration(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else {
            if parts.count == 2 {
                return parts[0] * 60 + parts[1]
            }
            return nil
        }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    private static func firstPercent(in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*%"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let value = Double(text[range]),
              value.isFinite else { return nil }
        return min(max(value, 0), 100)
    }

    private static func firstByteFraction(in text: String) -> (Int64, Int64)? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*/\s*(\d+(?:\.\d+)?)\s*(TiB|GiB|MiB|KiB|TB|GB|MB|KB|B)\b"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let doneRange = Range(match.range(at: 1), in: text),
              let totalRange = Range(match.range(at: 2), in: text),
              let unitRange = Range(match.range(at: 3), in: text),
              let doneVal = Double(text[doneRange]),
              let totalVal = Double(text[totalRange]) else { return nil }
        let unit = String(text[unitRange])
        guard let done = parseByteCount(value: doneVal, unit: unit),
              let total = parseByteCount(value: totalVal, unit: unit) else { return nil }
        return (done, total)
    }

    private static func firstTransferRate(in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*(TiB|GiB|MiB|KiB|TB|GB|MB|KB|B)/s\b"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let valRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let val = Double(text[valRange]) else { return nil }
        guard let bytes = parseByteCount(value: val, unit: String(text[unitRange])) else { return nil }
        return Double(bytes)
    }

    private static func firstETA(in text: String) -> TimeInterval? {
        guard let regex = try? NSRegularExpression(pattern: #"ETA:\s*(\d{1,2}:\d{2}:\d{2}|\d{1,2}:\d{2})"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let durRange = Range(match.range(at: 1), in: text) else { return nil }
        return parseDuration(String(text[durRange]))
    }
}

/// Computes smoothed transfer speed and ETA from sequential byte and/or percentage samples.
public struct DownloadTelemetryEstimator: Sendable {
    private var lastSampleDate: Date?
    private var lastBytes: Int64?
    private var lastPercent: Double?
    private var smoothedBytesPerSecond: Double?
    private var smoothedPercentPerSecond: Double?

    public init() {}

    public mutating func reset() {
        lastSampleDate = nil
        lastBytes = nil
        lastPercent = nil
        smoothedBytesPerSecond = nil
        smoothedPercentPerSecond = nil
    }

    /// Updates the estimator with a new observation and returns smoothed `(bytesPerSecond, etaSeconds)`.
    public mutating func sample(
        now: Date = Date(),
        downloadedBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        percent: Double? = nil,
        explicitBytesPerSecond: Double? = nil,
        explicitETA: TimeInterval? = nil
    ) -> (bytesPerSecond: Double?, etaSeconds: TimeInterval?) {
        let dt = lastSampleDate.map { now.timeIntervalSince($0) } ?? 0

        if let explicitBps = explicitBytesPerSecond, explicitBps.isFinite, explicitBps > 0 {
            smoothedBytesPerSecond = blend(previous: smoothedBytesPerSecond, current: explicitBps)
        } else if dt >= 0.25, let currentBytes = downloadedBytes, let prevBytes = lastBytes, currentBytes >= prevBytes {
            let delta = Double(currentBytes - prevBytes)
            let rate = delta / dt
            if rate > 0 {
                smoothedBytesPerSecond = blend(previous: smoothedBytesPerSecond, current: rate)
            }
        }

        if dt >= 0.25, let currentPct = percent, let prevPct = lastPercent, currentPct > prevPct {
            let pctRate = (currentPct - prevPct) / dt
            if pctRate > 0 {
                smoothedPercentPerSecond = blend(previous: smoothedPercentPerSecond, current: pctRate)
            }
        }

        if lastSampleDate == nil || dt >= 0.25 {
            lastSampleDate = now
            if let downloadedBytes { lastBytes = downloadedBytes }
            if let percent { lastPercent = percent }
        }

        let eta: TimeInterval?
        if let explicitETA, explicitETA.isFinite, explicitETA > 0 {
            eta = explicitETA
        } else if let bps = smoothedBytesPerSecond, bps > 0,
                  let done = downloadedBytes, let total = totalBytes, total > done {
            eta = Double(total - done) / bps
        } else if let pctRate = smoothedPercentPerSecond, pctRate > 0,
                  let currentPct = percent, currentPct < 100 {
            eta = (100.0 - currentPct) / pctRate
        } else {
            eta = nil
        }

        return (smoothedBytesPerSecond, eta)
    }

    private func blend(previous: Double?, current: Double) -> Double {
        guard let previous else { return current }
        return previous * 0.65 + current * 0.35
    }
}

/// Persists queued and paused downloads to JSON so players can resume them after restarting Arcane Portal.
public struct DownloadQueuePersistence: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = AppData.supportRoot.appendingPathComponent("download-queue.json")) {
        self.fileURL = fileURL
    }

    public func load() -> [DownloadQueueEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([DownloadQueueEntry].self, from: data) else {
            return []
        }
        return entries.compactMap { entry in
            guard entry.status.isResumableAcrossRestart else { return nil }
            var restored = entry
            if restored.status.isActive {
                restored.status = .paused
            }
            restored.telemetry.bytesPerSecond = nil
            restored.telemetry.etaSeconds = nil
            return restored
        }
    }

    public func save(_ entries: [DownloadQueueEntry]) {
        let resumable: [DownloadQueueEntry] = entries.compactMap { entry in
            guard entry.status.isResumableAcrossRestart else { return nil }
            var snapshot = entry
            if snapshot.status.isActive {
                snapshot.status = .paused
            }
            snapshot.telemetry.bytesPerSecond = nil
            snapshot.telemetry.etaSeconds = nil
            return snapshot
        }
        let fm = FileManager.default
        if resumable.isEmpty {
            try? fm.removeItem(at: fileURL)
            return
        }
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(resumable) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// Pure FIFO download queue state machine enforcing at most one active transfer at a time.
public struct DownloadQueueState: Sendable, Equatable {
    public enum EnqueueResult: Sendable, Equatable {
        case enqueued(UUID)
        case alreadyPresent(UUID)
    }

    public private(set) var entries: [DownloadQueueEntry]

    public init(entries: [DownloadQueueEntry] = []) {
        self.entries = entries
    }

    public var activeEntry: DownloadQueueEntry? {
        entries.first { $0.status.isActive }
    }

    public var hasActiveDownload: Bool {
        activeEntry != nil
    }

    public var queuedEntries: [DownloadQueueEntry] {
        entries.filter { $0.status == .queued }
    }

    public var pausedEntries: [DownloadQueueEntry] {
        entries.filter { $0.status == .paused }
    }

    public var completedEntries: [DownloadQueueEntry] {
        entries.filter { $0.status == .completed }
    }

    public var failedEntries: [DownloadQueueEntry] {
        entries.filter { $0.status == .failed }
    }

    public func entry(id: UUID) -> DownloadQueueEntry? {
        entries.first { $0.id == id }
    }

    public func pendingEntry(storefront: DownloadStorefront, appID: String) -> DownloadQueueEntry? {
        let key = "\(storefront.rawValue):\(appID)"
        return entries.first { $0.deduplicationKey == key && $0.status.isPending }
    }

    /// Appends a new download in FIFO order, deduplicating if the same storefront game is already pending.
    @discardableResult
    public mutating func enqueue(_ entry: DownloadQueueEntry) -> EnqueueResult {
        if let existing = pendingEntry(storefront: entry.storefront, appID: entry.appID) {
            return .alreadyPresent(existing.id)
        }
        var queued = entry
        queued.status = .queued
        entries.append(queued)
        return .enqueued(queued.id)
    }

    /// Returns the next FIFO `.queued` item ID when no download is currently active.
    public func nextRunnableID() -> UUID? {
        guard !hasActiveDownload else { return nil }
        return entries.first(where: { $0.status == .queued })?.id
    }

    @discardableResult
    public mutating func markPreparing(_ id: UUID, statusLine: String? = nil, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[idx].status = .preparing
        entries[idx].errorMessage = nil
        if let statusLine { entries[idx].telemetry.statusLine = statusLine }
        entries[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func markAwaitingSignIn(_ id: UUID, statusLine: String? = nil, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[idx].status = .awaitingSignIn
        if let statusLine { entries[idx].telemetry.statusLine = statusLine }
        entries[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func markDownloading(_ id: UUID, telemetry: DownloadTelemetry, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[idx].status = .downloading
        entries[idx].telemetry = telemetry
        entries[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func updateEntry(_ id: UUID, now: Date = Date(), mutate: (inout DownloadQueueEntry) -> Void) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        mutate(&entries[idx])
        entries[idx].updatedAt = now
        return true
    }

    /// Marks an active item as stopping while awaiting confirmed termination of its owned worker.
    /// Keeps `isActive == true` so the queue will not pump another download until exit is confirmed.
    @discardableResult
    public mutating func markStopping(_ id: UUID, statusLine: String? = nil, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        switch entries[idx].status {
        case .preparing, .awaitingSignIn, .downloading:
            break
        case .stopping:
            if let statusLine { entries[idx].telemetry.statusLine = statusLine }
            entries[idx].updatedAt = now
            return true
        case .queued, .paused, .completed, .failed, .cancelled:
            return false
        }
        entries[idx].status = .stopping
        entries[idx].telemetry.bytesPerSecond = nil
        entries[idx].telemetry.etaSeconds = nil
        entries[idx].telemetry.statusLine = statusLine ?? "Stopping…"
        entries[idx].updatedAt = now
        return true
    }

    /// Moves a `.stopping` item directly back to `.queued` after its previous worker has confirmed exit
    /// (used when the player requests a same-entry resume while the worker is stopping).
    @discardableResult
    public mutating func markQueuedFromStopping(_ id: UUID, statusLine: String? = "Queued to resume", now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        guard entries[idx].status == .stopping else { return false }
        entries[idx].status = .queued
        entries[idx].errorMessage = nil
        entries[idx].telemetry.bytesPerSecond = nil
        entries[idx].telemetry.etaSeconds = nil
        entries[idx].telemetry.statusLine = statusLine
        entries[idx].updatedAt = now
        return true
    }

    /// Marks an active, stopping, or queued item as paused while preserving downloaded progress.
    @discardableResult
    public mutating func markPaused(_ id: UUID, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        guard entries[idx].status.isActive || entries[idx].status == .queued else { return false }
        entries[idx].status = .paused
        entries[idx].telemetry.bytesPerSecond = nil
        entries[idx].telemetry.etaSeconds = nil
        entries[idx].telemetry.statusLine = "Paused"
        entries[idx].updatedAt = now
        return true
    }

    /// Moves a paused item back into `.queued` so the queue pump can start it when the slot is free.
    @discardableResult
    public mutating func resume(_ id: UUID, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        guard entries[idx].status == .paused else { return false }
        entries[idx].status = .queued
        entries[idx].errorMessage = nil
        entries[idx].telemetry.statusLine = "Queued to resume"
        entries[idx].updatedAt = now
        return true
    }

    /// Re-queues a failed or cancelled item for retry.
    @discardableResult
    public mutating func retry(_ id: UUID, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        guard entries[idx].status == .failed || entries[idx].status == .cancelled else { return false }
        entries[idx].status = .queued
        entries[idx].errorMessage = nil
        entries[idx].telemetry.bytesPerSecond = nil
        entries[idx].telemetry.etaSeconds = nil
        entries[idx].telemetry.statusLine = "Queued"
        entries[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func markCompleted(_ id: UUID, executablePath: String? = nil, updateChanged: Bool? = nil, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[idx].status = .completed
        entries[idx].telemetry.percent = 100
        entries[idx].telemetry.bytesPerSecond = nil
        entries[idx].telemetry.etaSeconds = nil
        entries[idx].executablePath = executablePath
        if let updateChanged { entries[idx].updateChanged = updateChanged }
        entries[idx].updatedAt = now
        return true
    }

    @discardableResult
    public mutating func markFailed(_ id: UUID, message: String, now: Date = Date()) -> Bool {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[idx].status = .failed
        entries[idx].errorMessage = message
        entries[idx].telemetry.bytesPerSecond = nil
        entries[idx].telemetry.etaSeconds = nil
        entries[idx].updatedAt = now
        return true
    }

    /// Removes an entry from the queue (used for cancel or explicit removal).
    @discardableResult
    public mutating func remove(_ id: UUID) -> DownloadQueueEntry? {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: idx)
    }

    /// Removes completed, failed, and cancelled items while keeping active, queued, and paused entries.
    public mutating func clearFinished() {
        entries.removeAll { !$0.status.isPending }
    }
}
