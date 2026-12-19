#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Outcome of a single child process owned by `OwnedDownloadProcess`.
public struct OwnedProcessResult: Sendable, Equatable {
    public let terminationStatus: Int32
    public let wasStopped: Bool

    public init(terminationStatus: Int32, wasStopped: Bool) {
        self.terminationStatus = terminationStatus
        self.wasStopped = wasStopped
    }
}

/// Runs and owns a single child `Foundation.Process`, streaming combined stdout/stderr lines
/// and providing confirmed termination (`SIGTERM`, then `SIGKILL` after a grace period) targeting
/// strictly the owned child process handle — never scanning `/bin/ps` or signalling unrelated processes.
public final class OwnedDownloadProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopRequested = false
    private var reaped = false
    private var exited = false
    private var escalationScheduled = false
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// PID of the owned child process while it is running and unreaped.
    public var processIdentifier: Int32? {
        lock.lock()
        defer { lock.unlock() }
        guard !reaped, let proc = process else { return nil }
        return proc.processIdentifier
    }

    public var isStopRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }

    /// Launches the owned child process, streams output lines, and returns only after `waitUntilExit()`
    /// has reaped the child process.
    public func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> OwnedProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                self.runBlocking(
                    executableURL: executableURL,
                    arguments: arguments,
                    environment: environment,
                    currentDirectoryURL: currentDirectoryURL,
                    onLine: onLine,
                    continuation: continuation
                )
            }
        }
    }

    private func runBlocking(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]?,
        currentDirectoryURL: URL?,
        onLine: (@Sendable (String) -> Void)?,
        continuation: CheckedContinuation<OwnedProcessResult, Error>
    ) {
        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        if let currentDirectoryURL { proc.currentDirectoryURL = currentDirectoryURL }
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        lock.lock()
        if stopRequested {
            reaped = true
            exited = true
            let waiters = exitWaiters
            exitWaiters.removeAll()
            lock.unlock()
            waiters.forEach { $0.resume() }
            continuation.resume(throwing: CancellationError())
            return
        }
        process = proc
        lock.unlock()

        do {
            try proc.run()
        } catch {
            lock.lock()
            process = nil
            reaped = true
            exited = true
            let waiters = exitWaiters
            exitWaiters.removeAll()
            lock.unlock()
            waiters.forEach { $0.resume() }
            continuation.resume(throwing: error)
            return
        }

        // If a stop arrived between releasing the lock and `proc.run()` returning, terminate now.
        lock.lock()
        let stopAlreadyRequested = stopRequested
        lock.unlock()
        if stopAlreadyRequested, proc.isRunning {
            proc.terminate()
            scheduleKillEscalation(gracePeriod: 2.0)
        }

        let handle = pipe.fileHandleForReading
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.prefix(upTo: nl)
                buffer.removeSubrange(...nl)
                let text = String(decoding: lineData, as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
                onLine?(text)
            }
        }
        if !buffer.isEmpty {
            let text = String(decoding: buffer, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            onLine?(text)
        }

        proc.waitUntilExit()
        let status = proc.terminationStatus

        lock.lock()
        let wasStopped = stopRequested
        process = nil
        reaped = true
        exited = true
        let waiters = exitWaiters
        exitWaiters.removeAll()
        lock.unlock()

        waiters.forEach { $0.resume() }
        continuation.resume(returning: OwnedProcessResult(terminationStatus: status, wasStopped: wasStopped))
    }

    /// Requests termination of strictly the owned child process (`SIGTERM`, then `SIGKILL` after `gracePeriod`
    /// if still running and unreaped). Does not scan the process table or affect unrelated processes.
    public func requestStop(gracePeriod: TimeInterval = 2.0) {
        lock.lock()
        stopRequested = true
        if exited || reaped {
            lock.unlock()
            return
        }
        let proc = process
        lock.unlock()

        if let proc, proc.isRunning {
            proc.terminate()
            scheduleKillEscalation(gracePeriod: gracePeriod)
        }
    }

    /// Synchronously terminates strictly the owned child process for `NSApplication.willTerminateNotification`.
    public func terminateSynchronously(gracePeriod: TimeInterval = 2.0) {
        lock.lock()
        stopRequested = true
        if exited || reaped {
            lock.unlock()
            return
        }
        let proc = process
        lock.unlock()

        guard let proc, proc.isRunning else { return }
        proc.terminate()
        let deadline = Date().addingTimeInterval(max(0.1, gracePeriod))
        while Date() < deadline, proc.isRunning {
            usleep(50_000)
        }

        lock.lock()
        let canKill = !reaped && process === proc && proc.isRunning
        let pid = canKill ? proc.processIdentifier : 0
        lock.unlock()

        if canKill, pid > 0 {
            kill(pid, SIGKILL)
            let killDeadline = Date().addingTimeInterval(0.5)
            while Date() < killDeadline, proc.isRunning {
                usleep(25_000)
            }
        }
    }

    /// Suspends until the owned child process has exited and been reaped.
    public func waitForExit() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if exited {
                lock.unlock()
                continuation.resume()
                return
            }
            exitWaiters.append(continuation)
            lock.unlock()
        }
    }

    private func scheduleKillEscalation(gracePeriod: TimeInterval) {
        lock.lock()
        if escalationScheduled || reaped || exited {
            lock.unlock()
            return
        }
        escalationScheduled = true
        lock.unlock()

        let delay = max(0.05, gracePeriod)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            // Because `reaped` is only set after `proc.waitUntilExit()` finishes, the OS cannot
            // have recycled `proc.processIdentifier` while `!reaped && proc.isRunning`.
            let pid: Int32? = (!self.reaped && !self.exited && self.process?.isRunning == true)
                ? self.process?.processIdentifier
                : nil
            self.lock.unlock()

            if let pid, pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }
}
