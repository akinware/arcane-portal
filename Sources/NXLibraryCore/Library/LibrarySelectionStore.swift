import Foundation
import Combine

/// Dedicated observable store for Collection selection and the shared library filter query.
/// Observed by Spotlight and Collection so cursor moves do not broadcast `AppViewModel.objectWillChange`.
public final class LibrarySelectionStore: ObservableObject {
    @Published public var state: LibrarySelectionState

    public init(state: LibrarySelectionState = LibrarySelectionState()) {
        self.state = state
    }

    public func mutate(_ change: (inout LibrarySelectionState) -> Void) {
        var next = state
        change(&next)
        if next != state {
            state = next
        }
    }
}
