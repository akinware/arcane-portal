import Foundation
import Combine
import NXLibraryCore

/// "Find the game" / "Wrong game?": search GameBanana by name and pick this game's page. Its state lives here so the
/// page's controller and key handling can drive it.
@MainActor
public final class GameBananaFindModel: ObservableObject {
    public enum Row: Equatable {
        case retry
        case game(GameBananaGame)
        case noneOfThese
    }

    @Published public var isOpen = false
    @Published public var query = ""
    @Published public private(set) var results: [GameBananaGame] = []
    @Published public private(set) var searching = false
    @Published public private(set) var searched = false
    @Published public private(set) var failure: GameBananaError?
    @Published public private(set) var submittedQuery: String?
    @Published public private(set) var lastSuccessfulQuery: String?
    /// The focused row: Retry when the last search failed, then results, then None of these.
    @Published public var focus = 0

    private var task: Task<Void, Never>?
    private var searchGeneration = UUID()

    public init() {}

    /// The name field has the focus: Up from the first row reaches it, Down or A (Return) leaves it.
    @Published public var editing = false

    public var rows: [Row] {
        var list: [Row] = []
        if failure != nil { list.append(.retry) }
        list += results.map { .game($0) }
        list.append(.noneOfThese)
        return list
    }

    public var rowCount: Int { rows.count }

    /// Whether the currently visible results answer the most recently submitted query.
    public var resultsMatchSubmittedQuery: Bool {
        guard let submitted = submittedQuery, let successful = lastSuccessfulQuery else { return false }
        return submitted.caseInsensitiveCompare(successful) == .orderedSame
    }

    /// Retained results are stale while a search is running, after a failure, or when they answer a different query.
    public var resultsAreStale: Bool {
        !results.isEmpty && (!resultsMatchSubmittedQuery || searching || failure != nil)
    }

    /// Game results are selectable only when they answer the current submitted query.
    public var canSelectResult: Bool {
        !results.isEmpty && resultsMatchSubmittedQuery
    }

    /// None of these is selectable only after a successful search completes without an active error.
    public var canSelectNoneOfThese: Bool { searched && !searching && failure == nil }

    private static func normalizedQuery(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func open(name: String, using band: GameBananaBandModel) {
        query = name
        results = []
        searched = false
        failure = nil
        submittedQuery = nil
        lastSuccessfulQuery = nil
        focus = 0
        editing = false
        isOpen = true
        search(using: band)
    }

    public func close() {
        searchGeneration = UUID()
        task?.cancel()
        task = nil
        searching = false
        isOpen = false
    }

    public func search(using band: GameBananaBandModel) {
        task?.cancel()
        let generation = UUID()
        searchGeneration = generation
        let text = query
        let normalized = Self.normalizedQuery(text)
        submittedQuery = normalized
        searching = true
        failure = nil
        focus = min(focus, max(rowCount - 1, 0))
        task = Task { [weak self] in
            do {
                let found = try await band.search(text)
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                self.results = Array(found.prefix(8))
                self.lastSuccessfulQuery = normalized
                self.failure = nil
                self.searching = false
                self.searched = true
                self.focus = 0
            } catch {
                if error is CancellationError { return }
                guard !Task.isCancelled, let self, self.searchGeneration == generation else { return }
                self.failure = (error as? GameBananaError) == .offline ? .offline : .unavailable
                self.searching = false
                self.focus = 0
            }
        }
    }

    public func retry(using band: GameBananaBandModel) {
        search(using: band)
    }

    public func move(by delta: Int) -> Bool {
        if editing {
            guard delta > 0 else { return false }
            editing = false
            return true
        }
        if delta < 0, focus == 0 {
            editing = true
            return true
        }
        let next = min(max(focus + delta, 0), rowCount - 1)
        guard next != focus else { return false }
        focus = next
        return true
    }

    /// A (Return): searches while the name has the focus, otherwise runs the focused row.
    public func confirm(using band: GameBananaBandModel) {
        if editing {
            editing = false
            search(using: band)
        } else {
            activate(focus, using: band)
        }
    }

    /// Runs a row. Retry re-runs the search in place; stale previous-query results and None of these wait until the
    /// current submitted query has answered.
    public func activate(_ index: Int, using band: GameBananaBandModel) {
        let rows = self.rows
        guard rows.indices.contains(index) else { return }
        switch rows[index] {
        case .retry:
            retry(using: band)
        case .game(let game):
            guard canSelectResult else { return }
            band.confirm(game)
            close()
        case .noneOfThese:
            guard canSelectNoneOfThese else { return }
            band.noneOfThese()
            close()
        }
    }
}
