import Foundation

/// Presentation shared by the search overlay's results, grid and announcements.
public enum FindGameSearchState: Equatable {
    case idle
    case noMatches
    case matches(Int)

    /// Blank input is not a request to show the entire library. Keep the entered
    /// text intact; the existing catalog and hub queries normalize real searches.
    public static func isBlank(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func presentation(query: String, resultCount: Int) -> Self {
        guard !isBlank(query) else { return .idle }
        return resultCount == 0 ? .noMatches : .matches(resultCount)
    }
}
