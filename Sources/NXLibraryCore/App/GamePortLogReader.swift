import Foundation

/// Source tabs shown in the per-game Windows/GamePort log viewer.
public enum GamePortLogSourceKind: String, CaseIterable, Identifiable, Sendable, Hashable {
    case latest
    case bridge
    case steam
    case status

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .latest: return "Latest"
        case .bridge: return "Bridge"
        case .steam: return "Steam"
        case .status: return "Status"
        }
    }
}

/// Explicit per-file and aggregate caps for log discovery, reading, and in-memory retention.
public struct GamePortLogBudget: Equatable, Sendable {
    public let maxFiles: Int
    public let maxBytesPerFile: Int
    public let maxTotalBytes: Int
    public let maxLinesPerFile: Int
    public let maxTotalLines: Int

    public static let `default` = GamePortLogBudget()

    public init(
        maxFiles: Int = GamePortLogReader.defaultMaxFiles,
        maxBytesPerFile: Int = GamePortLogReader.defaultMaxBytes,
        maxTotalBytes: Int = GamePortLogReader.defaultMaxTotalBytes,
        maxLinesPerFile: Int = GamePortLogReader.defaultMaxLines,
        maxTotalLines: Int = GamePortLogReader.defaultMaxTotalLines
    ) {
        self.maxFiles = max(1, maxFiles)
        self.maxBytesPerFile = max(1, maxBytesPerFile)
        self.maxTotalBytes = max(1, maxTotalBytes)
        self.maxLinesPerFile = max(1, maxLinesPerFile)
        self.maxTotalLines = max(1, maxTotalLines)
    }
}

/// POSIX file identity used to detect log rotation by file replacement.
public struct GamePortLogFileIdentity: Equatable, Hashable, Sendable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// Metadata for one discovered GamePort or Windows Steam log file on disk.
public struct GamePortLogFile: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let kind: GamePortLogSourceKind
    public let sizeBytes: UInt64
    public let modifiedAt: Date
    public let identity: GamePortLogFileIdentity?

    public init(
        url: URL,
        name: String? = nil,
        kind: GamePortLogSourceKind,
        sizeBytes: UInt64,
        modifiedAt: Date,
        identity: GamePortLogFileIdentity? = nil
    ) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = name ?? standardized.lastPathComponent
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.identity = identity
    }
}

/// Metadata-only inventory of discovered log files for a profile, capped by `GamePortLogBudget.maxFiles`.
public struct GamePortLogInventory: Equatable, Sendable {
    public let profileLogsDirectory: URL
    public let steamLogsDirectory: URL?
    public let files: [GamePortLogFile]
    public let totalDiscoveredCount: Int

    public var omittedFileCount: Int {
        max(0, totalDiscoveredCount - files.count)
    }

    public init(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        files: [GamePortLogFile],
        totalDiscoveredCount: Int
    ) {
        self.profileLogsDirectory = profileLogsDirectory
        self.steamLogsDirectory = steamLogsDirectory
        self.files = files
        self.totalDiscoveredCount = max(files.count, totalDiscoveredCount)
    }

    public func files(for kind: GamePortLogSourceKind) -> [GamePortLogFile] {
        switch kind {
        case .latest:
            return latestFile().map { [$0] } ?? []
        case .bridge, .steam:
            return files.filter { $0.kind == kind }
        case .status:
            return []
        }
    }

    public func latestFile() -> GamePortLogFile? {
        files.first
    }

    public func defaultFile(for kind: GamePortLogSourceKind) -> GamePortLogFile? {
        files(for: kind).first
    }
}

/// Bounded tail read from one log file on disk, including incremental read cursor and rotation state.
public struct GamePortLogTail: Equatable, Sendable {
    public let fileID: String
    public let lines: [String]
    public let completedLines: [String]
    public let trailingPartialLine: String
    /// Bytes read from disk during this read or incremental refresh (0 on an idle poll).
    public let bytesRead: Int
    /// Total file size in bytes on disk at the time of inspection.
    public let totalBytes: UInt64
    /// File byte offset consumed so far for incremental tailing.
    public let readOffset: UInt64
    /// POSIX device/inode identity of the file last read.
    public let fileIdentity: GamePortLogFileIdentity?
    /// True if content was capped by the byte or line retention limit.
    public let wasTruncated: Bool
    /// True if this read detected file replacement or in-place truncation and reloaded from the new tail.
    public let wasRotated: Bool
    /// True if file content changed (or was loaded fresh) during this operation; false on a no-op poll.
    public let didChange: Bool

