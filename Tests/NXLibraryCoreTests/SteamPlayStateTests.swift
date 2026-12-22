import Foundation
import os
import XCTest
@testable import NXLibraryCore

final class SteamPlayStateTests: XCTestCase {
    private let app = CatalogNativeApplication(NativeMacApplication(
        url: URL(fileURLWithPath: "/Steam/steamapps/common/Game/Game.app"),
        executableURL: URL(fileURLWithPath: "/Steam/steamapps/common/Game/Game.app/Contents/MacOS/Game"),
        bundleIdentifier: "com.example.game", name: "Game", architectures: [.arm64], isDeclaredGame: true, fileObservations: []))
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var game: NativeProcessObservation {
        .init(pid: 42, bundleURL: app.url, executableURL: app.executableURL)
    }
    private let steamClient = NativeProcessObservation(pid: 7, bundleURL: URL(fileURLWithPath: "/Applications/Steam.app"),
                                                       executableURL: URL(fileURLWithPath: "/Applications/Steam.app/Contents/MacOS/steam_osx"))

    func testAnInstallationReachedThroughASymlinkMatchesTheRunningApp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Drive/common/Game")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Game.app/Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: real.appendingPathComponent("Game.app/Contents/MacOS/Game"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("steamapps"), withDestinationURL: root.appendingPathComponent("Drive"))
        let linked = root.appendingPathComponent("steamapps/common/Game/Game.app")
        let installed = CatalogNativeApplication(NativeMacApplication(
            url: linked, executableURL: linked.appendingPathComponent("Contents/MacOS/Game"),
            bundleIdentifier: "com.example.game", name: "Game", architectures: [.arm64], isDeclaredGame: true, fileObservations: []))
        // The system names the real path; the caller hands it over in canonical form.
        let running = NativeProcessObservation(pid: 42, bundleURL: real.appendingPathComponent("Game.app"),
                                               executableURL: real.appendingPathComponent("Game.app/Contents/MacOS/Game")).canonical()
        var state = SteamPlayState()
        XCTAssertEqual(state.observe([running], application: installed, now: t0), .started(pid: 42))
        XCTAssertNil(state.observe([running], application: installed, now: t0.addingTimeInterval(30)), "still the same game")
    }

    func testHandOffStartsNoSessionUntilTheGameItselfRuns() {
        var state = SteamPlayState()
        XCTAssertEqual(state.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0),
                       .handOff(URL(string: "steam://run/570")!, generation: 1))
        state.handoffFinished(accepted: true, generation: 1)
        XCTAssertNil(state.observe([steamClient], application: app, now: t0.addingTimeInterval(5)), "Steam alone is not the game")
        XCTAssertEqual(state.phase, .starting(since: t0))
        XCTAssertEqual(state.observe([steamClient, game], application: app, now: t0.addingTimeInterval(20)), .started(pid: 42))
        XCTAssertEqual(state.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0), .resume(pid: 42))
        // The game quits while Steam stays open: the session ends.
        XCTAssertEqual(state.observe([steamClient], application: app, now: t0.addingTimeInterval(600)), .ended(pid: 42))
        XCTAssertEqual(state.phase, .idle)
    }

    func testDuplicatePlayAndLateAnswersChangeNothing() {
        var state = SteamPlayState()
        _ = state.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
        XCTAssertEqual(state.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0), .wait)
        state.cancel()
        _ = state.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
        state.handoffFinished(accepted: false, generation: 1)   // the cancelled request's answer
        XCTAssertEqual(state.phase, .starting(since: t0))
        state.handoffFinished(accepted: false, generation: state.generation)
        XCTAssertEqual(state.phase, .failed(.handoffRejected))
    }

    func testRefusalsAndTimeoutNeverStartASession() {
        var state = SteamPlayState()
        XCTAssertEqual(state.requestPlay(target: nil, clientAvailable: true, now: t0), .refuse(.unavailable))
        XCTAssertEqual(state.requestPlay(target: .nxnative(appURL: app.url), clientAvailable: true, now: t0), .refuse(.unavailable))
        XCTAssertEqual(state.requestPlay(target: .steam(appID: 0), clientAvailable: true, now: t0), .refuse(.unavailable))
        XCTAssertEqual(state.requestPlay(target: .steam(appID: 570), clientAvailable: false, now: t0), .refuse(.clientMissing))
        _ = state.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
        XCTAssertNil(state.observe([], application: app, now: t0.addingTimeInterval(SteamPlayState.startDeadline + 1)))
        XCTAssertEqual(state.phase, .failed(.notStarted))
        // A game that appears later (an update finished) is still followed.
        XCTAssertEqual(state.observe([game], application: app, now: t0.addingTimeInterval(900)), .started(pid: 42))
    }

    func testOnlyThisInstallationsAppMatches() {
        let otherCopy = NativeProcessObservation(pid: 3, bundleURL: URL(fileURLWithPath: "/Volumes/Ext/Game.app"),
                                                 executableURL: URL(fileURLWithPath: "/Volumes/Ext/Game.app/Contents/MacOS/Game"))
        let helper = NativeProcessObservation(pid: 4, bundleURL: app.url,
                                              executableURL: app.url.appendingPathComponent("Contents/MacOS/CrashReporter"))
        let withoutExecutable = NativeProcessObservation(pid: 1, bundleURL: app.url, executableURL: nil)
        for (process, expected) in [(game, SteamPlayState.Change.started(pid: 42)),
                                    (withoutExecutable, .started(pid: 1)), (steamClient, nil),
                                    (otherCopy, nil), (helper, nil)] {
            var state = SteamPlayState()
            XCTAssertEqual(state.observe([process], application: app, now: t0), expected)
        }
        XCTAssertNil(SteamPlayState.launchURL(appID: 0))
    }

    func testAGameAlreadyRunningIsFollowedWithoutAPlay() {
        var state = SteamPlayState()
        XCTAssertEqual(state.observe([game], application: app, now: t0), .started(pid: 42))
        // The same pid reused by another program is not mistaken for the game.
        XCTAssertEqual(state.observe([.init(pid: 42, bundleURL: steamClient.bundleURL, executableURL: steamClient.executableURL)],
                                     application: app, now: t0), .ended(pid: 42))
        XCTAssertNil(state.observe([.init(pid: 42, bundleURL: steamClient.bundleURL, executableURL: steamClient.executableURL)],
                                   application: app, now: t0))
    }

    func testARunningSessionFollowsTheProcessItSawStartNotTheInstallationNow() {
        var state = SteamPlayState()
        XCTAssertEqual(state.observe([game], application: app, now: t0), .started(pid: 42))
        // The installation disappears from the catalog (a refresh): the game keeps playing.
        XCTAssertNil(state.observe([game], application: nil, now: t0.addingTimeInterval(60)))
        // The catalog now names the app at a new path: one session, not ended and started again.
        let moved = CatalogNativeApplication(NativeMacApplication(
            url: URL(fileURLWithPath: "/Volumes/Games/Game.app"),
            executableURL: URL(fileURLWithPath: "/Volumes/Games/Game.app/Contents/MacOS/Game"),
            bundleIdentifier: "com.example.game", name: "Game", architectures: [.arm64], isDeclaredGame: true, fileObservations: []))
        XCTAssertNil(state.observe([game], application: moved, now: t0.addingTimeInterval(120)))
        XCTAssertEqual(state.phase, .running(pid: 42))
        // With no installation to compare, the pid reused by another program still ends it.
        XCTAssertEqual(state.observe([steamClient, .init(pid: 42, bundleURL: steamClient.bundleURL, executableURL: nil)],
                                     application: nil, now: t0.addingTimeInterval(180)), .ended(pid: 42))
    }

    // MARK: - Indexed observation, caching, concurrency, regression & benchmark

    private nonisolated static func currentThreadIsMain() -> Bool {
        Thread.isMainThread
    }

    private actor ScanGate {
        private var startCount = 0
        private var startWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseCredits = 0

        func enterScan() async {
            startCount += 1
            let current = startCount
            let pending = startWaiters
            startWaiters.removeAll(keepingCapacity: true)
            for waiter in pending {
                if current >= waiter.target {
                    waiter.continuation.resume()
                } else {
                    startWaiters.append(waiter)
                }
            }
            if releaseCredits > 0 {
                releaseCredits -= 1
                return
            }
            await withCheckedContinuation { continuation in
                releaseWaiters.append(continuation)
            }
        }

        func waitForStarts(_ count: Int) async {
            if startCount >= count { return }
            await withCheckedContinuation { continuation in
                if startCount >= count {
                    continuation.resume()
                } else {
                    startWaiters.append((target: count, continuation: continuation))
                }
            }
        }

        func releaseNext() {
            if !releaseWaiters.isEmpty {
                releaseWaiters.removeFirst().resume()
            } else {
                releaseCredits += 1
            }
        }
    }

    private struct SnapshotInput: Sendable {
        let rawProcesses: [NativeProcessObservation]
        let rawTargets: [UUID: SteamPlayRawTarget]
        let cache: SteamPlayResolutionCache
    }

    func testIndexedObserveMatchesArrayObserveAcrossAllScenarios() throws {
        // 1. Symlink matching
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Drive/common/Game")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Game.app/Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: real.appendingPathComponent("Game.app/Contents/MacOS/Game"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("steamapps"), withDestinationURL: root.appendingPathComponent("Drive"))
        let linked = root.appendingPathComponent("steamapps/common/Game/Game.app")
        let installed = CatalogNativeApplication(NativeMacApplication(
            url: linked, executableURL: linked.appendingPathComponent("Contents/MacOS/Game"),
            bundleIdentifier: "com.example.game", name: "Game", architectures: [.arm64], isDeclaredGame: true, fileObservations: []))
        let running = NativeProcessObservation(pid: 42, bundleURL: real.appendingPathComponent("Game.app"),
                                               executableURL: real.appendingPathComponent("Game.app/Contents/MacOS/Game")).canonical()

        do {
            var arrayState = SteamPlayState()
            var indexedState = SteamPlayState()
            let index = SteamProcessIndex(canonicalProcesses: [running])
            let target = SteamPlayTarget(resolving: installed)
            XCTAssertEqual(indexedState.observe(index, target: target, now: t0),
                           arrayState.observe([running], application: installed, now: t0))
            XCTAssertEqual(indexedState, arrayState)
            XCTAssertEqual(indexedState.observe(index, target: target, now: t0.addingTimeInterval(30)),
                           arrayState.observe([running], application: installed, now: t0.addingTimeInterval(30)))
            XCTAssertEqual(indexedState, arrayState)
        }

        // 2. Hand-off lifecycle (waiting -> started -> ended)
        do {
            var arrayState = SteamPlayState()
            var indexedState = SteamPlayState()
            _ = arrayState.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
            _ = indexedState.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
            arrayState.handoffFinished(accepted: true, generation: 1)
            indexedState.handoffFinished(accepted: true, generation: 1)
            let target = SteamPlayTarget(resolving: app)

            let steps: [([NativeProcessObservation], TimeInterval)] = [
                ([steamClient], 5),
                ([steamClient, game], 20),
                ([steamClient], 600),
            ]
            for (procs, dt) in steps {
                let date = t0.addingTimeInterval(dt)
                let arrayChange = arrayState.observe(procs, application: app, now: date)
                let indexedChange = indexedState.observe(SteamProcessIndex(canonicalProcesses: procs), target: target, now: date)
                XCTAssertEqual(indexedChange, arrayChange)
                XCTAssertEqual(indexedState, arrayState)
            }
        }

        // 3. Timeout and late start
        do {
            var arrayState = SteamPlayState()
            var indexedState = SteamPlayState()
            _ = arrayState.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
            _ = indexedState.requestPlay(target: .steam(appID: 570), clientAvailable: true, now: t0)
            let target = SteamPlayTarget(resolving: app)
            let expired = t0.addingTimeInterval(SteamPlayState.startDeadline + 1)
            XCTAssertEqual(indexedState.observe(SteamProcessIndex(canonicalProcesses: []), target: target, now: expired),
                           arrayState.observe([], application: app, now: expired))
            XCTAssertEqual(indexedState, arrayState)
            XCTAssertEqual(indexedState.observe(SteamProcessIndex(canonicalProcesses: [game]), target: target, now: t0.addingTimeInterval(900)),
                           arrayState.observe([game], application: app, now: t0.addingTimeInterval(900)))
            XCTAssertEqual(indexedState, arrayState)
        }

        // 4. Installation matching, PID reuse, and running session surviving catalog removal/move
        do {
            let moved = CatalogNativeApplication(NativeMacApplication(
                url: URL(fileURLWithPath: "/Volumes/Games/Game.app"),
                executableURL: URL(fileURLWithPath: "/Volumes/Games/Game.app/Contents/MacOS/Game"),
                bundleIdentifier: "com.example.game", name: "Game", architectures: [.arm64], isDeclaredGame: true, fileObservations: []))
            var arrayState = SteamPlayState()
            var indexedState = SteamPlayState()
            let appTarget = SteamPlayTarget(resolving: app)
            let movedTarget = SteamPlayTarget(resolving: moved)

            XCTAssertEqual(indexedState.observe(SteamProcessIndex(canonicalProcesses: [game]), target: appTarget, now: t0),
                           arrayState.observe([game], application: app, now: t0))
            XCTAssertEqual(indexedState.observe(SteamProcessIndex(canonicalProcesses: [game]), target: nil, now: t0.addingTimeInterval(60)),
                           arrayState.observe([game], application: nil, now: t0.addingTimeInterval(60)))
            XCTAssertEqual(indexedState.observe(SteamProcessIndex(canonicalProcesses: [game]), target: movedTarget, now: t0.addingTimeInterval(120)),
                           arrayState.observe([game], application: moved, now: t0.addingTimeInterval(120)))
            let reused = [steamClient, NativeProcessObservation(pid: 42, bundleURL: steamClient.bundleURL, executableURL: nil)]
            XCTAssertEqual(indexedState.observe(SteamProcessIndex(canonicalProcesses: reused), target: nil, now: t0.addingTimeInterval(180)),
                           arrayState.observe(reused, application: nil, now: t0.addingTimeInterval(180)))
            XCTAssertEqual(indexedState, arrayState)
        }
    }

    func testSteamProcessIndexLookupsMultipleProcessesNilExecutableAndPIDReuse() {
        let helper = NativeProcessObservation(
            pid: 41,
            bundleURL: app.url,
            executableURL: app.url.appendingPathComponent("Contents/MacOS/CrashReporter")
        )
        let withoutExecutable = NativeProcessObservation(pid: 43, bundleURL: app.url, executableURL: nil)
        let index = SteamProcessIndex(canonicalProcesses: [steamClient, helper, game, withoutExecutable])

        // O(1) PID lookup
        XCTAssertEqual(index.process(forPID: 7), steamClient)
        XCTAssertEqual(index.process(forPID: 42), game)
        XCTAssertNil(index.process(forPID: 999))

        // O(1) bundle-path lookup preserves observation order for multiple processes sharing a bundle
        let bundlePath = app.url.standardizedFileURL.path
        XCTAssertEqual(index.candidates(forBundlePath: bundlePath), [helper, game, withoutExecutable])
        XCTAssertTrue(index.candidates(forBundlePath: "/Applications/Missing.app").isEmpty)

        // Skips helper in the same bundle and matches the game executable
        let target = SteamPlayTarget(bundlePath: app.url.standardizedFileURL.path,
                                     executablePath: app.executableURL.standardizedFileURL.path)
        XCTAssertEqual(index.firstMatch(for: target), game)

        // Matches process with nil executableURL when bundle path matches
        let nilExecIndex = SteamProcessIndex(canonicalProcesses: [steamClient, helper, withoutExecutable])
        XCTAssertEqual(nilExecIndex.firstMatch(for: target), withoutExecutable)

        // PID reuse rejection (both different bundle and nil bundleURL)
        var state = SteamPlayState()
        XCTAssertEqual(state.observe(index, target: target, now: t0), .started(pid: 42))
        let reusedByOtherApp = SteamProcessIndex(canonicalProcesses: [
            NativeProcessObservation(pid: 42, bundleURL: steamClient.bundleURL, executableURL: steamClient.executableURL),
        ])
        XCTAssertEqual(state.observe(reusedByOtherApp, target: target, now: t0.addingTimeInterval(10)), .ended(pid: 42))
        XCTAssertEqual(state.phase, .idle)

        XCTAssertEqual(state.observe(index, target: target, now: t0.addingTimeInterval(20)), .started(pid: 42))
        let reusedWithNilBundle = SteamProcessIndex(canonicalProcesses: [
            NativeProcessObservation(pid: 42, bundleURL: nil, executableURL: nil),
        ])
        XCTAssertEqual(state.observe(reusedWithNilBundle, target: target, now: t0.addingTimeInterval(30)), .ended(pid: 42))
        XCTAssertEqual(state.phase, .idle)

        // Same-bundle helper executable reusing the PID must also end the session
        XCTAssertEqual(state.observe(index, target: target, now: t0.addingTimeInterval(40)), .started(pid: 42))
        let reusedByHelper = SteamProcessIndex(canonicalProcesses: [
            NativeProcessObservation(
                pid: 42,
                bundleURL: app.url,
                executableURL: app.url.appendingPathComponent("Contents/MacOS/CrashReporter")
            ),
        ])
        XCTAssertEqual(state.observe(reusedByHelper, target: target, now: t0.addingTimeInterval(50)), .ended(pid: 42))
        XCTAssertEqual(state.phase, .idle)
    }

    func testPlayFastPathRejectsRecycledPIDAndResumesOnlyMatchingIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Drive/common/Game")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Game.app/Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: real.appendingPathComponent("Game.app/Contents/MacOS/Game"))
        try Data().write(to: real.appendingPathComponent("Game.app/Contents/MacOS/CrashReporter"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("steamapps"), withDestinationURL: root.appendingPathComponent("Drive"))

        let gameID = UUID()
        let linkedBundle = root.appendingPathComponent("steamapps/common/Game/Game.app")
        let linkedExec = linkedBundle.appendingPathComponent("Contents/MacOS/Game")
        let realBundle = real.appendingPathComponent("Game.app")
        let realExec = realBundle.appendingPathComponent("Contents/MacOS/Game")
        let rawGameProc = NativeProcessObservation(pid: 42, bundleURL: realBundle, executableURL: realExec)
        let rawTarget = SteamPlayRawTarget(gameID: gameID, bundleURL: linkedBundle, executableURL: linkedExec)

        let snapshot = SteamPlayResolutionCache().resolve(
            rawProcesses: [steamClient, rawGameProc],
            rawTargets: [gameID: rawTarget]
        )
        let cache = snapshot.cache
        let target = try XCTUnwrap(snapshot.targets[gameID])
        let launchTarget = CatalogLaunchTarget.steam(appID: 570)

        var state = SteamPlayState()
        XCTAssertEqual(state.observe(snapshot.processIndex, target: target, now: t0), .started(pid: 42))

        // 1. Matching live process: cache hit (0 canonicalizations) keeps session alive and Play resumes PID 42.
        var canonicalCalls = 0
        let countingCanonical: (URL) -> URL = { url in
            canonicalCalls += 1
            return SteamPlayState.canonical(url)
        }
        let sameProcess = cache.canonicalProcess(for: rawGameProc, canonicalize: countingCanonical)
        XCTAssertEqual(canonicalCalls, 0, "unchanged running PID must reuse cached canonical paths on Play")
        XCTAssertNil(state.reconcileRunningProcess(sameProcess, now: t0.addingTimeInterval(5)))
        XCTAssertEqual(state.requestPlay(target: launchTarget, clientAvailable: true, now: t0.addingTimeInterval(5)),
                       .resume(pid: 42))

        // 2. Recycled PID belonging to a live unrelated app: must end session and hand off a fresh launch, NOT .resume.
        canonicalCalls = 0
        let recycledUnrelated = NativeProcessObservation(
            pid: 42,
            bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"),
            executableURL: URL(fileURLWithPath: "/Applications/Safari.app/Contents/MacOS/Safari")
        )
        let canonicalUnrelated = cache.canonicalProcess(for: recycledUnrelated, canonicalize: countingCanonical)
        XCTAssertGreaterThan(canonicalCalls, 0, "recycled PID with different raw URLs must canonicalize that single process")
        XCTAssertEqual(state.reconcileRunningProcess(canonicalUnrelated, now: t0.addingTimeInterval(10)), .ended(pid: 42))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.requestPlay(target: launchTarget, clientAvailable: true, now: t0.addingTimeInterval(10)),
                       .handOff(URL(string: "steam://run/570")!, generation: 1))

        // 3. Recycled PID belonging to a different executable inside the same bundle: must also end session, NOT .resume.
        XCTAssertEqual(state.observe(snapshot.processIndex, target: target, now: t0.addingTimeInterval(20)), .started(pid: 42))
        let recycledHelper = NativeProcessObservation(
            pid: 42,
            bundleURL: realBundle,
            executableURL: realBundle.appendingPathComponent("Contents/MacOS/CrashReporter")
        )
        let canonicalHelper = cache.canonicalProcess(for: recycledHelper)
        XCTAssertEqual(state.reconcileRunningProcess(canonicalHelper, now: t0.addingTimeInterval(25)), .ended(pid: 42))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(state.requestPlay(target: launchTarget, clientAvailable: true, now: t0.addingTimeInterval(25)),
                       .handOff(URL(string: "steam://run/570")!, generation: 2))

        // 4. Recycled PID with nil bundleURL or terminated process (nil): must end session and hand off, NOT .resume.
        XCTAssertEqual(state.observe(snapshot.processIndex, target: target, now: t0.addingTimeInterval(30)), .started(pid: 42))
        let recycledNilBundle = cache.canonicalProcess(for: NativeProcessObservation(pid: 42, bundleURL: nil, executableURL: nil))
        XCTAssertEqual(state.reconcileRunningProcess(recycledNilBundle, now: t0.addingTimeInterval(35)), .ended(pid: 42))
        XCTAssertEqual(state.requestPlay(target: launchTarget, clientAvailable: true, now: t0.addingTimeInterval(35)),
                       .handOff(URL(string: "steam://run/570")!, generation: 3))

        XCTAssertEqual(state.observe(snapshot.processIndex, target: target, now: t0.addingTimeInterval(40)), .started(pid: 42))
        XCTAssertEqual(state.reconcileRunningProcess(nil, now: t0.addingTimeInterval(45)), .ended(pid: 42))
        XCTAssertEqual(state.requestPlay(target: launchTarget, clientAvailable: true, now: t0.addingTimeInterval(45)),
                       .handOff(URL(string: "steam://run/570")!, generation: 4))

        // A matching bundle cannot prove a previously known executable when the live observation lacks it.
        XCTAssertEqual(state.observe(snapshot.processIndex, target: target, now: t0.addingTimeInterval(50)), .started(pid: 42))
        let missingExecutable = cache.canonicalProcess(for: NativeProcessObservation(pid: 42, bundleURL: realBundle, executableURL: nil))
        XCTAssertEqual(state.reconcileRunningProcess(missingExecutable, now: t0.addingTimeInterval(55)), .ended(pid: 42))
        XCTAssertEqual(state.requestPlay(target: launchTarget, clientAvailable: true, now: t0.addingTimeInterval(55)),
                       .handOff(URL(string: "steam://run/570")!, generation: 5))
    }

    func testResolutionCachePreservesUnchangedEntriesAndPrunesExitedAndRemoved() {
        let gameA = UUID()
        let gameB = UUID()
        let rawTargetA = SteamPlayRawTarget(gameID: gameA, bundleURL: app.url, executableURL: app.executableURL)
        let rawTargetB = SteamPlayRawTarget(
            gameID: gameB,
            bundleURL: URL(fileURLWithPath: "/Steam/steamapps/common/Other/Other.app"),
            executableURL: URL(fileURLWithPath: "/Steam/steamapps/common/Other/Other.app/Contents/MacOS/Other")
        )
        var canonicalCalls = 0
        let countCanonical: (URL) -> URL = { url in
            canonicalCalls += 1
            return url.standardizedFileURL
        }

        // Cold pass resolves both processes and both targets
        let pass1 = SteamPlayResolutionCache().resolve(
            rawProcesses: [steamClient, game],
            rawTargets: [gameA: rawTargetA, gameB: rawTargetB],
            canonicalize: countCanonical
        )
        XCTAssertEqual(pass1.resolvedProcessCount, 2)
        XCTAssertEqual(pass1.resolvedTargetCount, 2)
        XCTAssertEqual(canonicalCalls, 8) // 2 URLs per process + 2 URLs per target

        // Warm pass with identical PIDs and targets performs zero canonicalizations
        canonicalCalls = 0
        let pass2 = pass1.cache.resolve(
            rawProcesses: [steamClient, game],
            rawTargets: [gameA: rawTargetA, gameB: rawTargetB],
            canonicalize: countCanonical
        )
        XCTAssertEqual(pass2.resolvedProcessCount, 0)
        XCTAssertEqual(pass2.resolvedTargetCount, 0)
        XCTAssertEqual(canonicalCalls, 0)
        XCTAssertEqual(pass2.cache, pass1.cache)

        // Pass 3: game pid 42 exits, pid 99 launches, gameB removed, gameA moves path
        canonicalCalls = 0
        let newProc = NativeProcessObservation(pid: 99, bundleURL: URL(fileURLWithPath: "/Applications/Notes.app"),
                                               executableURL: URL(fileURLWithPath: "/Applications/Notes.app/Contents/MacOS/Notes"))
        let movedTargetA = SteamPlayRawTarget(
            gameID: gameA,
            bundleURL: URL(fileURLWithPath: "/Volumes/Ext/Game.app"),
            executableURL: URL(fileURLWithPath: "/Volumes/Ext/Game.app/Contents/MacOS/Game")
        )
        let pass3 = pass2.cache.resolve(
            rawProcesses: [steamClient, newProc],
            rawTargets: [gameA: movedTargetA],
            canonicalize: countCanonical
        )
        XCTAssertEqual(pass3.resolvedProcessCount, 1, "only new pid 99 should be resolved")
        XCTAssertEqual(pass3.resolvedTargetCount, 1, "only moved gameA should be resolved")
        XCTAssertEqual(canonicalCalls, 4)
        XCTAssertNil(pass3.cache.processes[42], "exited pid 42 must be pruned")
        XCTAssertNotNil(pass3.cache.processes[7], "unchanged pid 7 must be preserved")
        XCTAssertNotNil(pass3.cache.processes[99])
        XCTAssertNil(pass3.cache.targets[gameB], "removed gameB must be pruned")
        XCTAssertEqual(pass3.targets[gameA]?.bundlePath, "/Volumes/Ext/Game.app")
    }

    func testObserveIndexedNeverCanonicalizesFilesystemAndIndexDoesNotScanAllProcesses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Drive/common/Game")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Game.app/Contents/MacOS"), withIntermediateDirectories: true)
        try Data().write(to: real.appendingPathComponent("Game.app/Contents/MacOS/Game"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("steamapps"), withDestinationURL: root.appendingPathComponent("Drive"))

        let linkedBundle = root.appendingPathComponent("steamapps/common/Game/Game.app")
        let linkedExec = linkedBundle.appendingPathComponent("Contents/MacOS/Game")
        let canonicalRunning = NativeProcessObservation(
            pid: 42,
            bundleURL: real.appendingPathComponent("Game.app"),
            executableURL: real.appendingPathComponent("Game.app/Contents/MacOS/Game")
        ).canonical()
        let index = SteamProcessIndex(canonicalProcesses: [canonicalRunning])

        // Regression check 1: passing an unresolved symlink target must NOT match because observe(_:target:now:)
        // must never call resolvingSymlinksInPath() on the filesystem.
        var state = SteamPlayState()
        let unresolvedTarget = SteamPlayTarget(bundlePath: linkedBundle.path, executablePath: linkedExec.path)
        XCTAssertNil(state.observe(index, target: unresolvedTarget, now: t0),
                     "observe(_:target:now:) must not resolve symlinks on disk")
        XCTAssertEqual(state.phase, .idle)

        // Once resolved off-main-actor via SteamPlayTarget(resolvingBundleURL:executableURL:), it matches.
        let resolvedTarget = SteamPlayTarget(resolvingBundleURL: linkedBundle, executableURL: linkedExec)
        XCTAssertEqual(state.observe(index, target: resolvedTarget, now: t0), .started(pid: 42))

        // Regression check 2: SteamProcessIndex indexes by bundle path & PID directly rather than scanning all processes.
        var manyProcesses: [NativeProcessObservation] = []
        manyProcesses.reserveCapacity(5_001)
        for i in 0..<5_000 {
            let pid = Int32(10_000 + i)
            let url = URL(fileURLWithPath: "/Applications/Unrelated\(i).app")
            manyProcesses.append(NativeProcessObservation(pid: pid, bundleURL: url, executableURL: url.appendingPathComponent("Contents/MacOS/App")))
        }
        manyProcesses.append(canonicalRunning)
        let largeIndex = SteamProcessIndex(canonicalProcesses: manyProcesses)
        XCTAssertEqual(largeIndex.count, 5_001)
        XCTAssertEqual(largeIndex.candidates(forBundlePath: resolvedTarget.bundlePath), [canonicalRunning],
                       "bundle-path bucket must isolate only processes sharing that bundle")
        XCTAssertEqual(largeIndex.process(forPID: 42), canonicalRunning)

        var freshState = SteamPlayState()
        XCTAssertEqual(freshState.observe(largeIndex, target: resolvedTarget, now: t0), .started(pid: 42))
    }

    @MainActor
    func testCoalescedBackgroundRefreshCoalescesDiscardsAfterStopAndPreservesHeartbeat() async {
        let gate = ScanGate()
        let gameID = UUID()
        let rawTarget = SteamPlayRawTarget(gameID: gameID, bundleURL: app.url, executableURL: app.executableURL)
        var currentProcesses: [NativeProcessObservation] = [steamClient, game]
        var cache = SteamPlayResolutionCache()
        var states: [UUID: SteamPlayState] = [:]
        var pendingHeartbeat = false
        var heartbeatDeliveries: [UUID] = []
        let workRanOffMainThread = OSAllocatedUnfairLock(initialState: true)
        var active = true
        let now = t0

        let coordinator = CoalescedSnapshotRefresh<SnapshotInput, SteamPlayResolvedSnapshot>(
            initialRootKey: "steam-play",
            priority: .userInitiated,
            makeInput: {
                ("steam-play", SnapshotInput(rawProcesses: currentProcesses, rawTargets: [gameID: rawTarget], cache: cache))
            },
            work: { pass in
                await gate.enterScan()
                if Self.currentThreadIsMain() {
                    workRanOffMainThread.withLock { $0 = false }
                }
                return pass.input.cache.resolve(
                    rawProcesses: pass.input.rawProcesses,
                    rawTargets: pass.input.rawTargets
                )
            },
            apply: { snapshot in
                guard active else { return }
                cache = snapshot.output.cache
                let shouldHeartbeat = pendingHeartbeat
                pendingHeartbeat = false
                var state = states[gameID] ?? SteamPlayState()
                let change = state.observe(snapshot.output.processIndex, target: snapshot.output.targets[gameID], now: now)
                if change == nil, shouldHeartbeat, case .running = state.phase {
                    heartbeatDeliveries.append(gameID)
                }
                states[gameID] = state
            }
        )

        func triggerRefresh(heartbeat: Bool = false) {
            guard active else { return }
            if heartbeat { pendingHeartbeat = true }
            coordinator.request()
        }

        // Pass 1: game starts running
        triggerRefresh()
        await gate.waitForStarts(1)
        await gate.releaseNext()
        while coordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(states[gameID]?.phase, .running(pid: 42))
        XCTAssertTrue(heartbeatDeliveries.isEmpty)
        XCTAssertTrue(workRanOffMainThread.withLock { $0 })

        // Heartbeat pass starts, then 4 non-heartbeat app notifications coalesce on top of it:
        // pass 2 is superseded, pass 3 runs and MUST still deliver the pending heartbeat.
        triggerRefresh(heartbeat: true)
        await gate.waitForStarts(2)
        for i in 0..<4 {
            currentProcesses = [
                steamClient,
                game,
                NativeProcessObservation(pid: Int32(200 + i), bundleURL: URL(fileURLWithPath: "/Applications/App\(i).app"), executableURL: nil),
            ]
            triggerRefresh(heartbeat: false)
        }
        XCTAssertTrue(coordinator.isRerunPending)
        await gate.releaseNext() // finishes pass 2 (discarded as stale)
        await gate.waitForStarts(3)
        await gate.releaseNext() // finishes pass 3 (applied with preserved heartbeat)
        while coordinator.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(coordinator.startedScans, 3)
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 1)
        XCTAssertEqual(heartbeatDeliveries, [gameID], "coalesced non-heartbeat refreshes must not drop a pending heartbeat")
        XCTAssertFalse(pendingHeartbeat)

        // Simulate stop() while a background pass is in flight: late snapshot must be discarded.
        currentProcesses = [steamClient] // would end the running session if mistakenly applied
        triggerRefresh(heartbeat: true)
        await gate.waitForStarts(4)
        active = false
        pendingHeartbeat = false
        cache = SteamPlayResolutionCache()
        states = [:]
        coordinator.cancel()

        await gate.releaseNext()
        while coordinator.completedScans < 4 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(coordinator.discardedStaleSnapshots, 2)
        XCTAssertTrue(states.isEmpty, "stale snapshot after stop() must be discarded")
        XCTAssertTrue(cache.processes.isEmpty, "stale snapshot after stop() must not repopulate cache")
        XCTAssertEqual(heartbeatDeliveries, [gameID])
    }

    @MainActor
    func testBenchmark200Games200ProcessesZeroMainThreadCanonicalizationUnder2ms() async throws {
        // Warm up cooperative thread pool so cold startup does not skew timing.
        await Task.detached(priority: .userInitiated) {}.value

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Drive/common"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("steamapps"), withDestinationURL: root.appendingPathComponent("Drive"))

        let gameCount = 200
        let processCount = 200
        var gameIDs: [UUID] = []
        var catalogApps: [UUID: CatalogNativeApplication] = [:]
        var rawTargets: [UUID: SteamPlayRawTarget] = [:]
        gameIDs.reserveCapacity(gameCount)

        for i in 0..<gameCount {
            let id = UUID()
            gameIDs.append(id)
            let bundleURL = root.appendingPathComponent("steamapps/common/Game\(i)/Game\(i).app")
            let execURL = bundleURL.appendingPathComponent("Contents/MacOS/Game\(i)")
            let native = CatalogNativeApplication(NativeMacApplication(
                url: bundleURL,
                executableURL: execURL,
                bundleIdentifier: "com.example.game\(i)",
                name: "Game \(i)",
                architectures: [.arm64],
                isDeclaredGame: true,
                fileObservations: []
            ))
            catalogApps[id] = native
            rawTargets[id] = SteamPlayRawTarget(gameID: id, bundleURL: bundleURL, executableURL: execURL)
        }

        var rawProcesses: [NativeProcessObservation] = []
        rawProcesses.reserveCapacity(processCount)
        for i in 0..<(processCount - 1) {
            let bundle = URL(fileURLWithPath: "/Applications/Utility\(i).app")
            rawProcesses.append(NativeProcessObservation(
                pid: Int32(1_000 + i),
                bundleURL: bundle,
                executableURL: bundle.appendingPathComponent("Contents/MacOS/Utility\(i)")
            ))
        }
        // Materialize the actually installed running game: Foundation cannot reliably resolve a path through
        // the Steam directory symlink when the remaining bundle/executable path does not exist.
        let runningRealBundle = root.appendingPathComponent("Drive/common/Game0/Game0.app")
        let runningExecutable = runningRealBundle.appendingPathComponent("Contents/MacOS/Game0")
        try FileManager.default.createDirectory(at: runningExecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: runningExecutable)
        rawProcesses.append(NativeProcessObservation(
            pid: 5_000,
            bundleURL: runningRealBundle,
            executableURL: runningExecutable
        ))

        // Baseline: synchronous main-thread array observe across 200 games x 200 processes
        let canonicalProcesses = rawProcesses.map { $0.canonical() }
        var baselineStates: [UUID: SteamPlayState] = [:]
        let baselineStart = CFAbsoluteTimeGetCurrent()
        for id in gameIDs {
            var state = baselineStates[id] ?? SteamPlayState()
            _ = state.observe(canonicalProcesses, application: catalogApps[id], now: t0)
            baselineStates[id] = state
        }
        let baselineMs = (CFAbsoluteTimeGetCurrent() - baselineStart) * 1000.0
        XCTAssertEqual(baselineStates[gameIDs[0]]?.phase, .running(pid: 5_000))

        // Optimized: coalesced background snapshot with incremental cache & indexed O(1) observe
        let mainThreadCanonicalCalls = OSAllocatedUnfairLock(initialState: 0)
        let backgroundCanonicalCalls = OSAllocatedUnfairLock(initialState: 0)
        var cache = SteamPlayResolutionCache()
        var optimizedStates: [UUID: SteamPlayState] = [:]
        var lastApplyMs: Double = 0
        let now = t0

        let coordinator = CoalescedSnapshotRefresh<SnapshotInput, SteamPlayResolvedSnapshot>(
            initialRootKey: "steam-play",
            priority: .userInitiated,
            makeInput: {
                ("steam-play", SnapshotInput(rawProcesses: rawProcesses, rawTargets: rawTargets, cache: cache))
            },
            work: { pass in
                pass.input.cache.resolve(
                    rawProcesses: pass.input.rawProcesses,
                    rawTargets: pass.input.rawTargets,
                    canonicalize: { url in
                        if Self.currentThreadIsMain() {
                            mainThreadCanonicalCalls.withLock { $0 += 1 }
                        } else {
                            backgroundCanonicalCalls.withLock { $0 += 1 }
                        }
                        return SteamPlayState.canonical(url)
                    }
                )
            },
            apply: { snapshot in
                let applyStart = CFAbsoluteTimeGetCurrent()
                cache = snapshot.output.cache
                for id in gameIDs {
                    var state = optimizedStates[id] ?? SteamPlayState()
                    _ = state.observe(snapshot.output.processIndex, target: snapshot.output.targets[id], now: now)
                    optimizedStates[id] = state
                }
                lastApplyMs = (CFAbsoluteTimeGetCurrent() - applyStart) * 1000.0
            }
        )

        // Cold pass resolves all 200 processes + 200 targets off @MainActor
        let coldOutcome = await coordinator.requestAsync()
        XCTAssertEqual(coldOutcome, .published)
        XCTAssertEqual(optimizedStates[gameIDs[0]]?.phase, .running(pid: 5_000))
        XCTAssertEqual(mainThreadCanonicalCalls.withLock { $0 }, 0,
                       "zero resolvingSymlinksInPath() calls may execute on @MainActor")
        XCTAssertGreaterThan(backgroundCanonicalCalls.withLock { $0 }, 0)

        // Warm passes: unchanged 200 PIDs and 200 games -> zero background syscalls and sub-2 ms @MainActor time
        backgroundCanonicalCalls.withLock { $0 = 0 }
        var warmMainThreadDurationsMs: [Double] = []
        for _ in 0..<5 {
            let outcome = await coordinator.requestAsync()
            XCTAssertEqual(outcome, .published)
            let dispatchMs = Double(coordinator.lastDispatchDurationNanoseconds) / 1_000_000.0
            warmMainThreadDurationsMs.append(dispatchMs + lastApplyMs)
        }
        warmMainThreadDurationsMs.sort()
        let medianMainThreadMs = warmMainThreadDurationsMs[warmMainThreadDurationsMs.count / 2]

        XCTAssertEqual(mainThreadCanonicalCalls.withLock { $0 }, 0,
                       "zero resolvingSymlinksInPath() calls may execute on @MainActor")
        XCTAssertEqual(backgroundCanonicalCalls.withLock { $0 }, 0,
                       "warm pass with unchanged PIDs and games must reuse cache with zero syscalls")
        XCTAssertLessThan(medianMainThreadMs, 2.0,
                          "200 games x 200 processes @MainActor dispatch+apply (\(medianMainThreadMs) ms, baseline \(baselineMs) ms) must stay under 2 ms")
    }
}

