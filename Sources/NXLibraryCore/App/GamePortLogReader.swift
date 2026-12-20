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

/// Metadata for one discovered GamePort or Windows Steam log file on disk.
public struct GamePortLogFile: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let kind: GamePortLogSourceKind
    public let sizeBytes: UInt64
    public let modifiedAt: Date

    public init(
        url: URL,
        name: String? = nil,
        kind: GamePortLogSourceKind,
        sizeBytes: UInt64,
        modifiedAt: Date
    ) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = name ?? standardized.lastPathComponent
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }
}

/// Bounded tail read from one log file on disk.
public struct GamePortLogTail: Equatable, Sendable {
    public let lines: [String]
    public let bytesRead: Int
    public let totalBytes: UInt64
    public let wasTruncated: Bool

    public static let empty = GamePortLogTail(lines: [], bytesRead: 0, totalBytes: 0, wasTruncated: false)

    public init(lines: [String], bytesRead: Int, totalBytes: UInt64, wasTruncated: Bool) {
        self.lines = lines
        self.bytesRead = bytesRead
        self.totalBytes = totalBytes
        self.wasTruncated = wasTruncated
    }
}

/// Immutable snapshot of discovered log files and their bounded tails for one GamePort profile.
public struct GamePortLogSnapshot: Equatable, Sendable {
    public let profileLogsDirectory: URL
    public let steamLogsDirectory: URL?
    public let files: [GamePortLogFile]
    public let tailsByFileID: [String: GamePortLogTail]

    public init(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        files: [GamePortLogFile],
        tailsByFileID: [String: GamePortLogTail]
    ) {
        self.profileLogsDirectory = profileLogsDirectory
        self.steamLogsDirectory = steamLogsDirectory
        self.files = files
        self.tailsByFileID = tailsByFileID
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

    public func tail(for file: GamePortLogFile) -> GamePortLogTail {
        tailsByFileID[file.id] ?? .empty
    }

    /// Returns flattened lines for a disk-backed source tab (adding a file header when multiple files are shown).
    public func lines(for kind: GamePortLogSourceKind) -> [String] {
        let selected = files(for: kind)
        guard !selected.isEmpty else { return [] }
        if selected.count == 1, let only = selected.first {
            return tail(for: only).lines
        }
        var combined: [String] = []
        for file in selected {
            let fileLines = tail(for: file).lines
            guard !fileLines.isEmpty else { continue }
            if !combined.isEmpty { combined.append("") }
            combined.append("--- \(file.name) ---")
            combined.append(contentsOf: fileLines)
        }
        return combined
    }

    /// True if any file shown for `kind` was capped by the byte or line limit.
    public func wasTruncated(for kind: GamePortLogSourceKind) -> Bool {
        files(for: kind).contains { tail(for: $0).wasTruncated }
    }
}

/// Discovers and reads bounded tails of per-profile Wine, Bridge, and Windows Steam log files off `@MainActor`.
public enum GamePortLogReader {
    public static let defaultMaxBytes = 256 * 1024
    public static let defaultMaxLines = 2_000
    public static let allowedExtensions: Set<String> = ["log", "txt"]

    private static let knownProfileFiles = ["bridge-game.log"]
    private static let knownSteamFiles = ["cef_log.txt", "bootstrap_log.txt"]

    /// Discovers known and optional `.log`/`.txt` files in the profile and Steam log folders.
    /// Missing directories or unreadable files are skipped gracefully.
    public static func discoverFiles(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        fileManager: FileManager = .default
    ) -> [GamePortLogFile] {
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
                discovered.append(
                    GamePortLogFile(
                        url: standardized,
                        kind: kind,
                        sizeBytes: size,
                        modifiedAt: modified
                    )
                )
            }
        }

        collect(from: profileLogsDirectory, knownNames: knownProfileFiles, kind: .bridge)
        if let steamLogsDirectory {
            collect(from: steamLogsDirectory, knownNames: knownSteamFiles, kind: .steam)
        }

        return discovered.sorted { lhs, rhs in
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
    }

    /// Reads at most `maxBytes` from the end of `url` and keeps at most `maxLines` trailing lines.
    public static func readTail(
        of url: URL,
        maxBytes: Int = defaultMaxBytes,
        maxLines: Int = defaultMaxLines
    ) -> GamePortLogTail {
        let clampedMaxBytes = max(1, maxBytes)
        let clampedMaxLines = max(1, maxLines)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .empty
        }
        defer { try? handle.close() }

        guard let totalBytes = try? handle.seekToEnd() else {
            return .empty
        }
        guard totalBytes > 0 else {
            return GamePortLogTail(lines: [], bytesRead: 0, totalBytes: 0, wasTruncated: false)
        }

        let offset: UInt64 = totalBytes > UInt64(clampedMaxBytes)
            ? totalBytes - UInt64(clampedMaxBytes)
            : 0
        do {
            try handle.seek(toOffset: offset)
        } catch {
            return .empty
        }

        let data: Data
        do {
            data = try handle.read(upToCount: clampedMaxBytes) ?? Data()
        } catch {
            return .empty
        }

        var text = String(decoding: data, as: UTF8.self)
        var truncated = offset > 0

        // When seeking past the start of the file, drop the leading partial line.
        if offset > 0 {
            if let newlineIndex = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newlineIndex)...])
            } else {
                // Single unbroken line longer than `maxBytes`: keep what we read.
            }
        }

        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if text.hasSuffix("\n") {
            text.removeLast()
        }

        var lines = text.isEmpty
            ? []
            : text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count > clampedMaxLines {
            lines = Array(lines.suffix(clampedMaxLines))
            truncated = true
        }

        return GamePortLogTail(
            lines: lines,
            bytesRead: data.count,
            totalBytes: totalBytes,
            wasTruncated: truncated
        )
    }

    /// Discovers files and reads their bounded tails in one pass.
    public static func loadSnapshot(
        profileLogsDirectory: URL,
        steamLogsDirectory: URL?,
        maxBytes: Int = defaultMaxBytes,
        maxLines: Int = defaultMaxLines,
        fileManager: FileManager = .default
    ) -> GamePortLogSnapshot {
        let files = discoverFiles(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            fileManager: fileManager
        )
        var tails: [String: GamePortLogTail] = [:]
        tails.reserveCapacity(files.count)
        for file in files {
            tails[file.id] = readTail(of: file.url, maxBytes: maxBytes, maxLines: maxLines)
        }
        return GamePortLogSnapshot(
            profileLogsDirectory: profileLogsDirectory,
            steamLogsDirectory: steamLogsDirectory,
            files: files,
            tailsByFileID: tails
        )
    }

    /// Formats log lines for clipboard copy, always scrubbing home paths and secret-like values.
    public static func scrubbedCopyText(lines: [String], home: String = NSHomeDirectory()) -> String {
        let joined = lines.joined(separator: "\n")
        guard !joined.isEmpty else { return "" }
        return DiagnosticsReport.scrub(joined, home: home)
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