    public static let empty = GamePortLogTail(
        fileID: "",
        completedLines: [],
        trailingPartialLine: "",
        bytesRead: 0,
        totalBytes: 0,
        readOffset: 0,
        fileIdentity: nil,
        wasTruncated: false,
        wasRotated: false,
        didChange: false
    )

    public init(
        fileID: String = "",
        completedLines: [String],
        trailingPartialLine: String = "",
        bytesRead: Int,
        totalBytes: UInt64,
        readOffset: UInt64,
        fileIdentity: GamePortLogFileIdentity? = nil,
        wasTruncated: Bool,
        wasRotated: Bool = false,
        didChange: Bool = true
    ) {
        self.fileID = fileID
        self.completedLines = completedLines
        self.trailingPartialLine = trailingPartialLine
        self.lines = trailingPartialLine.isEmpty ? completedLines : completedLines + [trailingPartialLine]
        self.bytesRead = bytesRead
        self.totalBytes = totalBytes
        self.readOffset = readOffset
        self.fileIdentity = fileIdentity
        self.wasTruncated = wasTruncated
        self.wasRotated = wasRotated
        self.didChange = didChange
    }
}

/// Immutable snapshot of discovered log files and bounded tail(s) for one GamePort profile.
public struct GamePortLogSnapshot: Equatable, Sendable {
    public let profileLogsDirectory: URL
    public let steamLogsDirectory: URL?
    public let files: [GamePortLogFile]
    public let totalDiscoveredFileCount: Int
    public let selectedFileID: String?
    public let tailsByFileID: [String: GamePortLogTail]
    /// Aggregate bytes read from disk during this snapshot call.
    public let totalBytesRead: Int
    /// Aggregate lines retained across all loaded tails in this snapshot.
    public let totalLinesRead: Int
    public let budget: GamePortLogBudget
    public let wasBudgetCapped: Bool

    public var omittedFileCount: Int {
        max(0, totalDiscoveredFileCount - files.count)
    }

    public init(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        files: [GamePortLogFile],
        totalDiscoveredFileCount: Int? = nil,
        selectedFileID: String? = nil,
        tailsByFileID: [String: GamePortLogTail],
        totalBytesRead: Int? = nil,
        totalLinesRead: Int? = nil,
        budget: GamePortLogBudget = .default,
        wasBudgetCapped: Bool = false
    ) {
        self.profileLogsDirectory = profileLogsDirectory
        self.steamLogsDirectory = steamLogsDirectory
        self.files = files
        self.totalDiscoveredFileCount = max(files.count, totalDiscoveredFileCount ?? files.count)
        self.selectedFileID = selectedFileID
        self.tailsByFileID = tailsByFileID
        self.totalBytesRead = totalBytesRead ?? tailsByFileID.values.reduce(0) { $0 + $1.bytesRead }
        self.totalLinesRead = totalLinesRead ?? tailsByFileID.values.reduce(0) { $0 + $1.lines.count }
        self.budget = budget
        self.wasBudgetCapped = wasBudgetCapped
    }

    public func files(for kind: GamePortLogSourceKind) -> [GamePortLogFile] {
        switch kind {
        case .latest:
            return latestFile().map { [$0] } ?? []
        case .bridge, .steam:
            return files.filter { $0.kind == kind }
        case .status:
            return []
        }
    }

    public func latestFile() -> GamePortLogFile? {
        files.first
    }

    public func selectedFile(for kind: GamePortLogSourceKind) -> GamePortLogFile? {
        let candidates = files(for: kind)
        if let selectedFileID, let match = candidates.first(where: { $0.id == selectedFileID }) {
            return match
        }
        return candidates.first
    }

    public func tail(for file: GamePortLogFile) -> GamePortLogTail {
        tailsByFileID[file.id] ?? .empty
    }

    public func selectedTail(for kind: GamePortLogSourceKind) -> GamePortLogTail? {
        guard let file = selectedFile(for: kind) else { return nil }
        return tailsByFileID[file.id]
    }

    /// Returns lines for the selected file of a disk-backed source tab.
    public func lines(for kind: GamePortLogSourceKind) -> [String] {
        guard let file = selectedFile(for: kind) else { return [] }
        return tail(for: file).lines
    }

    /// True if the selected file for `kind` was capped by the byte or line limit.
    public func wasTruncated(for kind: GamePortLogSourceKind) -> Bool {
        guard let file = selectedFile(for: kind) else { return false }
        return tail(for: file).wasTruncated
    }
}

