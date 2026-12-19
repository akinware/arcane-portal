#!/usr/bin/env python3
"""Check non-blocking GamePort refresh snapshots, coalescing, stale-drop, and main-thread timing.

Verifies static MainActor I/O invariants on GamePortConsoleModel.swift and runs a compiled Swift
harness linking NXLibraryCore and ArcanePorting against a synthetic library of profiles, CrossOver
bottles, Highball games, and Mac Steam titles. Measures baseline synchronous MainActor scan time
against post-fix coalesced background refresh dispatch and in-memory rebuildUnifiedGames().
"""
import json
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def slice_between(text: str, start_marker: str, end_marker: str) -> str:
    start = text.index(start_marker)
    end = text.index(end_marker, start + len(start_marker))
    return text[start:end]


def check_static_invariants():
    model = (ROOT / 'Sources/NXLibrary/GamePort/GamePortConsoleModel.swift').read_text()

    init_block = slice_between(model, 'init() {', 'func reloadStorage(')
    assert 'StorageInfo.inspect(' not in init_block, 'GamePortConsoleModel.init() must not call StorageInfo.inspect'
    assert 'loadCachedVerdicts()' not in init_block, 'GamePortConsoleModel.init() must not call loadCachedVerdicts()'

    header_block = slice_between(model, 'final class GamePortConsoleModel {', 'init() {')
    assert 'StorageInfo.inspect(' not in header_block, 'GamePortConsoleModel property initializers must not call StorageInfo.inspect'

    rebuild_block = slice_between(model, 'func rebuildUnifiedGames() {', 'func refreshPlaytime() {')
    assert 'UnifiedHubGame.buildAll(' not in rebuild_block, 'rebuildUnifiedGames() must stay purely in-memory'

    play_sessions_block = slice_between(model, 'func playSessions(_ profileID: String)', 'func labResults(')
    assert 'attributesOfItem' not in play_sessions_block, 'playSessions(_:) must not touch FileManager on MainActor'
    assert 'playHistory.sessions(' not in play_sessions_block, 'playSessions(_:) must not read plays.json on MainActor'

    job_block = slice_between(model, 'func job(_ title: String,', 'func updateProfile(')
    assert 'await self.refreshAsync()' in job_block, 'job(_:then:onError:_:) must await refreshAsync()'
    assert 'refreshOutcome == .published' in job_block, 'job(_:then:onError:_:) must require refreshOutcome == .published before running callbacks'
    assert 'currentRootPath == jobRoot' in job_block, 'job(_:then:onError:_:) must keep the job bound to its storage root'
    assert 'jobContextGeneration == expectedContextGeneration' in job_block, (
        'job(_:then:onError:_:) must validate context generation at callback delivery'
    )
    assert job_block.index('await self.refreshAsync()') < job_block.index('then?()'), (
        'job(_:then:onError:_:) must await refreshAsync() before running then?()'
    )
    assert 'revalidateStorageIfNeeded()' in job_block, (
        'completeJob must trigger deferred storage revalidation after clearing busy and finishing'
    )

    reload_block = slice_between(model, 'func reloadStorage(', 'func storageMayHaveChanged()')
    assert 'storageResolver.invalidate()' in reload_block, 'reloadStorage must invalidate pending storage resolutions'
    assert 'pendingStorageRevalidation = false' in reload_block, 'reloadStorage must clear pendingStorageRevalidation'
    assert 'jobContextGeneration &+= 1' in reload_block, 'reloadStorage must bump jobContextGeneration'

    storage_block = slice_between(model, 'func storageMayHaveChanged() {', 'func refresh() {')
    assert 'storageResolver.invalidate()' in storage_block, (
        'storageMayHaveChanged() must invalidate any pending resolution on every storage notification'
    )
    assert 'guard !isStorageChangeBlocked else' in storage_block, (
        'storageMayHaveChanged() must guard folder changes with isStorageChangeBlocked'
    )
    assert storage_block.index('storageResolver.invalidate()') < storage_block.index('guard !isStorageChangeBlocked else'), (
        'storageMayHaveChanged() must invalidate pending resolutions BEFORE the activity guards'
    )
    assert 'pendingStorageRevalidation = true' in storage_block, (
        'storageMayHaveChanged() must mark pendingStorageRevalidation when blocked by activity'
    )
    assert 'storageResolver.resolve(' in storage_block, 'storageMayHaveChanged() must order resolutions via storageResolver'
    assert 'StoragePreference.offlineRoot()' in storage_block, 'storageMayHaveChanged() must resolve storageOffline'
    assert storage_block.index('StoragePreference.offlineRoot()') < storage_block.index('The drive with your GamePort games is not connected'), (
        'storageMayHaveChanged() must resolve storageOffline before logging status messages'
    )

    cancel_block = slice_between(model, 'func cancelPendingRefreshes() {', 'private func applyRefreshSnapshot(')
    assert 'storageResolver.cancel()' in cancel_block, 'cancelPendingRefreshes() must cancel pending storage resolutions'
    assert 'pendingStorageRevalidation = false' in cancel_block, 'cancelPendingRefreshes() must clear pendingStorageRevalidation'
    assert 'jobContextGeneration &+= 1' in cancel_block, 'cancelPendingRefreshes() must bump jobContextGeneration'


