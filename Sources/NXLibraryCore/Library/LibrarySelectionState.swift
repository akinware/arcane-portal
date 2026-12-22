import Foundation

/// The shared home filter and stable UUID selection, independent of integration.
public struct LibrarySelectionState: Equatable {
    public var query: LibraryQuery
    public var selectedGameID: UUID?
    private var previousSelectedGameID: UUID?
    public init(query: LibraryQuery = LibraryQuery(), selectedGameID: UUID? = nil) {
        self.query = query; self.selectedGameID = selectedGameID
    }
    @discardableResult
    public mutating func reconcileCatalog(with games: [CatalogGame], history: PlayHistory, preferredGameID: UUID? = nil) -> [CatalogGame] {
        let filtered = query.applyCatalog(to: games, history: history)
        reconcileIDs(filtered.map(\.id), preferred: preferredGameID)
        return filtered
    }
    @discardableResult
    public mutating func moveCatalog(by delta: Int, in games: [CatalogGame], history: PlayHistory) -> UUID? {
        moveIDs(query.applyCatalog(to: games, history: history).map(\.id), by: delta)
    }
    @discardableResult
    public mutating func jumpCatalog(toEnd: Bool, in games: [CatalogGame], history: PlayHistory) -> UUID? {
        jumpIDs(query.applyCatalog(to: games, history: history).map(\.id), toEnd: toEnd)
    }
    package mutating func reconcileIDs(_ ids: [UUID], preferred: UUID?) {
        if let selectedGameID, ids.contains(selectedGameID) {
            previousSelectedGameID = nil
            return
        }
        if ids.isEmpty {
            if let selectedGameID { previousSelectedGameID = selectedGameID }
            selectedGameID = nil
            return
        }
        if let previous = previousSelectedGameID, ids.contains(previous) {
            selectedGameID = previous
            previousSelectedGameID = nil
            return
        }
        previousSelectedGameID = nil
        selectedGameID = preferred.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
    }
    package mutating func moveIDs(_ ids: [UUID], by delta: Int) -> UUID? {
        guard !ids.isEmpty else {
            if let selectedGameID { previousSelectedGameID = selectedGameID }
            selectedGameID = nil
            return nil
        }
        previousSelectedGameID = nil
        let current = ids.firstIndex { $0 == selectedGameID } ?? 0
        selectedGameID = ids[min(max(current + delta, 0), ids.count - 1)]
        return selectedGameID
    }
    package mutating func jumpIDs(_ ids: [UUID], toEnd: Bool) -> UUID? {
        guard !ids.isEmpty else {
            if let selectedGameID { previousSelectedGameID = selectedGameID }
            selectedGameID = nil
            return nil
        }
        previousSelectedGameID = nil
        selectedGameID = toEnd ? ids.last : ids.first
        return selectedGameID
    }
}

/// Interactive buttons shown on the empty-library state, in horizontal order.
public enum EmptyLibraryAction: Int, CaseIterable, Equatable, Sendable {
    case addGame
    case importBuilds
    case windowsGames

    public static let initial: Self = .addGame

    public func moved(_ direction: MoveDirection) -> Self {
        switch direction {
        case .left:
            return Self(rawValue: max(0, rawValue - 1)) ?? self
        case .right:
            return Self(rawValue: min(Self.allCases.count - 1, rawValue + 1)) ?? self
        case .up, .down:
            return self
        }
    }

    public func jumped(toEnd: Bool) -> Self {
        toEnd ? .windowsGames : .addGame
    }
}