/// Discovers and reads bounded tails of per-profile Wine, Bridge, and Windows Steam log files off `@MainActor`.
public enum GamePortLogReader {
    public static let defaultMaxFiles = 16
    public static let defaultMaxBytes = 256 * 1024
    public static let defaultMaxTotalBytes = 512 * 1024
    public static let defaultMaxLines = 2_000
    public static let defaultMaxTotalLines = 4_000
    public static let allowedExtensions: Set<String> = ["log", "txt"]

    private static let knownProfileFiles = ["bridge-game.log"]
    private static let knownSteamFiles = ["cef_log.txt", "bootstrap_log.txt"]

    /// Discovers known and optional `.log`/`.txt` files in the profile and Steam log folders without reading file contents.
    /// Caps retained metadata to `budget.maxFiles` and records how many total files were discovered.
    public static func discoverInventory(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        budget: GamePortLogBudget = .default,
        fileManager: FileManager = .default
    ) -> GamePortLogInventory {
        var discovered: [GamePortLogFile] = []
        var seenPaths: Set<String> = []

        func collect(from directory: URL, knownNames: [String], kind: GamePortLogSourceKind) {
            var candidates: [URL] = knownNames.map { directory.appendingPathComponent($0) }
            if let entries = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                for entry in entries {
                    if allowedExtensions.contains(entry.pathExtension.lowercased()) {
                        candidates.append(entry)
                    }
                }
            }

            for candidate in candidates {
                let standardized = candidate.standardizedFileURL
                guard seenPaths.insert(standardized.path).inserted else { continue }
                guard let values = try? standardized.resourceValues(
                    forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
                ), values.isRegularFile == true else {
                    continue
                }
                let size = UInt64(max(0, values.fileSize ?? 0))
                let modified = values.contentModificationDate ?? .distantPast
                let identity = fileIdentity(at: standardized, fileManager: fileManager)
                discovered.append(
                    GamePortLogFile(
                        url: standardized,
                        kind: kind,
                        sizeBytes: size,
                        modifiedAt: modified,
                        identity: identity
                    )
                )
            }
        }

        collect(from: profileLogsDirectory, knownNames: knownProfileFiles, kind: .bridge)
        if let steamLogsDirectory {
            collect(from: steamLogsDirectory, knownNames: knownSteamFiles, kind: .steam)
        }

