import Foundation
import NXLibraryCore

/// A GameBanana mod confirmed to work with the engine: at least one of its files is a single RomFS tree for this game.
public struct AvailableMod: Equatable, Identifiable, Sendable {
    public let id: Int
    /// Position in GameBanana's most-downloaded order, so tiles keep that order.
    public let rank: Int
    public let name: String
    public let author: String
    public let avatarURL: URL?
    public let images: [URL]
    public let thumbnailURL: URL?
    public let version: String
    public let updated: Date
    public let pageURL: URL
    public let description: String
    public let likes: Int
    public let downloads: Int
    /// The files that work, newest first.
    public let files: [GameBananaFile]
    /// GameBanana's root category for the mod in its game ("Skins", "Maps"…); empty when unknown.
    public let category: String
    public let added: Date?
    /// The author's requirements worth showing (game versions, other mods); never a loader, which hides the mod.
    public let requirements: [GameBananaRequirement]

    public init(id: Int, rank: Int, name: String, author: String, avatarURL: URL?, images: [URL], thumbnailURL: URL?,
                version: String, updated: Date, pageURL: URL, description: String, likes: Int, downloads: Int,
                files: [GameBananaFile], category: String = "", added: Date? = nil,
                requirements: [GameBananaRequirement] = []) {
        self.id = id
        self.rank = rank
        self.name = name
        self.author = author
        self.avatarURL = avatarURL
        self.images = images
        self.thumbnailURL = thumbnailURL
        self.version = version
        self.updated = updated
        self.pageURL = pageURL
        self.description = description
        self.likes = likes
        self.downloads = downloads
        self.files = files
        self.category = category
        self.added = added
        self.requirements = requirements
    }
}

/// Reads a game's mods page by page (most downloaded first) and yields the ones that work, checking each mod's
/// profile and the listing of each of its files. Stops at `want` mods, after `maxScanned` mods, or at the list's end.
/// Hidden mods (obsolete, content-rated, private…) are skipped before their profile is fetched where the index
/// already says so. A mod or file GameBanana cannot describe is skipped; no connection ends the stream.
public struct AvailableModsFinder: Sendable {
    public let client: GameBananaClient
    public let titleID: String
    public let want: Int
    public let maxScanned: Int
    public let perPage: Int
    /// GameBanana mods the player installed for this game: each one the list did not give (left out while an update
    /// waits for approval, or past `want`) is read from its own page at the end, so it never vanishes from the band.
    public let installed: [Int]

    public init(client: GameBananaClient, titleID: String, want: Int = 12, maxScanned: Int = 60, perPage: Int = 20,
                installed: [Int] = []) {
        self.client = client
        self.titleID = titleID
        self.want = want
        self.maxScanned = maxScanned
        self.perPage = perPage
        self.installed = installed
    }

