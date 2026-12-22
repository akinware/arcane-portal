import Foundation

/// Paging for the full-screen screenshot viewer. Left/Right stop at the ends
/// (no wraparound), like Selene's captures player.
public struct ScreenshotViewerState: Equatable {
    public let count: Int
    public private(set) var index: Int
    public private(set) var retryRevision: UInt64 = 0

    /// `start` is clamped into `0..<count` (0 when there are no screenshots).
    public init(count: Int, start: Int = 0) {
        self.count = max(0, count)
        self.index = Self.clamp(start, count: max(0, count))
    }

    public static func clamp(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index, 0), count - 1)
    }

    /// "3 / 6", 1-based; empty when there is nothing to show.
    public var label: String { count > 0 ? "\(index + 1) / \(count)" : "" }

    /// Moves by `delta`, stopping at the ends. Returns whether the index changed.
    @discardableResult
    public mutating func move(by delta: Int) -> Bool {
        let next = Self.clamp(index + delta, count: count)
        guard next != index else { return false }
        index = next
        return true
    }

    /// Host requests a retry; the viewer only acts when its selected image has failed.
    public mutating func requestRetry() { retryRevision &+= 1 }

    @discardableResult public mutating func next() -> Bool { move(by: 1) }
    @discardableResult public mutating func previous() -> Bool { move(by: -1) }
}

/// Tracks one selected screenshot request and its neighbour prefetches. A retry or selection change invalidates
/// the prior request, so its late completions cannot alter the current view or mark an unrelated image failed.
public struct ScreenshotLoadTracker {
    public struct Request: Equatable {
        public let index: Int
        fileprivate let generation: UInt64
    }

    public enum Presentation: Equatable {
        case loading(previous: Int?)
        case ready
        case failed
    }

    private var generation: UInt64 = 0
    private var active: Request?
    public private(set) var failed: Set<Int> = []

    public init() {}

    public mutating func begin(index: Int) -> Request {
        generation &+= 1
        let request = Request(index: index, generation: generation)
        active = request
        return request
    }

    public func accepts(_ request: Request, for index: Int? = nil, cancelled: Bool) -> Bool {
        guard !cancelled, active == request else { return false }
        guard let index else { return true }
        return index == request.index || index == request.index + 1 || index == request.index - 1
    }

    public func presentation(index: Int, shown: Int?) -> Presentation {
        if failed.contains(index) { return .failed }
        return shown == index ? .ready : .loading(previous: shown)
    }

    @discardableResult
    public mutating func recordFailure(index: Int, for request: Request, cancelled: Bool) -> Bool {
        guard accepts(request, for: index, cancelled: cancelled) else { return false }
        failed.insert(index)
        return true
    }

    /// Retry only the selected failed image. Invalidating first also rejects an older neighbour completion while
    /// SwiftUI is replacing the task. Repeated retry presses do nothing until the new request actually fails.
    @discardableResult
    public mutating func retry(index: Int) -> Bool {
        guard active?.index == index, failed.remove(index) != nil else { return false }
        active = nil
        return true
    }
}