def populate_synthetic_library(root: Path):
    artwork_dir = root / 'artwork'
    depot_dir = root / 'depots'
    profiles_dir = root / 'profiles'
    bottles_dir = root / 'bottles'
    highball_dir = root / 'highball'
    for d in (artwork_dir, depot_dir, profiles_dir, bottles_dir, highball_dir):
        d.mkdir(parents=True, exist_ok=True)

    # 20 profiles with plays.json and local Steam artwork
    for i in range(20):
        app_id = 1000 + i
        pdir = profiles_dir / f'profile-{i}'
        pdir.mkdir()
        (pdir / 'plays.json').write_text(json.dumps([
            {'startedAt': '2026-12-18T10:00:00Z', 'seconds': 1800 + i * 60},
        ]))
        (artwork_dir / f'{app_id}_library_600x900.jpg').write_bytes(b'\xff\xd8\xff\xd9' * 64)

    # 20 CrossOver bottle games with artwork
    for i in range(20):
        app_id = 2000 + i
        bdir = bottles_dir / f'bottle-{i}'
        bdir.mkdir()
        (bdir / 'localconfig.vdf').write_text(f'"Playtime" "{120 + i}"\n')
        (artwork_dir / f'{app_id}_library_600x900.jpg').write_bytes(b'\xff\xd8\xff\xd9' * 64)

    # 20 Highball games with sessions.jsonl and artwork
    sessions_lines = []
    for i in range(20):
        app_id = 3000 + i
        sessions_lines.append(json.dumps({'title': f'Highball {i}', 'appid': app_id, 'seconds': 900 + i * 30}))
        (artwork_dir / f'{app_id}_library_600x900.jpg').write_bytes(b'\xff\xd8\xff\xd9' * 64)
    (highball_dir / 'sessions.jsonl').write_text('\n'.join(sessions_lines) + '\n')

    # 60 Mac Steam titles with artwork and depot executable probes
    for i in range(60):
        app_id = 4000 + i
        (artwork_dir / f'{app_id}_library_600x900.jpg').write_bytes(b'\xff\xd8\xff\xd9' * 64)
        ddir = depot_dir / f'app_{app_id}'
        ddir.mkdir()
        if i % 2 == 0:
            (ddir / f'game_{app_id}.exe').write_bytes(b'MZ' + b'\x00' * 128)


