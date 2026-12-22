import AppKit
import Foundation
import NXLibraryCore
import ArcanePorting

/// What the Nintendo store says about each Switch game (name, description, screenshots, store page), in the app
/// language: loaded when a game is selected or opened, kept on disk, brought to a new language in the background with
/// bounded concurrency, with LaunchBox screenshots when the store has none and the player's Change metadata choices
/// laid over it. The screens that show it observe it on their own: Spotlight, Collection, the game page, Game options,
/// Change artwork, Change metadata, the launch screen and the session card. It reaches the rest of Arcane only
/// through `app`: the library, the focused game and the personalization key.
final class StoreMetadataModel: ObservableObject {
    /// The coordinator: library, focused game and personalization keys.
    unowned let app: AppViewModel

    init(
        app: AppViewModel,
        storeMetadataService: NintendoStoreMetadataService = NintendoStoreMetadataService(),
        screenshotFallback: ScreenshotFallbackStore = ScreenshotFallbackStore()
    ) {
        self.app = app
        self.storeMetadataService = storeMetadataService
        self.screenshotFallback = screenshotFallback
    }

    @Published var storeMetadata: [UUID: NintendoStoreMetadata] = [:]
    @Published var storeMetadataLoading: Set<UUID> = []
    @Published var storeMetadataErrors: [UUID: String] = [:]
    private let storeMetadataService: NintendoStoreMetadataService
    private var metadataLocaleGeneration = UUID()
    private var localizedMetadataRefresh: Task<Void, Never>?
    /// Games confirmed to have no cached metadata on disk in the active `metadataLocaleGeneration`.
    private var missedMetadataPreloadIDs: Set<UUID> = []
    /// Games covered by an in-flight preload pass in the active `metadataLocaleGeneration`.
    private var inFlightMetadataPreloadIDs: Set<UUID> = []
    private var metadataPreloadTask: Task<Void, Never>?
    private var metadataPreloadGeneration: UInt64 = 0

    func loadStoreMetadata(for game: PortedGame) {
        Task { @MainActor [weak self] in await self?.fetchStoreMetadata(for: game) }
    }