final class SteamBackgroundLaunchTests: XCTestCase {
    func testSilentArgumentsOnlyWhenPlayStartsSteamAndTheSettingIsOn() {
        XCTAssertEqual(SteamBackgroundLaunch.arguments(enabled: true, steamRunning: false), ["-silent", "-nofriendsui"])
        XCTAssertEqual(SteamBackgroundLaunch.arguments(enabled: true, steamRunning: true), [])
        XCTAssertEqual(SteamBackgroundLaunch.arguments(enabled: false, steamRunning: false), [])
    }

    func testSteamMayNeedThePlayerOnlyAfterAStartingGameIsLate() {
        let start = Date(timeIntervalSince1970: 1_000)
        let waiting = SteamPlayState.Phase.starting(since: start)
        let late = start.addingTimeInterval(SteamBackgroundLaunch.attentionDelay + 1)
        XCTAssertTrue(SteamBackgroundLaunch.mayNeedPlayer(phase: waiting, now: late))
        XCTAssertFalse(SteamBackgroundLaunch.mayNeedPlayer(phase: waiting, now: start.addingTimeInterval(5)))
        XCTAssertFalse(SteamBackgroundLaunch.mayNeedPlayer(phase: .running(pid: 7), now: late))
        XCTAssertFalse(SteamBackgroundLaunch.mayNeedPlayer(phase: .idle, now: late))
    }