    public func stream(gameID: Int) -> AsyncThrowingStream<AvailableMod, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(gameID: gameID) { continuation.yield($0) }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(gameID: Int, yield: (AvailableMod) -> Void) async throws {
        var shown: Set<Int> = []
        let rank = try await scan(gameID: gameID) { mod in
            shown.insert(mod.id)
            yield(mod)
        }
        guard !Task.isCancelled else { return }
        var seen = shown
        let pending = installed.enumerated().compactMap { offset, id -> (offset: Int, id: Int)? in
            seen.insert(id).inserted ? (offset, id) : nil
        }
        guard !pending.isEmpty else { return }
        let limit = 4
        try await withThrowingTaskGroup(of: AvailableMod?.self) { group in
            var next = 0
            func addNext() {
                guard next < pending.count, !Task.isCancelled else { return }
                let item = pending[next]
                next += 1
                group.addTask { try await check(modID: item.id, rank: rank + item.offset) }
            }
            for _ in 0..<min(limit, pending.count) { addNext() }
            for try await mod in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let mod {
                    shown.insert(mod.id)
                    yield(mod)
                }
                addNext()
            }
        }
    }

    /// The list, most downloaded first; returns the rank after the last mod it read.
    private func scan(gameID: Int, yield: (AvailableMod) -> Void) async throws -> Int {
        enum ProbeState {
            case pending
            case valid(AvailableMod)
            case yielded
            case invalid
        }
        var found = 0, scanned = 0, page = 1
        let limit = 4
        while found < want, scanned < maxScanned, !Task.isCancelled {
            let result = try await client.modPage(gameID: gameID, page: page, perPage: perPage)
            let batch = Array(result.records.prefix(maxScanned - scanned))
            let start = scanned
            scanned += batch.count
            let candidates: [(rank: Int, summary: GameBananaModSummary)] = batch.enumerated().compactMap { offset, summary in
                ModSupport.isVisible(summary) ? (start + offset, summary) : nil
            }
            if !candidates.isEmpty {
                let pageTarget = want - found
                var states = Array(repeating: ProbeState.pending, count: candidates.count)
                var resolvedValid = 0
                try await withThrowingTaskGroup(of: (Int, AvailableMod?).self) { group in
                    var next = 0
                    func addNext() {
                        guard next < candidates.count, resolvedValid < pageTarget, !Task.isCancelled else { return }
                        let index = next
                        let candidate = candidates[index]
                        next += 1
                        group.addTask { (index, try await check(candidate.summary, rank: candidate.rank)) }
                    }
                    for _ in 0..<min(limit, candidates.count) { addNext() }
                    for try await (index, mod) in group {
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        if let mod {
                            states[index] = .valid(mod)
                            resolvedValid += 1
                        } else {
                            states[index] = .invalid
                        }
                        var possibleBefore = 0
                        for i in 0..<states.count {
                            switch states[i] {
                            case .yielded, .pending:
                                possibleBefore += 1
                            case .valid(let verified):
                                if possibleBefore < pageTarget {
                                    states[i] = .yielded
                                    yield(verified)
                                    found += 1
                                }
                                possibleBefore += 1
                            case .invalid:
                                break
                            }
                            if possibleBefore >= pageTarget { break }
                        }
                        if found >= want {
                            group.cancelAll()
                            break
                        }
                        addNext()
                    }
                }
            }
            if result.isComplete || result.records.isEmpty { break }
            page += 1
        }
        return scanned
    }

    /// An installed mod read from its own page; nil when it is gone or no longer works.
    private func check(modID: Int, rank: Int) async throws -> AvailableMod? {
        let summary = GameBananaModSummary(id: modID, name: "")
        do { return try await check(summary, rank: rank) } catch GameBananaError.unavailable { return nil }
    }

    private func check(_ summary: GameBananaModSummary, rank: Int) async throws -> AvailableMod? {
        guard !Task.isCancelled else { return nil }
        let profile: GameBananaModProfile
        do { profile = try await client.profile(modID: summary.id) } catch GameBananaError.unavailable { return nil }
        guard !Task.isCancelled, ModSupport.isVisible(profile), !profile.files.isEmpty else { return nil }
        let files: [(Int, GameBananaFile)] = try await withThrowingTaskGroup(of: (Int, GameBananaFile)?.self) { group in
            for (index, file) in profile.files.enumerated() {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    do {
                        let paths = try await client.archivePaths(fileID: file.id)
                        return ModSupport.romfsRoot(in: paths, titleID: titleID) != nil ? (index, file) : nil
                    } catch GameBananaError.unavailable {
                        return nil
                    }
                }
            }
            var matching: [(Int, GameBananaFile)] = []
            for try await item in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let item { matching.append(item) }
            }
            return matching
        }
        guard !Task.isCancelled, !files.isEmpty else { return nil }
        let orderedFiles = files.sorted { lhs, rhs in
            let leftDate = lhs.1.dateAdded ?? .distantPast
            let rightDate = rhs.1.dateAdded ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return lhs.0 < rhs.0
        }.map(\.1)
        let images = profile.images.isEmpty ? summary.images : profile.images
        return AvailableMod(
            id: profile.id, rank: rank, name: profile.name.isEmpty ? summary.name : profile.name,
            author: profile.submitter.name.isEmpty ? summary.submitter.name : profile.submitter.name,
            avatarURL: profile.submitter.avatarURL ?? summary.submitter.avatarURL,
            images: Array(images.compactMap(\.url530).prefix(8)),
            thumbnailURL: images.first.flatMap { $0.url220 ?? $0.url530 },
            version: profile.version.isEmpty ? summary.version : profile.version,
            updated: profile.dateUpdated ?? profile.dateAdded ?? summary.dateUpdated ?? summary.dateAdded ?? Date(timeIntervalSince1970: 0),
            pageURL: profile.profileURL ?? summary.profileURL ?? URL(string: "https://gamebanana.com/mods/\(profile.id)")!,
            description: GameBananaAPI.plainText(fromHTML: profile.text),
            likes: max(profile.likes, summary.likes), downloads: profile.downloads,
            files: orderedFiles,
            category: summary.rootCategory, added: profile.dateAdded ?? summary.dateAdded,
            requirements: ModRequirements.shown(profile.requirements))
    }
}

/// Whether an installed GameBanana mod has a newer file: only when the installed file is gone from the mod and a
/// working file was added after the install. A badge only; updating is a reinstall.
public enum ModUpdateCheck {
    public static func update(for record: ModRecord, in mod: AvailableMod) -> GameBananaFile? {
        guard let installed = record.gameBananaFileID, !mod.files.contains(where: { $0.id == installed }) else { return nil }
        let newer = mod.files.filter { file in
            guard let installedAt = record.installedAt else { return true }
            return (file.dateAdded ?? .distantPast) > installedAt
        }
        return newer.max { ($0.dateAdded ?? .distantPast) < ($1.dateAdded ?? .distantPast) }
    }
}