        let sorted = discovered.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            let lhsPriority = priorityRank(for: lhs.name)
            let rhsPriority = priorityRank(for: rhs.name)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let capped = sorted.count > budget.maxFiles ? Array(sorted.prefix(budget.maxFiles)) : sorted
        return GamePortLogInventory(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            files: capped,
            totalDiscoveredCount: sorted.count
        )
    }

    /// Convenience wrapper returning capped discovered files sorted by recency and priority.
    public static func discoverFiles(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        maxFiles: Int = defaultMaxFiles,
        fileManager: FileManager = .default
    ) -> [GamePortLogFile] {
        discoverInventory(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            budget: GamePortLogBudget(maxFiles: maxFiles),
            fileManager: fileManager
        ).files
    }

    /// Reads at most `maxBytes` from the end of `url` and keeps at most `maxLines` trailing lines.
    public static func readTail(
        of url: URL,
        maxBytes: Int = defaultMaxBytes,
        maxLines: Int = defaultMaxLines,
        fileManager: FileManager = .default
    ) -> GamePortLogTail {
        readTailInternal(
            of: url,
            maxBytes: maxBytes,
            maxLines: maxLines,
            wasRotated: false,
            didChange: true,
            fileManager: fileManager
        )
    }

    /// Incrementally updates a single file's tail from `previous`:
    /// - Reads 0 bytes when the file identity and size are unchanged.
    /// - Detects file replacement (inode/device change) and in-place truncation, reloading a fresh bounded tail.
    /// - Reads only newly appended bytes when growth fits within `maxBytes`, enforcing byte and line caps.
    public static func readIncremental(
        of url: URL,
        previous: GamePortLogTail?,
        maxBytes: Int = defaultMaxBytes,
        maxLines: Int = defaultMaxLines,
        fileManager: FileManager = .default
    ) -> GamePortLogTail {
        let clampedMaxBytes = max(1, maxBytes)
        let clampedMaxLines = max(1, maxLines)
        let standardized = url.standardizedFileURL

        guard let previous, previous.fileID == standardized.path else {
            return readTailInternal(
                of: standardized,
                maxBytes: clampedMaxBytes,
                maxLines: clampedMaxLines,
                wasRotated: false,
                didChange: true,
                fileManager: fileManager
            )
        }

        guard let handle = try? FileHandle(forReadingFrom: standardized) else {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: 0,
                readOffset: 0,
                fileIdentity: nil,
                wasTruncated: false,
                wasRotated: false,
                didChange: !previous.lines.isEmpty || previous.totalBytes > 0
            )
        }
        defer { try? handle.close() }

        let currentIdentity = fileIdentity(at: standardized, fileManager: fileManager)
        guard let currentSize = try? handle.seekToEnd() else {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: 0,
                readOffset: 0,
                fileIdentity: currentIdentity,
                wasTruncated: false,
                wasRotated: false,
                didChange: !previous.lines.isEmpty || previous.totalBytes > 0
            )
        }

        let identityChanged = previous.fileIdentity != nil
            && currentIdentity != nil
            && previous.fileIdentity != currentIdentity
        let truncatedInPlace = currentSize < previous.readOffset

        if identityChanged || truncatedInPlace {
            try? handle.close()
            return readTailInternal(
                of: standardized,
                maxBytes: clampedMaxBytes,
                maxLines: clampedMaxLines,
                wasRotated: true,
                didChange: true,
                fileManager: fileManager
            )
        }

        if currentSize == previous.readOffset {
            return GamePortLogTail(
                fileID: previous.fileID,
                completedLines: previous.completedLines,
                trailingPartialLine: previous.trailingPartialLine,
                bytesRead: 0,
                totalBytes: currentSize,
                readOffset: previous.readOffset,
                fileIdentity: currentIdentity ?? previous.fileIdentity,
                wasTruncated: previous.wasTruncated,
                wasRotated: false,
                didChange: false
            )
        }

        let delta = currentSize - previous.readOffset
        if delta > UInt64(clampedMaxBytes) {
            try? handle.close()
            return readTailInternal(
                of: standardized,
                maxBytes: clampedMaxBytes,
                maxLines: clampedMaxLines,
                wasRotated: false,
                didChange: true,
                fileManager: fileManager
            )
        }

        do {
            try handle.seek(toOffset: previous.readOffset)
            let data = try handle.read(upToCount: Int(delta)) ?? Data()
            let nextOffset = previous.readOffset + UInt64(data.count)
            let normalized = normalizeLineEndings(String(decoding: data, as: UTF8.self))
            let combined = previous.trailingPartialLine + normalized
            let (newCompleted, newTrailing) = splitCompletedAndTrailing(combined)
            let mergedCompleted = previous.completedLines + newCompleted
            let (cappedCompleted, cappedTrailing, capped) = enforceRetentionCaps(
                completedLines: mergedCompleted,
                trailingPartialLine: newTrailing,
                maxBytes: clampedMaxBytes,
                maxLines: clampedMaxLines
            )

            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: cappedCompleted,
                trailingPartialLine: cappedTrailing,
                bytesRead: data.count,
                totalBytes: currentSize,
                readOffset: nextOffset,
                fileIdentity: currentIdentity ?? previous.fileIdentity,
                wasTruncated: previous.wasTruncated || capped,
                wasRotated: false,
                didChange: true
            )
        } catch {
            try? handle.close()
            return readTailInternal(
                of: standardized,
                maxBytes: clampedMaxBytes,
                maxLines: clampedMaxLines,
                wasRotated: false,
                didChange: true,
                fileManager: fileManager
            )
        }
    }

    /// Discovers bounded file metadata and reads ONLY the single selected file (incrementally when `previousTail` matches).
    public static func loadSelectedSnapshot(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        source: GamePortLogSourceKind = .latest,
        selectedFileID: String? = nil,
        previousTail: GamePortLogTail? = nil,
        budget: GamePortLogBudget = .default,
        fileManager: FileManager = .default
    ) -> GamePortLogSnapshot {
        let inventory = discoverInventory(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            budget: budget,
            fileManager: fileManager
        )

        let candidates = inventory.files(for: source)
        let chosen: GamePortLogFile?
        if let selectedFileID, let match = candidates.first(where: { $0.id == selectedFileID }) {
            chosen = match
        } else {
            chosen = candidates.first
        }

        var tails: [String: GamePortLogTail] = [:]
        var totalBytesRead = 0
        var totalLinesRead = 0
        var wasBudgetCapped = inventory.omittedFileCount > 0

        if let chosen {
            let maxBytes = min(budget.maxBytesPerFile, budget.maxTotalBytes)
            let maxLines = min(budget.maxLinesPerFile, budget.maxTotalLines)
            let matchingPrevious = previousTail?.fileID == chosen.id ? previousTail : nil
            let tail = readIncremental(
                of: chosen.url,
                previous: matchingPrevious,
                maxBytes: maxBytes,
                maxLines: maxLines,
                fileManager: fileManager
            )
            tails[chosen.id] = tail
            totalBytesRead = tail.bytesRead
            totalLinesRead = tail.lines.count
            if tail.wasTruncated {
                wasBudgetCapped = true
            }
        }

        return GamePortLogSnapshot(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            files: inventory.files,
            totalDiscoveredFileCount: inventory.totalDiscoveredCount,
            selectedFileID: chosen?.id,
            tailsByFileID: tails,
            totalBytesRead: totalBytesRead,
            totalLinesRead: totalLinesRead,
            budget: budget,
            wasBudgetCapped: wasBudgetCapped
        )
    }

    /// Discovers files and reads bounded tails while strictly enforcing aggregate file, byte, and line budgets.
    public static func loadSnapshot(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        budget: GamePortLogBudget = .default,
        fileManager: FileManager = .default
    ) -> GamePortLogSnapshot {
        let inventory = discoverInventory(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            budget: budget,
            fileManager: fileManager
        )

        var tails: [String: GamePortLogTail] = [:]
        tails.reserveCapacity(inventory.files.count)
        var remainingBytes = budget.maxTotalBytes
        var remainingLines = budget.maxTotalLines
        var totalBytesRead = 0
        var totalLinesRead = 0
        var wasBudgetCapped = inventory.omittedFileCount > 0

        for file in inventory.files {
            guard remainingBytes > 0, remainingLines > 0 else {
                wasBudgetCapped = true
                break
            }
            let fileByteBudget = min(budget.maxBytesPerFile, remainingBytes)
            let fileLineBudget = min(budget.maxLinesPerFile, remainingLines)
            let tail = readTailInternal(
                of: file.url,
                maxBytes: fileByteBudget,
                maxLines: fileLineBudget,
                wasRotated: false,
                didChange: true,
                fileManager: fileManager
            )
            tails[file.id] = tail
            totalBytesRead += tail.bytesRead
            totalLinesRead += tail.lines.count
            remainingBytes = max(0, remainingBytes - tail.bytesRead)
            remainingLines = max(0, remainingLines - tail.lines.count)
            if tail.wasTruncated {
                wasBudgetCapped = true
            }
        }

        return GamePortLogSnapshot(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            files: inventory.files,
            totalDiscoveredFileCount: inventory.totalDiscoveredCount,
            selectedFileID: inventory.latestFile()?.id,
            tailsByFileID: tails,
            totalBytesRead: totalBytesRead,
            totalLinesRead: totalLinesRead,
            budget: budget,
            wasBudgetCapped: wasBudgetCapped
        )
    }

    /// Formats log lines for clipboard copy, always scrubbing home paths and secret-like values.
    public static func scrubbedCopyText(lines: [String], home: String = NSHomeDirectory()) -> String {
        let joined = lines.joined(separator: "\n")
        guard !joined.isEmpty else { return "" }
        return DiagnosticsReport.scrub(joined, home: home)
    }

    // MARK: - Internal helpers

    private static func readTailInternal(
        of url: URL,
        maxBytes: Int,
        maxLines: Int,
        wasRotated: Bool,
        didChange: Bool,
        fileManager: FileManager
    ) -> GamePortLogTail {
        let clampedMaxBytes = max(1, maxBytes)
        let clampedMaxLines = max(1, maxLines)
        let standardized = url.standardizedFileURL

        guard let handle = try? FileHandle(forReadingFrom: standardized) else {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: 0,
                readOffset: 0,
                fileIdentity: nil,
                wasTruncated: false,
                wasRotated: wasRotated,
                didChange: didChange
            )
        }
        defer { try? handle.close() }

        let identity = fileIdentity(at: standardized, fileManager: fileManager)
        guard let totalBytes = try? handle.seekToEnd() else {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: 0,
                readOffset: 0,
                fileIdentity: identity,
                wasTruncated: false,
                wasRotated: wasRotated,
                didChange: didChange
            )
        }
        guard totalBytes > 0 else {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: 0,
                readOffset: 0,
                fileIdentity: identity,
                wasTruncated: false,
                wasRotated: wasRotated,
                didChange: didChange
            )
        }

        let offset: UInt64 = totalBytes > UInt64(clampedMaxBytes)
            ? totalBytes - UInt64(clampedMaxBytes)
            : 0
        do {
            try handle.seek(toOffset: offset)
        } catch {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: totalBytes,
                readOffset: 0,
                fileIdentity: identity,
                wasTruncated: false,
                wasRotated: wasRotated,
                didChange: didChange
            )
        }

        let data: Data
        do {
            data = try handle.read(upToCount: clampedMaxBytes) ?? Data()
        } catch {
            return GamePortLogTail(
                fileID: standardized.path,
                completedLines: [],
                trailingPartialLine: "",
                bytesRead: 0,
                totalBytes: totalBytes,
                readOffset: 0,
                fileIdentity: identity,
                wasTruncated: false,
                wasRotated: wasRotated,
                didChange: didChange
            )
        }

        var text = normalizeLineEndings(String(decoding: data, as: UTF8.self))
        var truncated = offset > 0

        // When seeking past the start of the file, drop the leading partial line.
        if offset > 0 {
            if let newlineIndex = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newlineIndex)...])
            }
        }

        let (completed, trailing) = splitCompletedAndTrailing(text)
        let (cappedCompleted, cappedTrailing, capped) = enforceRetentionCaps(
            completedLines: completed,
            trailingPartialLine: trailing,
            maxBytes: clampedMaxBytes,
            maxLines: clampedMaxLines
        )
        if capped {
            truncated = true
        }

        return GamePortLogTail(
            fileID: standardized.path,
            completedLines: cappedCompleted,
            trailingPartialLine: cappedTrailing,
            bytesRead: data.count,
            totalBytes: totalBytes,
            readOffset: offset + UInt64(data.count),
            fileIdentity: identity,
            wasTruncated: truncated,
            wasRotated: wasRotated,
            didChange: didChange
        )
    }

    private static func fileIdentity(at url: URL, fileManager: FileManager) -> GamePortLogFileIdentity? {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value else {
            return nil
        }
        let device = (attrs[.systemNumber] as? NSNumber)?.uint64Value ?? 0
        return GamePortLogFileIdentity(device: device, inode: inode)
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func splitCompletedAndTrailing(_ text: String) -> ([String], String) {
        guard !text.isEmpty else { return ([], "") }
        if text.hasSuffix("\n") {
            let trimmed = String(text.dropLast())
            if trimmed.isEmpty {
                return ([""], "")
            }
            return (trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), "")
        }
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last else { return ([], "") }
        return (Array(parts.dropLast()), last)
    }

    private static func enforceRetentionCaps(
        completedLines: [String],
        trailingPartialLine: String,
        maxBytes: Int,
        maxLines: Int
    ) -> ([String], String, Bool) {
        var completed = completedLines
        var trailing = trailingPartialLine
        var truncated = false

        let hasTrailing = !trailing.isEmpty
        let allowedCompleted = hasTrailing ? max(0, maxLines - 1) : maxLines
        if completed.count > allowedCompleted {
            completed = allowedCompleted == 0 ? [] : Array(completed.suffix(allowedCompleted))
            truncated = true
        }

        var retainedBytes = trailing.utf8.count
        if retainedBytes > maxBytes {
            // Single unbroken trailing line longer than maxBytes: keep its UTF-8 suffix.
            let utf8 = Array(trailing.utf8.suffix(maxBytes))
            trailing = String(decoding: utf8, as: UTF8.self)
            completed = []
            return (completed, trailing, true)
        }

        if !completed.isEmpty {
            var keepFrom = completed.count
            for idx in stride(from: completed.count - 1, through: 0, by: -1) {
                let lineCost = completed[idx].utf8.count + 1
                if retainedBytes + lineCost <= maxBytes {
                    retainedBytes += lineCost
                    keepFrom = idx
                } else {
                    truncated = true
                    break
                }
            }
            if keepFrom > 0 {
                completed = Array(completed[keepFrom...])
                truncated = true
            }
        }

        return (completed, trailing, truncated)
    }

    private static func priorityRank(for filename: String) -> Int {
        switch filename.lowercased() {
        case "bridge-game.log": return 0
        case "cef_log.txt": return 1
        case "bootstrap_log.txt": return 2
        default: return 10
        }
    }
}