    func testAColdSteamGetsMorePatience() {
        XCTAssertEqual(SteamBackgroundLaunch.patience(steamWasRunning: true), 15)
        XCTAssertEqual(SteamBackgroundLaunch.patience(steamWasRunning: false), 45)
        let start = Date(timeIntervalSince1970: 1_000)
        let waiting = SteamPlayState.Phase.starting(since: start)
        let thirty = start.addingTimeInterval(30)
        XCTAssertFalse(SteamBackgroundLaunch.mayNeedPlayer(phase: waiting, now: thirty, patience: 45))
        XCTAssertTrue(SteamBackgroundLaunch.mayNeedPlayer(phase: waiting, now: thirty, patience: 15))
    }

    func testTheLaunchScreenWaitsOnlyForAGameOnItsWay() {
        let start = Date(timeIntervalSince1970: 1_000)
        let waiting = SteamPlayState.Phase.starting(since: start)
        XCTAssertEqual(SteamBackgroundLaunch.launchScreen(phase: waiting, now: start.addingTimeInterval(10), patience: 15), .waiting)
        XCTAssertEqual(SteamBackgroundLaunch.launchScreen(phase: waiting, now: start.addingTimeInterval(16), patience: 15), .late)
        XCTAssertEqual(SteamBackgroundLaunch.launchScreen(phase: .running(pid: 7), now: start, patience: 15), .gameStarted)
        XCTAssertEqual(SteamBackgroundLaunch.launchScreen(phase: .idle, now: start, patience: 15), .over)
        XCTAssertEqual(SteamBackgroundLaunch.launchScreen(phase: .failed(.notStarted), now: start, patience: 15), .over)
    }

    func testDownloadsURLOpensSteamDownloads() {
        XCTAssertEqual(SteamPlayState.downloadsURL.absoluteString, "steam://open/downloads")
    }
}
