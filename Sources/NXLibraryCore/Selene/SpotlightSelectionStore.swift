import Foundation
import Combine

/// Dedicated observable store for Spotlight row selection and page focus.
/// Observed by Spotlight so cursor moves do not broadcast `AppViewModel.objectWillChange`.
public final class SpotlightSelectionStore: ObservableObject {
    @Published public var state: SpotlightState

    public init(state: SpotlightState = SpotlightState()) {
        self.state = state
    }

    public func mutate(_ change: (inout SpotlightState) -> Void) {
        var next = state
        change(&next)
        if next != state {
            state = next
        }
    }
}
