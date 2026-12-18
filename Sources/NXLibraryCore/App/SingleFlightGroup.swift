import Foundation

/// Waiter-tracked request coalescing meant to be stored directly inside an actor so every
/// mutation runs synchronously on the owning actor with no extra actor hops.
public struct SingleFlightGroup<Key: Hashable & Sendable, Value: Sendable, Failure: Error>: Sendable {
    public struct Handle: Sendable {
        public let key: Key
        public let flightID: UUID
        public let waiterID: UUID
        public let task: Task<Value, Failure>

        fileprivate static func invokeRelease<Owner: Actor>(
            on owner: isolated Owner,
            handle: Self,
            release: @Sendable (isolated Owner, Self) -> Void
        ) {
            release(owner, handle)
        }
    }

    private struct Flight: Sendable {
        let id: UUID
        let task: Task<Value, Failure>
        var waiters: Set<UUID>
    }

    private var flights: [Key: Flight] = [:]

    public init() {}

    public var count: Int { flights.count }

    public func contains(_ key: Key) -> Bool {
        flights[key] != nil
    }

    /// Joins an active flight for `key`, or starts a new one via `makeTask` unless
    /// `maxConcurrent` is reached. Joining an existing flight is always allowed.
    public mutating func joinOrStart(
        for key: Key,
        maxConcurrent: Int? = nil,
        makeTask: () -> Task<Value, Failure>
    ) -> Handle? {
        let waiterID = UUID()
        if var existing = flights[key] {
            existing.waiters.insert(waiterID)
            flights[key] = existing
            return Handle(key: key, flightID: existing.id, waiterID: waiterID, task: existing.task)
        }
        if let maxConcurrent, flights.count >= maxConcurrent {
            return nil
        }
        let flightID = UUID()
        let task = makeTask()
        flights[key] = Flight(id: flightID, task: task, waiters: [waiterID])
        return Handle(key: key, flightID: flightID, waiterID: waiterID, task: task)
    }

    /// Removes `waiterID` from the matching flight. Cancels the underlying task, removes the
    /// flight entry, and returns `true` when the last waiter leaves.
    @discardableResult
    public mutating func release(key: Key, flightID: UUID, waiterID: UUID) -> Bool {
        guard var flight = flights[key], flight.id == flightID else { return false }
        guard flight.waiters.remove(waiterID) != nil else { return false }
        if flight.waiters.isEmpty {
            flight.task.cancel()
            flights.removeValue(forKey: key)
            return true
        }
        flights[key] = flight
        return false
    }

    /// Convenience overload releasing the flight and waiter identified by `handle`.
    @discardableResult
    public mutating func release(_ handle: Handle) -> Bool {
        release(key: handle.key, flightID: handle.flightID, waiterID: handle.waiterID)
    }

    /// Cancels every active flight and clears the map.
    public mutating func cancelAll() {
        let active = flights.values
        flights.removeAll()
        for flight in active {
            flight.task.cancel()
        }
    }
}

public extension SingleFlightGroup.Handle where Failure == Never {
    /// Awaits the flight task on `owner`, releasing the waiter in `defer` and on cancellation.
    func awaitValue<Owner: Actor>(
        on owner: isolated Owner,
        cancelledValue: Value,
        release: @escaping @Sendable (isolated Owner, Self) -> Void
    ) async -> Value {
        await withTaskCancellationHandler(operation: {
            defer { release(owner, self) }
            let value = await task.value
            return Task.isCancelled ? cancelledValue : value
        }, onCancel: {
            Task { await Self.invokeRelease(on: owner, handle: self, release: release) }
        })
    }
}

public extension SingleFlightGroup.Handle where Failure == Error {
    /// Awaits the throwing flight task on `owner`, releasing the waiter in `defer` and on cancellation.
    func awaitValue<Owner: Actor>(
        on owner: isolated Owner,
        release: @escaping @Sendable (isolated Owner, Self) -> Void
    ) async throws -> Value {
        try await withTaskCancellationHandler(operation: {
            defer { release(owner, self) }
            let value = try await task.value
            try Task.checkCancellation()
            return value
        }, onCancel: {
            Task { await Self.invokeRelease(on: owner, handle: self, release: release) }
        })
    }
}