    /// Returns once `game` has metadata in the app language, or the request failed; a request already running for
    /// it is not repeated. A language change while it runs discards the answer. True when the app language's
    /// description is settled (`languageResolved`), false after an outage.
    @discardableResult
    @MainActor private func fetchStoreMetadata(for game: PortedGame) async -> Bool {
        let locale = L10n.context
        let generation = metadataLocaleGeneration
        guard let titleId = game.titleId, !titleId.isEmpty else { return true }
        if storeMetadataLoading.contains(game.id) { return true }
        if let existing = storeMetadata[game.id], storeMetadataService.isFresh(existing, locale: locale) {
            loadFallbackScreenshots(for: game)
            return storeMetadataService.languageResolved(existing, locale: locale)
        }

        storeMetadataLoading.insert(game.id)
        storeMetadataErrors[game.id] = nil
        var resolved = false
        do {
            let metadata = try await storeMetadataService.metadata(for: game, locale: locale)
            guard metadataLocaleGeneration == generation else { return true }
            setStoreMetadata(metadata, for: game)
            resolved = storeMetadataService.languageResolved(metadata, locale: locale)
        } catch {
            guard metadataLocaleGeneration == generation else { return true }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                storeMetadataLoading.remove(game.id)
                return false
            }
            storeMetadataErrors[game.id] = error.localizedDescription
        }
        storeMetadataLoading.remove(game.id)
        loadFallbackScreenshots(for: game)
        return resolved
    }

    /// A language change only resets presentation metadata, never the library, personal picks or game settings.
    func refreshLocalizedMetadata() {
        metadataLocaleGeneration = UUID()
        let generation = metadataLocaleGeneration
        cancelMetadataPreload()
        missedMetadataPreloadIDs.removeAll()
        localizedMetadataRefresh?.cancel()
        languageFetchTask?.cancel()
        languageFetchTask = nil
        languageFetchInFlight.removeAll()
        languageFetchQueue = []
        languageFetchWaiting = []
        languageFetchRounds = 0
        languageFetchResume?.cancel()
        languageFetchResume = nil
        if !storeMetadataErrors.isEmpty { storeMetadataErrors.removeAll() }
        if !storeMetadataLoading.isEmpty { storeMetadataLoading.removeAll() }
        let games = app.libraryGames
        let locale = L10n.context
        let service = storeMetadataService
        let fallback = screenshotFallback
        // Keep a visible description while another language loads. Disk reads do not block the UI.
        localizedMetadataRefresh = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                var loaded: [(PortedGame, NintendoStoreMetadata, NintendoStoreMetadata)] = []
                for game in games {
                    if Task.isCancelled { break }
                    guard let titleID = game.titleId, !titleID.isEmpty,
                          let cached = service.cachedForDisplay(for: titleID, locale: locale) else { continue }
                    loaded.append((game, cached, fallback.filled(cached)))
                }
                return loaded
            }
            let entries = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, self.metadataLocaleGeneration == generation else { return }
            self.applyStoreMetadataBatch(entries, overwriteExisting: true)
            // Every game gets the new language without being opened, the focused one first.
            // Keep any same-generation language fetch pool already in flight so active children
            // finish cleanly instead of being cancelled without a generation change.
            let focused = self.app.currentFocusedGame
            self.languageFetchQueue = []
            self.languageFetchWaiting = []
            self.languageFetchRounds = 0
            self.languageFetchResume?.cancel()
            self.languageFetchResume = nil
            self.queueLanguageFetch((focused.map { [$0] } ?? []) + games.filter { $0.id != focused?.id })
        }
    }

    /// Games still to bring to the app language in the background, drained with bounded concurrency.
    private var languageFetchQueue: [PortedGame] = []
    /// Games whose request met an outage; asked again when the connection returns or after `languageFetchPause`.
    private var languageFetchWaiting: [PortedGame] = []
    /// Games currently dispatched in the active `languageFetchTask` worker pool.
    private var languageFetchInFlight: Set<UUID> = []
    private var languageFetchTask: Task<Void, Never>?
    private var languageFetchResume: Task<Void, Never>?
    /// Timed retries since the last language change or reconnection: a game that always fails is not asked forever.
    private var languageFetchRounds = 0
    static let languageFetchRoundLimit = 3
    /// Three outages in a row mean the provider or the network is down: the pass stops instead of asking every game.
    static let languageFetchFailureLimit = 3
    /// Bounded concurrency so `api.nlib.cc` and Nintendo Algolia endpoints do not experience burst traffic.
    static let languageFetchConcurrency = 4
    static let languageFetchPause: UInt64 = 300_000_000_000
    private lazy var connectivity = ConnectivityWatcher { [weak self] in self?.connectionReturned() }

    /// Adds `games` to the background queue; a bounded worker pool drains it in the current app language.
    private func queueLanguageFetch(_ games: [PortedGame]) {
        for game in games where !languageFetchQueue.contains(where: { $0.id == game.id })
            && !languageFetchInFlight.contains(game.id)
            && !storeMetadataLoading.contains(game.id) {
            languageFetchQueue.append(game)
        }
        guard languageFetchTask == nil, !languageFetchQueue.isEmpty else { return }
        connectivity.start()
        let generation = metadataLocaleGeneration
        languageFetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var outages = 0
            await withTaskGroup(of: (PortedGame, Bool).self) { group in
                var active = 0
                while active < Self.languageFetchConcurrency,
                      !Task.isCancelled,
                      self.metadataLocaleGeneration == generation,
                      outages < Self.languageFetchFailureLimit,
                      !self.languageFetchQueue.isEmpty {
                    let game = self.languageFetchQueue.removeFirst()
                    if self.storeMetadataLoading.contains(game.id) || self.languageFetchInFlight.contains(game.id) {
                        continue
                    }
                    self.languageFetchInFlight.insert(game.id)
                    active += 1
                    group.addTask { @MainActor [weak self] in
                        guard let self, self.metadataLocaleGeneration == generation else { return (game, true) }
                        let resolved = await self.fetchStoreMetadata(for: game)
                        return (game, resolved)
                    }
                }

                while let (game, resolved) = await group.next() {
                    active -= 1
                    guard !Task.isCancelled, self.metadataLocaleGeneration == generation else {
                        group.cancelAll()
                        continue
                    }
                    self.languageFetchInFlight.remove(game.id)
                    if resolved {
                        outages = 0
                    } else {
                        if !self.languageFetchWaiting.contains(where: { $0.id == game.id }) {
                            self.languageFetchWaiting.append(game)
                        }
                        outages += 1
                        if outages >= Self.languageFetchFailureLimit {
                            for remaining in self.languageFetchQueue where !self.languageFetchWaiting.contains(where: { $0.id == remaining.id }) {
                                self.languageFetchWaiting.append(remaining)
                            }
                            self.languageFetchQueue = []
                        }
                    }

                    while active < Self.languageFetchConcurrency,
                          !Task.isCancelled,
                          self.metadataLocaleGeneration == generation,
                          outages < Self.languageFetchFailureLimit,
                          !self.languageFetchQueue.isEmpty {
                        let next = self.languageFetchQueue.removeFirst()
                        if self.storeMetadataLoading.contains(next.id) || self.languageFetchInFlight.contains(next.id) {
                            continue
                        }
                        self.languageFetchInFlight.insert(next.id)
                        active += 1
                        group.addTask { @MainActor [weak self] in
                            guard let self, self.metadataLocaleGeneration == generation else { return (next, true) }
                            let resolved = await self.fetchStoreMetadata(for: next)
                            return (next, resolved)
                        }
                    }
                }
            }
            guard !Task.isCancelled, self.metadataLocaleGeneration == generation else { return }
            self.languageFetchInFlight.removeAll()
            self.languageFetchTask = nil
            if !self.languageFetchQueue.isEmpty {
                self.queueLanguageFetch([])
            } else if !self.languageFetchWaiting.isEmpty, self.languageFetchRounds < Self.languageFetchRoundLimit {
                self.languageFetchRounds += 1
                self.scheduleLanguageResume()
            }
        }
    }

    /// Asks the waiting games again after a pause, for a provider that was busy while the network stayed up.
    private func scheduleLanguageResume() {
        languageFetchResume?.cancel()
        languageFetchResume = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: Self.languageFetchPause) } catch { return }
            self?.resumeLanguageFetch()
        }
    }

    private func connectionReturned() {
        guard !languageFetchWaiting.isEmpty else { return }
        storeMetadataService.forgetDescriptionRetries()
        languageFetchRounds = 0
        resumeLanguageFetch()
    }

    private func resumeLanguageFetch() {
        languageFetchResume?.cancel()
        languageFetchResume = nil
        let waiting = languageFetchWaiting
        languageFetchWaiting = []
        queueLanguageFetch(waiting)
    }

    /// Fills metadata from the disk cache without starting a network request, in
    /// another language when the app's is not cached yet (`cachedForDisplay`).
    /// The library uses this so a previously viewed game paints its title,
    /// description and hero immediately when selected.
    /// A game shown in another language (the language changed while the app was closed) is
    /// queued for the app's language in the background.
    func preloadCachedStoreMetadata() {
        let generation = metadataLocaleGeneration
        let locale = L10n.context
        let candidates = app.libraryGames.filter { game in
            guard storeMetadata[game.id] == nil,
                  !missedMetadataPreloadIDs.contains(game.id),
                  let titleId = game.titleId,
                  !titleId.isEmpty else { return false }
            return true
        }
        guard !candidates.isEmpty else { return }
        let candidateIDs = Set(candidates.map(\.id))
        if metadataPreloadTask != nil, candidateIDs.isSubset(of: inFlightMetadataPreloadIDs) {
            return
        }
        cancelMetadataPreload()
        metadataPreloadGeneration &+= 1
        let preloadToken = metadataPreloadGeneration
        inFlightMetadataPreloadIDs = candidateIDs
        let service = storeMetadataService
        let fallback = screenshotFallback
        metadataPreloadTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                var loaded: [(PortedGame, NintendoStoreMetadata, NintendoStoreMetadata)] = []
                var missed: [UUID] = []
                for game in candidates {
                    if Task.isCancelled { break }
                    guard let titleId = game.titleId, !titleId.isEmpty else { continue }
                    if let cached = service.cachedForDisplay(for: titleId, locale: locale) {
                        loaded.append((game, cached, fallback.filled(cached)))
                    } else {
                        missed.append(game.id)
                    }
                }
                return (loaded, missed)
            }
            let (loaded, missed) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self,
                  !Task.isCancelled,
                  self.metadataLocaleGeneration == generation,
                  self.metadataPreloadGeneration == preloadToken else { return }
            self.metadataPreloadTask = nil
            self.inFlightMetadataPreloadIDs.removeAll()
            for id in missed where self.storeMetadata[id] == nil {
                self.missedMetadataPreloadIDs.insert(id)
            }
            let applied = self.applyStoreMetadataBatch(loaded, overwriteExisting: false)
            let otherLanguage = applied.compactMap { game, original in
                service.isInLanguage(original, locale: locale) ? nil : game
            }
            if !otherLanguage.isEmpty {
                self.queueLanguageFetch(otherLanguage)
            }
        }
    }

    private func cancelMetadataPreload() {
        metadataPreloadTask?.cancel()
        metadataPreloadTask = nil
        inFlightMetadataPreloadIDs.removeAll()
    }

    /// The store's metadata as fetched, before the player's choices are laid over it.
    private var storeMetadataOriginals: [UUID: NintendoStoreMetadata] = [:]

    /// Keeps the fetched metadata and shows it with the player's choices (`MetadataPicks`) over it.
    private func setStoreMetadata(_ metadata: NintendoStoreMetadata, for game: PortedGame) {
        missedMetadataPreloadIDs.remove(game.id)
        storeMetadataOriginals[game.id] = metadata
        let shown = MetadataPicks.shared.applied(to: metadata, titleID: app.personalizationKey(for: game))
        storeMetadata[game.id] = screenshotFallback.filled(shown)
    }

    /// Applies preloaded or refreshed metadata (already filled with screenshot fallbacks off-thread)
    /// in a single `@MainActor` batch assignment so observers redraw at most once per pass.
    @discardableResult
    @MainActor
    private func applyStoreMetadataBatch(
        _ entries: [(PortedGame, NintendoStoreMetadata, NintendoStoreMetadata)],
        overwriteExisting: Bool
    ) -> [(PortedGame, NintendoStoreMetadata)] {
        guard !entries.isEmpty else { return [] }
        var updated = storeMetadata
        var applied: [(PortedGame, NintendoStoreMetadata)] = []
        for (game, original, withScreenshots) in entries {
            if !overwriteExisting, updated[game.id] != nil { continue }
            missedMetadataPreloadIDs.remove(game.id)
            storeMetadataOriginals[game.id] = original
            updated[game.id] = MetadataPicks.shared.applied(to: withScreenshots, titleID: app.personalizationKey(for: game))
            applied.append((game, original))
        }
        if !applied.isEmpty {
            storeMetadata = updated
        }
        return applied
    }

    private let screenshotFallback: ScreenshotFallbackStore
    /// Games whose LaunchBox screenshots are being looked up; Details waits before saying it has none.
    @Published private(set) var screenshotLookups: Set<UUID> = []

    /// A game whose metadata has no screenshots (Title DB has none for Switch 2 games) asks LaunchBox once, when the
    /// game is selected or opened as its metadata is, and keeps the answer for 30 days. A scan never asks.
    func loadFallbackScreenshots(for game: PortedGame) {
        guard let titleId = game.titleId, !titleId.isEmpty, let metadata = storeMetadata[game.id],
              !storeMetadataLoading.contains(game.id), screenshotFallback.wantsLookup(metadata),
              screenshotLookups.insert(game.id).inserted else { return }
        let names = [game.name, metadata.name].reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let store = screenshotFallback
        Task { @MainActor [weak self] in
            let urls = await LaunchBoxArt.screenshots(names: names, switch2: game.isSwitch2)
            guard let self else { return }
            self.screenshotLookups.remove(game.id)
            // Unreachable: asked again next time Details opens.
            guard let urls else { return }
            try? store.save(.init(urls: urls, fetchedAt: Date()), for: titleId)
            if let original = self.storeMetadataOriginals[game.id] { self.setStoreMetadata(original, for: game) }
        }
    }

    /// The metadata as the store gave it: what Automatic means in Change metadata.
    func storeMetadataAsFetched(for game: PortedGame) -> NintendoStoreMetadata? {
        storeMetadataOriginals[game.id]
    }

    /// Keeps the player's value for a field, or (nil) goes back to the store's.
    func pickMetadata(_ value: String?, field: MetadataField, for game: PortedGame) {
        let key = app.personalizationKey(for: game)
        if let value { MetadataPicks.shared.set(value, titleID: key, field: field) }
        else { MetadataPicks.shared.remove(titleID: key, field: field) }
        if let original = storeMetadataOriginals[game.id] { setStoreMetadata(original, for: game) }
    }

    func metadataCacheSize() -> Int64 {
        storeMetadataService.cacheSize() + WikipediaDescriptionService.shared.cacheSize()
    }

    func clearMetadataCache() {
        cancelMetadataPreload()
        missedMetadataPreloadIDs.removeAll()
        storeMetadataService.clearCache()
        WikipediaDescriptionService.shared.clearCache()
        storeMetadata.removeAll()
        storeMetadataOriginals.removeAll()
    }

    func nintendoStoreSearchURL(for game: PortedGame) -> URL? {
        var components = URLComponents(string: "https://www.nintendo.com/us/search/")
        components?.fragment = "q=\(game.name)&p=1&cat=gme&sort=df"
        return components?.url
    }
}