def main():
    check_static_invariants()
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='arcane-gameport-refresh-') as temporary:
        scratch = Path(temporary)
        populate_synthetic_library(scratch)

        host = scratch / 'check.swift'
        host.write_text(r'''
import Foundation
@testable import NXLibraryCore
@testable import ArcanePorting

struct SyntheticGame: Identifiable, Sendable {
    let id: UUID
    let appID: Int
    let title: String
    let artworkPath: String?
    let depotExePath: String?
    var playtimeMinutes: Int
}

struct SyntheticSnapshot: Sendable {
    let baseGames: [SyntheticGame]
    let playtimeByAppID: [Int: Int]
}

struct CoalesceOutput: Sendable, Equatable {
    let root: String
    let version: Int
}

actor KeyedGate {
    private var entered: Set<String> = []
    private var enterWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var releaseWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var preReleased: Set<String> = []

    func enter(_ key: String) async {
        entered.insert(key)
        if let waiters = enterWaiters.removeValue(forKey: key) {
            for waiter in waiters { waiter.resume() }
        }
        if preReleased.remove(key) != nil {
            return
        }
        await withCheckedContinuation { releaseWaiters[key] = $0 }
    }

    func waitForEnter(_ key: String) async {
        if entered.contains(key) { return }
        await withCheckedContinuation { cont in
            if entered.contains(key) { cont.resume() } else { enterWaiters[key, default: []].append(cont) }
        }
    }

    func release(_ key: String) {
        if let cont = releaseWaiters.removeValue(forKey: key) {
            cont.resume()
        } else {
            preReleased.insert(key)
        }
    }
}

actor Gate {
    private var starts = 0
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var credits = 0

    func enter() async {
        starts += 1
        let now = starts
        let pending = startWaiters
        startWaiters.removeAll(keepingCapacity: true)
        for (target, cont) in pending {
            if now >= target { cont.resume() } else { startWaiters.append((target, cont)) }
        }
        if credits > 0 {
            credits -= 1
            return
        }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitForStarts(_ n: Int) async {
        if starts >= n { return }
        await withCheckedContinuation { cont in
            if starts >= n { cont.resume() } else { startWaiters.append((n, cont)) }
        }
    }

    func release() {
        if !releaseWaiters.isEmpty {
            releaseWaiters.removeFirst().resume()
        } else {
            credits += 1
        }
    }
}

func scanSyntheticLibrary(root: URL) -> SyntheticSnapshot {
    let fm = FileManager.default
    let artworkDir = root.appendingPathComponent("artwork")
    let depotDir = root.appendingPathComponent("depots")
    let profilesDir = root.appendingPathComponent("profiles")
    let bottlesDir = root.appendingPathComponent("bottles")
    let highballFile = root.appendingPathComponent("highball/sessions.jsonl")

    var games: [SyntheticGame] = []
    var playtime: [Int: Int] = [:]

    for i in 0..<20 {
        let appID = 1000 + i
        let playsURL = profilesDir.appendingPathComponent("profile-\(i)/plays.json")
        if let attrs = try? fm.attributesOfItem(atPath: playsURL.path), attrs[.modificationDate] != nil,
           let data = try? Data(contentsOf: playsURL) {
            playtime[appID] = data.count
        }
        let art = artworkDir.appendingPathComponent("\(appID)_library_600x900.jpg")
        let artPath = fm.fileExists(atPath: art.path) ? art.path : nil
        games.append(SyntheticGame(id: UUID(), appID: appID, title: "Profile \(i)", artworkPath: artPath, depotExePath: nil, playtimeMinutes: 0))
    }

    for i in 0..<20 {
        let appID = 2000 + i
        let cfg = bottlesDir.appendingPathComponent("bottle-\(i)/localconfig.vdf")
        if let text = try? String(contentsOf: cfg, encoding: .utf8) {
            playtime[appID] = text.count
        }
        let art = artworkDir.appendingPathComponent("\(appID)_library_600x900.jpg")
        let artPath = fm.fileExists(atPath: art.path) ? art.path : nil
        games.append(SyntheticGame(id: UUID(), appID: appID, title: "CrossOver \(i)", artworkPath: artPath, depotExePath: nil, playtimeMinutes: 0))
    }

    if let text = try? String(contentsOf: highballFile, encoding: .utf8) {
        let lines = text.split(whereSeparator: \.isNewline)
        for i in 0..<min(20, lines.count) {
            let appID = 3000 + i
            playtime[appID] = lines[i].count
            let art = artworkDir.appendingPathComponent("\(appID)_library_600x900.jpg")
            let artPath = fm.fileExists(atPath: art.path) ? art.path : nil
            games.append(SyntheticGame(id: UUID(), appID: appID, title: "Highball \(i)", artworkPath: artPath, depotExePath: nil, playtimeMinutes: 0))
        }
    }

    for i in 0..<60 {
        let appID = 4000 + i
        let art = artworkDir.appendingPathComponent("\(appID)_library_600x900.jpg")
        let artPath = fm.fileExists(atPath: art.path) ? art.path : nil
        let exe = depotDir.appendingPathComponent("app_\(appID)/game_\(appID).exe")
        let exePath = fm.fileExists(atPath: exe.path) ? exe.path : nil
        games.append(SyntheticGame(id: UUID(), appID: appID, title: "Steam \(i)", artworkPath: artPath, depotExePath: exePath, playtimeMinutes: 0))
    }

    return SyntheticSnapshot(baseGames: games, playtimeByAppID: playtime)
}

@main struct Check {
    @MainActor static func main() async throws {
        var failures = 0
        func require(_ condition: Bool, _ message: String) {
            if condition { print("PASS: " + message) }
            else { failures += 1; print("FAIL: " + message) }
        }

        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let sessions = PlaySessionStore(fileURL: root.appendingPathComponent("arcane-sessions.json"))

        // 1. Baseline: synchronous MainActor scan across 120 synthetic games
        let syncStart = CFAbsoluteTimeGetCurrent()
        let syncSnapshot = scanSyntheticLibrary(root: root)
        let syncMs = (CFAbsoluteTimeGetCurrent() - syncStart) * 1000.0
        require(syncSnapshot.baseGames.count == 120, "synthetic library has 120 games across profiles, CrossOver, Highball, and Steam")

        // 2. Post-fix: coalesced background refresh dispatch + in-memory rebuildUnifiedGames()
        var baseGames: [SyntheticGame] = []
        var playtimeByAppID: [Int: Int] = [:]
        var publishedGames: [SyntheticGame] = []
        var publishedByID: [UUID: SyntheticGame] = [:]

        func rebuildUnifiedGames() {
            let list = baseGames.map { game -> SyntheticGame in
                var copy = game
                let launcherMins = playtimeByAppID[game.appID] ?? 0
                let historyMins = Int(sessions.totalDuration(for: game.id) / 60.0)
                copy.playtimeMinutes = max(copy.playtimeMinutes, max(launcherMins, historyMins))
                return copy
            }
            publishedGames = list
            publishedByID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        let coordinator = CoalescedSnapshotRefresh<URL, SyntheticSnapshot>(
            initialRootKey: root.path,
            priority: .userInitiated,
            makeInput: { (root.path, root) },
            work: { pass in
                scanSyntheticLibrary(root: pass.input)
            },
            apply: { snapshot in
                baseGames = snapshot.output.baseGames
                playtimeByAppID = snapshot.output.playtimeByAppID
                rebuildUnifiedGames()
            }
        )

        // Warm up cooperative thread pool before measuring MainActor dispatch latency.
        await Task.detached(priority: .userInitiated) {}.value

        let dispatchStart = CFAbsoluteTimeGetCurrent()
        coordinator.request()
        let dispatchMs = (CFAbsoluteTimeGetCurrent() - dispatchStart) * 1000.0
        require(dispatchMs < 2.0, String(format: "MainActor refresh() dispatch stays under 2 ms (%.3f ms)", dispatchMs))

        await coordinator.requestAsync()
        require(publishedGames.count == 120 && publishedByID.count == 120, "background snapshot published all 120 games")

        let rebuildStart = CFAbsoluteTimeGetCurrent()
        rebuildUnifiedGames()
        let rebuildMs = (CFAbsoluteTimeGetCurrent() - rebuildStart) * 1000.0
        require(rebuildMs < 2.0, String(format: "in-memory rebuildUnifiedGames() stays under 2 ms (%.3f ms)", rebuildMs))

        print(String(format: "BENCHMARK: 120-game sync MainActor scan = %.2f ms, async refresh() dispatch = %.3f ms, in-memory rebuildUnifiedGames() = %.3f ms", syncMs, dispatchMs, rebuildMs))

        // 3. Overlapping refreshes coalesce into 1 active scan + 1 queued rerun
        let burstGate = Gate()
        var burstVersion = 1
        var burstApplied: [Int] = []
        let burstCoalescer = CoalescedSnapshotRefresh<Int, Int>(
            initialRootKey: "/Volumes/DriveA/GamePort",
            makeInput: { ("/Volumes/DriveA/GamePort", burstVersion) },
            work: { pass in
                await burstGate.enter()
                return pass.input
            },
            apply: { snapshot in
                burstApplied.append(snapshot.output)
            }
        )
        burstCoalescer.request()
        await burstGate.waitForStarts(1)
        for next in 2...8 {
            burstVersion = next
            burstCoalescer.request()
        }
        await burstGate.release()
        await burstGate.waitForStarts(2)
        await burstGate.release()
        while burstCoalescer.isInFlight {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(burstCoalescer.startedScans == 2, "rapid overlapping burst coalesced into 2 scans (1 active + 1 rerun)")
        require(burstCoalescer.discardedStaleSnapshots == 1, "stale intermediate snapshot from burst was discarded")
        require(burstApplied == [8], "only final coalesced burst snapshot was applied")

        // 4. Switching profiles/roots during a scan + out-of-order stale completion
        let switchGate = KeyedGate()
        var currentRoot = "/Volumes/DriveA/GamePort"
        var version = 1
        var applied: [CoalesceOutput] = []
        let coalescer = CoalescedSnapshotRefresh<Int, CoalesceOutput>(
            initialRootKey: currentRoot,
            makeInput: { (currentRoot, version) },
            work: { pass in
                await switchGate.enter(pass.rootKey)
                return CoalesceOutput(root: pass.rootKey, version: pass.input)
            },
            apply: { snapshot in
                applied.append(snapshot.output)
            }
        )

        coalescer.request()
        await switchGate.waitForEnter("/Volumes/DriveA/GamePort")
        currentRoot = "/Volumes/DriveB/GamePort"
        version = 2
        coalescer.invalidate(rootKey: currentRoot)
        let waiter = Task { @MainActor in
            await coalescer.requestAsync()
        }
        await switchGate.waitForEnter("/Volumes/DriveB/GamePort")

        // Release DriveB FIRST, then stale DriveA AFTERWARDS (out-of-order stale completion).
        await switchGate.release("/Volumes/DriveB/GamePort")
        _ = await waiter.value
        await switchGate.release("/Volumes/DriveA/GamePort")
        while coalescer.completedScans < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        require(coalescer.startedScans == 2, "profile/root switch during scan started new scan immediately")
        require(coalescer.discardedStaleSnapshots == 1, "out-of-order stale completion from old profile/root was discarded")
        require(applied == [CoalesceOutput(root: "/Volumes/DriveB/GamePort", version: 2)],
                "late stale completion did not overwrite applied new profile/root snapshot")

        // 5. Cancellation on dismissal resumes waiters and drops late completion
        let cancelGate = KeyedGate()
        var cancelApplied: [String] = []
        let cancelCoalescer = CoalescedSnapshotRefresh<String, String>(
            initialRootKey: "/Volumes/DriveA/GamePort",
            makeInput: { ("/Volumes/DriveA/GamePort", "dismissed") },
            work: { pass in
                await cancelGate.enter(pass.input)
                return pass.input
            },
            apply: { snapshot in
                cancelApplied.append(snapshot.output)
            }
        )
        let cancelWaiter = Task { @MainActor in
            await cancelCoalescer.requestAsync()
        }
        await cancelGate.waitForEnter("dismissed")
        cancelCoalescer.request()
        cancelCoalescer.cancel()
        let cancelOutcome = await cancelWaiter.value
        await cancelGate.release("dismissed")
        while cancelCoalescer.completedScans < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(cancelOutcome == .cancelled, "cancel() resumed awaiting requestAsync() with .cancelled")
        require(!cancelCoalescer.isInFlight && !cancelCoalescer.isRerunPending, "cancel() cleared in-flight and queued rerun state")
        require(cancelCoalescer.discardedStaleSnapshots == 1 && cancelApplied.isEmpty,
                "late completion after dismissal cancel() was discarded without applying")

        // 6. Job + refreshAsync() root-switch supersession must not run stale then() on B
        @MainActor final class JobSwitchState {
            var root = "/Volumes/DriveA"
            var contextGen: UInt64 = 0
            var catalog: [String: String] = [:]
            var staleThenFired = 0
        }
        let jobState = JobSwitchState()
        let jobGate = KeyedGate()
        let jobDisk: [String: [String: String]] = [
            "/Volumes/DriveA": ["a": "A"],
            "/Volumes/DriveB": ["b": "B"],
        ]
        let jobCoalescer = CoalescedSnapshotRefresh<[String: String], [String: String]>(
            initialRootKey: jobState.root,
            makeInput: { (jobState.root, jobDisk[jobState.root] ?? [:]) },
            work: { pass in
                await jobGate.enter("\(pass.rootKey)#\(pass.generation)")
                return pass.input
            },
            apply: { snapshot in
                jobState.catalog = snapshot.output
            }
        )
        let capturedRoot = jobState.root
        let capturedGen = jobState.contextGen
        let jobWaiter = Task { @MainActor () -> SnapshotRefreshOutcome in
            let outcome = await jobCoalescer.requestAsync()
            if outcome == .published && jobState.root == capturedRoot && jobState.contextGen == capturedGen {
                jobState.staleThenFired += 1
            }
            return outcome
        }
        await jobGate.waitForEnter("/Volumes/DriveA#1")
        // Switch to DriveB while DriveB's scan is also blocked
        jobState.contextGen &+= 1
        jobState.root = "/Volumes/DriveB"
        jobCoalescer.invalidate(rootKey: jobState.root)
        jobCoalescer.request()
        await jobGate.waitForEnter("/Volumes/DriveB#3")
        let switchedOutcome = await jobWaiter.value
        require(switchedOutcome == .superseded, "root switch during job refresh resumed waiter with .superseded")
        require(jobState.staleThenFired == 0, "root switch during job refresh did not fire stale then() on B")
        await jobGate.release("/Volumes/DriveB#3")
        await jobGate.release("/Volumes/DriveA#1")
        while jobCoalescer.completedScans < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(jobState.catalog == ["b": "B"] && jobState.staleThenFired == 0,
                "after DriveB published and stale DriveA finished, stale then() never ran")

        // 7. OrderedEventResolver: older mount returning B after newer unmount returning A stays on A (both orders + invalidate/cancel)
        @MainActor final class ResolverState {
            var activeRoot = "/Volumes/A"
            var deliveredRoots: [String] = []
        }
        let resState = ResolverState()
        let resGate = KeyedGate()
        let resolver = OrderedEventResolver<String>(priority: .userInitiated)
        resolver.resolve(
            work: {
                await resGate.enter("mount-B")
                return "/Volumes/B"
            },
            deliver: { wanted in
                resState.deliveredRoots.append(wanted)
                resState.activeRoot = wanted
            }
        )
        await resGate.waitForEnter("mount-B")
        resolver.resolve(
            work: {
                await resGate.enter("unmount-A")
                return "/Volumes/A"
            },
            deliver: { wanted in
                resState.deliveredRoots.append(wanted)
                resState.activeRoot = wanted
            }
        )
        await resGate.waitForEnter("unmount-A")
        await resGate.release("unmount-A")
        while resolver.deliveredResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await resGate.release("mount-B")
        while resolver.completedResolutions < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(resState.activeRoot == "/Volumes/A" && resState.deliveredRoots == ["/Volumes/A"] && resolver.discardedResolutions == 1,
                "OrderedEventResolver discarded late mount B after newer unmount A kept same root")

        // Explicit invalidate() and cancel() discard pending resolutions
        resolver.resolve(
            work: {
                await resGate.enter("explicit-B")
                return "/Volumes/B"
            },
            deliver: { wanted in
                resState.deliveredRoots.append(wanted)
                resState.activeRoot = wanted
            }
        )
        await resGate.waitForEnter("explicit-B")
        resolver.invalidate()
        await resGate.release("explicit-B")
        while resolver.completedResolutions < 3 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(resState.activeRoot == "/Volumes/A" && resolver.discardedResolutions == 2,
                "OrderedEventResolver.invalidate() discarded pending resolution on explicit folder change")

        // 8. Model-level guarded storageMayHaveChanged(): unmount while busy invalidates pending mount B and re-resolves once safe
        @MainActor final class GuardedStorageModel {
            var currentRoot = "/Volumes/A"
            var publishedRoot = "/Volumes/A"
            var busy: String?
            var pendingStorageRevalidation = false
            var reloadCount = 0
            let storageResolver = OrderedEventResolver<String>(priority: .userInitiated)
            var nextResolveWork: (@Sendable () async -> String)?

            func reloadStorage(_ root: String) {
                reloadCount += 1
                pendingStorageRevalidation = false
                storageResolver.invalidate()
                currentRoot = root
                publishedRoot = root
            }

            func storageMayHaveChanged(work: (@Sendable () async -> String)? = nil) {
                storageResolver.invalidate()
                guard busy == nil else {
                    pendingStorageRevalidation = true
                    return
                }
                pendingStorageRevalidation = false
                let previousRoot = currentRoot
                let closure = work ?? nextResolveWork ?? { previousRoot }
                storageResolver.resolve(
                    work: closure,
                    deliver: { [weak self] wanted in
                        guard let self else { return }
                        guard self.busy == nil else {
                            self.pendingStorageRevalidation = true
                            return
                        }
                        guard wanted != self.currentRoot, self.currentRoot == previousRoot else {
                            self.publishedRoot = self.currentRoot
                            return
                        }
                        self.reloadStorage(wanted)
                    }
                )
            }

            func finishJobOnCurrentRoot() {
                busy = nil
                publishedRoot = currentRoot
                if pendingStorageRevalidation && busy == nil {
                    storageMayHaveChanged()
                }
            }
        }
        let guardedModel = GuardedStorageModel()
        let guardedGate = KeyedGate()
        guardedModel.nextResolveWork = {
            await guardedGate.enter("recheck-A")
            return "/Volumes/A"
        }
        // Step 1: Start on A, hold pending mount returning B.
        guardedModel.storageMayHaveChanged {
            await guardedGate.enter("mount-B")
            return "/Volumes/B"
        }
        await guardedGate.waitForEnter("mount-B")
        let genBeforeBusyUnmount = guardedModel.storageResolver.generation
        // Step 2: Start job on A, send unmount while busy is set.
        guardedModel.busy = "Job A"
        guardedModel.storageMayHaveChanged()
        require(guardedModel.storageResolver.generation > genBeforeBusyUnmount && guardedModel.pendingStorageRevalidation,
                "guarded storageMayHaveChanged() invalidated pending mount B before returning on busy")
        // Step 3: Finish job and publish A.
        guardedModel.finishJobOnCurrentRoot()
        await guardedGate.waitForEnter("recheck-A")
        // Step 4: Release old mount B -> must be discarded and never switch to B.
        await guardedGate.release("mount-B")
        while guardedModel.storageResolver.completedResolutions < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(guardedModel.currentRoot == "/Volumes/A" && guardedModel.publishedRoot == "/Volumes/A" && guardedModel.reloadCount == 0 && guardedModel.storageResolver.discardedResolutions == 1,
                "late mount B after busy cleared was discarded and did not switch active or published root to B")
        await guardedGate.release("recheck-A")
        while guardedModel.storageResolver.completedResolutions < 2 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        require(guardedModel.currentRoot == "/Volumes/A" && guardedModel.storageResolver.deliveredResolutions == 1,
                "deferred re-resolution ran once safe and kept root on A")

        exit(failures == 0 ? 0 : 1)
    }
}
''')

        executable = scratch / 'check'
        subprocess.run(
            [
                'xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN),
                str(host),
                str(BIN / 'NXLibraryCore.o'),
                str(BIN / 'ArcanePorting.o'),
                '-o', str(executable),
            ],
            check=True,
        )
        result = subprocess.run(
            [str(executable), str(scratch)],
            check=False,
            env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)),
        )
        raise SystemExit(result.returncode)


if __name__ == '__main__':
    main()
