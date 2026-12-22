import Foundation
import Combine

/// Dedicated observable store for live Switch porting progress.
/// Observed only by the porting tile look and ETA subviews so build events do not broadcast `AppViewModel.objectWillChange`.
public final class PortingProgressStore: ObservableObject {
    @Published public private(set) var progress: PortingProgress?

    public init(progress: PortingProgress? = nil) {
        self.progress = progress
    }

    public func begin() {
        progress = PortingProgress()
    }

    public func apply(_ event: BuildEvent) {
        guard var current = progress else { return }
        current.apply(event)
        if current != progress {
            progress = current
        }
    }

    public func finish(success: Bool) {
        guard var current = progress else { return }
        current.finish(success: success)
        if current != progress {
            progress = current
        }
    }

    public func reset() {
        if progress != nil {
            progress = nil
        }
    }
}
