import Foundation
import NXLibraryCore

/// Finds each game's Switch box cover on GameTDB and caches it as `.boxart`.
/// GameTDB has no title IDs, so a cover is found by exact normalised name: the
/// player's name first, then the official one. A miss is not retried for a week
/// unless a name it did not try comes along.
public actor BoxArtService {
    public static let missRetry: TimeInterval = 7 * 24 * 3600
    /// GameTDB entries the picker shows covers for.
    public static let pickerLimit = 6
    /// Maximum compressed `switchtdb.zip` download size (16 MiB).
    public static let maxDatabaseDownloadBytes = 16 * 1024 * 1024
    /// Maximum inflated `switchtdb.xml` size (64 MiB).
    public static let maxDatabaseXMLBytes = 64 * 1024 * 1024

    /// Primary GameTDB regions probed first so US/EN hits avoid querying the remaining regions.
    public static let primaryBatchSize = 2
    /// Maximum concurrent probes per subsequent GameTDB region batch.
    public static let secondaryBatchSize = 4
    /// Maximum concurrent probes per TheGamesDB cover candidate batch.
    public static let fallbackBatchSize = 3

    private struct InFlightEntry {
        let id: UUID
        let task: Task<URL?, Never>
        var waiters: Set<UUID>
    }

    private let artwork: ArtworkStore
    private let index: GameTDBStore
    private let client: ArtworkHTTPClient
    private let unzip: (Data) throws -> Data
    private let now: () -> Date
    private let maxDownloadBytes: Int
    private var entries: [GameTDBEntry]?
    private var misses: [String: Date]?
    private var inFlight: [String: InFlightEntry] = [:]

    public init(artwork: ArtworkStore, index: GameTDBStore,
                client: ArtworkHTTPClient = URLSessionArtworkClient(),
                unzip: @escaping (Data) throws -> Data = { try BoxArtService.unzipDatabase($0) },
                now: @escaping () -> Date = Date.init,
                maxDownloadBytes: Int = BoxArtService.maxDatabaseDownloadBytes) {
        self.artwork = artwork
        self.index = index
        self.client = client
        self.unzip = unzip
        self.now = now
        self.maxDownloadBytes = maxDownloadBytes
    }

    /// The cached cover, or one fetched now: GameTDB first, then TheGamesDB, which also lists games GameTDB's
    /// Switch database lacks (Switch 2 games). Nil when neither has one.
    public func boxArt(titleID: String, names: [String]) async -> URL? {
        if let cached = artwork.cachedURL(titleID: titleID, kind: .boxart) { return cached }
        guard let entries = loadEntries() else { return nil }
        let platform: CriticRatingQuery.Platform = titleID.hasPrefix("04") ? .switch2 : .switch
        // Retry Switch 2 misses recorded when this fallback searched the original Switch catalog.
        let resolver = platform == .switch2 ? "tgdb-switch2" : "tgdb"
        let missKey = ([resolver, titleID] + names.map(GameTDB.normalize)).joined(separator: "|")
        if let missed = missTable()[missKey], now().timeIntervalSince(missed) < Self.missRetry { return nil }
        guard !Task.isCancelled else { return nil }

        let waiterID = UUID()
        let entryID: UUID
        let task: Task<URL?, Never>
        if var existing = inFlight[missKey] {
            existing.waiters.insert(waiterID)
            inFlight[missKey] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let match = names.lazy.compactMap { GameTDB.exactMatch(for: $0, in: entries) }.first
            let artwork = self.artwork
            let client = self.client
            let created = Task<URL?, Never> { [weak self] in
                let found = await Self.resolveCover(
                    titleID: titleID,
                    names: names,
                    platform: platform,
                    match: match,
                    artwork: artwork,
                    client: client
                )
                if found == nil, !Task.isCancelled {
                    await self?.recordMiss(missKey)
                }
                return found
            }
            let id = UUID()
            inFlight[missKey] = InFlightEntry(id: id, task: created, waiters: [waiterID])
            entryID = id
            task = created
        }

        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.finishWaiter(waiterID, for: missKey, entryID: entryID, cancelled: true) }
        }
        finishWaiter(waiterID, for: missKey, entryID: entryID, cancelled: false)
        return Task.isCancelled ? nil : result
    }

    private func finishWaiter(_ waiterID: UUID, for key: String, entryID: UUID, cancelled: Bool) {
        guard var entry = inFlight[key], entry.id == entryID else { return }
        guard entry.waiters.remove(waiterID) != nil else { return }
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            if cancelled {
                entry.task.cancel()
            }
        } else {
            inFlight[key] = entry
        }
    }

    private static func resolveCover(
        titleID: String,
        names: [String],
        platform: CriticRatingQuery.Platform,
        match: GameTDBEntry?,
        artwork: ArtworkStore,
        client: ArtworkHTTPClient
    ) async -> URL? {
        if let match {
            let batches = regionBatches(for: GameTDB.coverURLs(id: match.id))
            if let data = await fetchFirstImage(in: batches, client: client) {
                guard !Task.isCancelled else { return nil }
                if let saved = await artwork.store(data, titleID: titleID, kind: .boxart) {
                    return saved
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        let covers = await TheGamesDBArt.find(names: names, platform: platform, client: client)
            .filter { $0.slot == .cover }
        let fallbackBatches = chunked(covers.map(\.url), size: fallbackBatchSize)
        if let data = await fetchFirstImage(in: fallbackBatches, client: client) {
            guard !Task.isCancelled else { return nil }
            if let saved = await artwork.store(data, titleID: titleID, kind: .boxart) {
                return saved
            }
        }
        return nil
    }

    private static func regionBatches(for urls: [URL]) -> [[URL]] {
        guard !urls.isEmpty else { return [] }
        let primary = Array(urls.prefix(primaryBatchSize))
        let rest = Array(urls.dropFirst(primaryBatchSize))
        return [primary] + chunked(rest, size: secondaryBatchSize)
    }

    private static func chunked(_ urls: [URL], size: Int) -> [[URL]] {
        guard size > 0, !urls.isEmpty else { return [] }
        var batches: [[URL]] = []
        var start = urls.startIndex
        while start < urls.endIndex {
            let end = urls.index(start, offsetBy: size, limitedBy: urls.endIndex) ?? urls.endIndex
            batches.append(Array(urls[start ..< end]))
            start = end
        }
        return batches
    }

    private static func fetchFirstImage(in batches: [[URL]], client: ArtworkHTTPClient) async -> Data? {
        for batch in batches {
            guard !Task.isCancelled else { return nil }
            if let winner = await fetchBatchWinner(batch, client: client) {
                return winner
            }
        }
        return nil
    }

    private static func fetchBatchWinner(_ urls: [URL], client: ArtworkHTTPClient) async -> Data? {
        guard !urls.isEmpty, !Task.isCancelled else { return nil }
        return await withTaskGroup(of: (Int, Data?).self, returning: Data?.self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    guard !Task.isCancelled else { return (index, nil) }
                    let data = await Self.probeImage(at: url, client: client)
                    return (index, data)
                }
            }

            var completed = Set<Int>()
            var best: (index: Int, data: Data)?

            for await (index, data) in group {
                completed.insert(index)
                if let data, best == nil || index < best!.index {
                    best = (index, data)
                }
                if let currentBest = best,
                   (0 ..< currentBest.index).allSatisfy({ completed.contains($0) }) {
                    group.cancelAll()
                    return currentBest.data
                }
            }

            return best?.data
        }
    }

    private static func probeImage(at url: URL, client: ArtworkHTTPClient) async -> Data? {
        guard !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(AppIdentity.userAgent(), forHTTPHeaderField: "User-Agent")
        do {
            let (data, http) = try await client.data(for: request)
            guard !Task.isCancelled,
                  (200 ..< 300).contains(http.statusCode),
                  ArtworkStore.isValidImageData(data) else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    /// GameTDB entries for the artwork picker: every region of an exact title,
    /// then titles that look alike, without repeats.
    public func pickerEntries(names: [String]) -> [GameTDBEntry] {
        guard let entries = loadEntries() else { return [] }
        var picked: [GameTDBEntry] = []
        let exact = names.flatMap { GameTDB.exactMatches(for: $0, in: entries) }
        let similar = names.flatMap { GameTDB.candidates(for: $0, in: entries, limit: Self.pickerLimit) }
        for entry in exact + similar where !picked.contains(where: { $0.id == entry.id }) {
            picked.append(entry)
        }
        return Array(picked.prefix(Self.pickerLimit))
    }

    /// Downloads GameTDB's database when the local index is missing or 30 days old;
    /// true when a new index is in place.
    @discardableResult
    public func refreshIndexIfNeeded() async -> Bool {
        guard index.isStale(now: now()) else { return false }
        var request = URLRequest(url: GameTDB.databaseURL)
        request.timeoutInterval = 60
        request.setValue(AppIdentity.userAgent(), forHTTPHeaderField: "User-Agent")
        guard let (data, http) = try? await client.data(for: request, maxBytes: maxDownloadBytes),
              (200 ..< 300).contains(http.statusCode),
              let xml = try? unzip(data), let parsed = try? GameTDB.parse(xml), !parsed.isEmpty else { return false }
        try? index.save(parsed, at: now())
        entries = parsed
        // A new index may know games that missed before.
        misses = [:]
        saveMisses()
        return true
    }

    /// `switchtdb.xml` out of GameTDB's zip, read with the system's unzip up to `maxDatabaseXMLBytes`.
    public static func unzipDatabase(_ zip: Data) throws -> Data {
        try unzipDatabase(zip, maxBytes: maxDatabaseXMLBytes)
    }

    /// `switchtdb.xml` out of GameTDB's zip, read in bounded chunks with the system's unzip.
    public static func unzipDatabase(_ zip: Data, maxBytes: Int) throws -> Data {
        guard maxBytes > 0 else { throw GameTDB.Failure.unreadable }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gametdb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("switchtdb.zip")
        try zip.write(to: archive)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, "switchtdb.xml"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let waitForExit = try process.runWithExitWait()
        let readHandle = pipe.fileHandleForReading
        var xml = Data()
        var exceeded = false
        let chunkSize = 64 * 1024
        do {
            while true {
                let remaining = maxBytes - xml.count
                let toRead = remaining >= chunkSize ? chunkSize : remaining + 1
                guard let chunk = try readHandle.read(upToCount: toRead), !chunk.isEmpty else { break }
                if xml.count + chunk.count > maxBytes {
                    exceeded = true
                    break
                }
                xml.append(chunk)
            }
        } catch {
            try? readHandle.close()
            if process.isRunning { process.terminate() }
            waitForExit()
            throw GameTDB.Failure.unreadable
        }
        try? readHandle.close()
        if exceeded {
            if process.isRunning { process.terminate() }
            waitForExit()
            throw GameTDB.Failure.unreadable
        }
        waitForExit()
        guard process.terminationStatus == 0, !xml.isEmpty else { throw GameTDB.Failure.unreadable }
        return xml
    }

    private func loadEntries() -> [GameTDBEntry]? {
        if entries == nil { entries = index.load() }
        return entries
    }

    private var missesURL: URL { index.directory.appendingPathComponent("boxart-misses.json") }

    private func missTable() -> [String: Date] {
        if let misses { return misses }
        let loaded = (try? Data(contentsOf: missesURL))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        misses = loaded
        return loaded
    }

    private func recordMiss(_ key: String) {
        var table = missTable()
        table[key] = now()
        misses = table
        saveMisses()
    }

    private func saveMisses() {
        guard let data = try? JSONEncoder().encode(misses ?? [:]) else { return }
        try? FileManager.default.createDirectory(at: index.directory, withIntermediateDirectories: true)
        try? data.write(to: missesURL, options: .atomic)
    }
}
