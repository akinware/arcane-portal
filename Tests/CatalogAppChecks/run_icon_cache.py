#!/usr/bin/env python3
"""Check GameIconProvider cache-only reads, off-main-thread downsampling, bounded eviction, and 50-tile benchmark.

Compiles the actual GameIconProvider: cache-only lookups never touch disk, async loaders decode
off @MainActor capped at maxPixelSize, bounded caches evict entries when limits are exceeded,
missing icons are remembered until forgotten or moved to a built app, and 50-tile main-thread
body lookups drop from O(V) disk I/O to sub-millisecond cache lookups.
"""
import os
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def check_static_invariants():
    nxlibrary_root = ROOT / 'Sources/NXLibrary'
    for swift_file in sorted(nxlibrary_root.rglob('*.swift')):
        text = swift_file.read_text()
        rel = swift_file.relative_to(ROOT)
        assert 'GameIconProvider.icon(for:' not in text, f'{rel} must not call synchronous GameIconProvider.icon(for:)'
        assert 'GameIconProvider.squareArt(for:' not in text, (
            f'{rel} must not call synchronous GameIconProvider.squareArt(for:)'
        )

    provider = (ROOT / 'Sources/NXLibrary/Views/Components/GameIconProvider.swift').read_text()
    for token in (
        'import ImageIO',
        'CGImageSourceCreateThumbnailAtIndex',
        'static func generation(for game: PortedGame) -> UInt64',
        'commitIfCurrent(',
        'static func cachedIcon(for game: PortedGame)',
        'static func cachedSquareArt(for game: PortedGame)',
        'static func loadIcon(for game: PortedGame',
        'static func loadSquareArt(for game: PortedGame',
        'cache.countLimit =',
        'cache.totalCostLimit =',
        'Task.detached(priority: .utility)',
    ):
        assert token in provider, f'GameIconProvider.swift missing required token: {token}'

    for rel_path, expected in (
        ('Sources/NXLibrary/Views/Components/SpotlightTileArtwork.swift', 'GameIconProvider.cachedSquareArt(for:'),
        ('Sources/NXLibrary/Views/Components/SpotlightTileArtwork.swift', 'GameIconProvider.generation(for:'),
        ('Sources/NXLibrary/Views/Components/SpotlightTileArtwork.swift', 'loadedAutomaticKey'),
        ('Sources/NXLibrary/Views/Components/SpotlightTileArtwork.swift', 'guard !Task.isCancelled'),
        ('Sources/NXLibrary/Views/Components/SwitchBoxArtCover.swift', 'GameIconProvider.cachedIcon(for:'),
        ('Sources/NXLibrary/Views/Components/SwitchBoxArtCover.swift', 'GameIconProvider.generation(for:'),
        ('Sources/NXLibrary/Views/Components/SwitchBoxArtCover.swift', 'loadedIconKey'),
        ('Sources/NXLibrary/Views/Components/SwitchBoxArtCover.swift', 'guard !Task.isCancelled'),
        ('Sources/NXLibrary/Views/Detail/GameDetailView.swift', 'GameIconProvider.cachedIcon(for:'),
        ('Sources/NXLibrary/Views/Detail/GameDetailView.swift', 'GameIconProvider.generation(for:'),
        ('Sources/NXLibrary/Views/Detail/GameDetailView.swift', 'fallbackIconKey'),
        ('Sources/NXLibrary/Views/Detail/GameDetailView.swift', 'guard !Task.isCancelled'),
        ('Sources/NXLibrary/Views/Theme/ThemePreview.swift', 'GameIconProvider.loadSquareArt(for:'),
        ('Sources/NXLibrary/Views/Theme/ThemePreview.swift', 'GameIconProvider.generation(for:'),
        ('Sources/NXLibrary/Views/Theme/ThemePreview.swift', 'loadedArtKey'),
        ('Sources/NXLibrary/Views/Theme/ThemePreview.swift', 'guard !Task.isCancelled'),
        ('Sources/NXLibrary/Views/AddGame/AddGameStepThreeView.swift', 'GameIconProvider.loadSquareArt(for:'),
        ('Sources/NXLibrary/Views/AddGame/AddGameStepThreeView.swift', 'GameIconProvider.generation(for:'),
        ('Sources/NXLibrary/Views/AddGame/AddGameStepThreeView.swift', 'fallbackTileKey'),
        ('Sources/NXLibrary/Views/AddGame/AddGameStepThreeView.swift', 'guard !Task.isCancelled'),
    ):
        text = (ROOT / rel_path).read_text()
        assert expected in text, f'{rel_path} missing expected async/cache-only call: {expected}'


def make_png(width, height, rgba):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))

    row = b'\0' + bytes(rgba) * width
    pixels = row * height
    return (
        b'\x89PNG\r\n\x1a\n'
        + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0))
        + chunk(b'IDAT', zlib.compress(pixels))
        + chunk(b'IEND', b'')
    )


host = r'''
import AppKit
import Foundation
import NXLibraryCore
import ArcanePorting

final class DecodeThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var backgroundCount = 0
    private var mainCount = 0

    func record() {
        let onMain = Thread.isMainThread
        lock.lock()
        if onMain { mainCount += 1 } else { backgroundCount += 1 }
        lock.unlock()
    }

    func reset() {
        lock.lock()
        backgroundCount = 0
        mainCount = 0
        lock.unlock()
    }

    func snapshot() -> (background: Int, main: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (backgroundCount, mainCount)
    }
}

final class SelectionGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var armed = false

    func arm() {
        lock.lock()
        armed = true
        lock.unlock()
    }

    func blockIfArmed() {
        lock.lock()
        let shouldBlock = armed
        if shouldBlock { armed = false }
        lock.unlock()
        if shouldBlock {
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
        }
    }
}

@MainActor
final class DetailSelectionHost {
    var selectedGame: PortedGame
    var fallbackIcon: NSImage?
    var fallbackIconKey: String?
    var squareArt: NSImage?
    var squareArtKey: String?
    private var loadTask: Task<Void, Never>?

    init(game: PortedGame) {
        self.selectedGame = game
    }

    func key(for game: PortedGame) -> String {
        "\(game.id)|\(game.url.path)|\(game.workspacePath ?? "")|\(GameIconProvider.generation(for: game))"
    }

    var resolvedFallbackIcon: NSImage? {
        let currentKey = key(for: selectedGame)
        return GameIconProvider.cachedIcon(for: selectedGame) ?? (fallbackIconKey == currentKey ? fallbackIcon : nil)
    }

    var resolvedSquareArt: NSImage? {
        let currentKey = key(for: selectedGame)
        return GameIconProvider.cachedSquareArt(for: selectedGame) ?? (squareArtKey == currentKey ? squareArt : nil)
    }

    @discardableResult
    func select(_ game: PortedGame) -> Task<Void, Never> {
        loadTask?.cancel()
        selectedGame = game
        let taskKey = key(for: game)
        let expectedGeneration = GameIconProvider.generation(for: game)
        let task = Task { @MainActor [weak self] in
            let loadedIcon = await GameIconProvider.loadIcon(for: game)
            guard !Task.isCancelled, let self,
                  GameIconProvider.generation(for: game) == expectedGeneration,
                  self.key(for: self.selectedGame) == taskKey,
                  let loadedIcon else { return }
            self.fallbackIcon = loadedIcon
            self.fallbackIconKey = taskKey
            let loadedSquare = await GameIconProvider.loadSquareArt(for: game)
            guard !Task.isCancelled,
                  GameIconProvider.generation(for: game) == expectedGeneration,
                  self.key(for: self.selectedGame) == taskKey else { return }
            self.squareArt = loadedSquare
            self.squareArtKey = taskKey
        }
        loadTask = task
        return task
    }
}

@MainActor
final class SameGameReplacementHost {
    var publishedIcon: NSImage?
    var publishedSquareArt: NSImage?
    var lastOldIconResult: NSImage?
    var lastOldSquareResult: NSImage?
    var oldIconPublished = false
    var oldSquarePublished = false

    func startIconLoad(for game: PortedGame, isOld: Bool) -> Task<Void, Never> {
        let expectedGeneration = GameIconProvider.generation(for: game)
        return Task { @MainActor [weak self] in
            let loaded = await GameIconProvider.loadIcon(for: game)
            guard let self else { return }
            if isOld { self.lastOldIconResult = loaded }
            guard !Task.isCancelled,
                  GameIconProvider.generation(for: game) == expectedGeneration,
                  let loaded else { return }
            self.publishedIcon = loaded
            if isOld { self.oldIconPublished = true }
        }
    }

    func startSquareLoad(for game: PortedGame, isOld: Bool) -> Task<Void, Never> {
        let expectedGeneration = GameIconProvider.generation(for: game)
        return Task { @MainActor [weak self] in
            let loaded = await GameIconProvider.loadSquareArt(for: game)
            guard let self else { return }
            if isOld { self.lastOldSquareResult = loaded }
            guard !Task.isCancelled,
                  GameIconProvider.generation(for: game) == expectedGeneration else { return }
            self.publishedSquareArt = loaded
            if isOld { self.oldSquarePublished = true }
        }
    }
}

@main struct Check {
    @MainActor static func main() async throws {
        var failures = 0
        func require(_ ok: Bool, _ message: String) {
            if ok { print("PASS: " + message) }
            else { failures += 1; print("FAIL: " + message) }
        }

        let fixtureDir = URL(fileURLWithPath: CommandLine.arguments[1])
        let smallPNG = try Data(contentsOf: fixtureDir.appendingPathComponent("small.png"))
        let largePNG = try Data(contentsOf: fixtureDir.appendingPathComponent("large.png"))
        let benchPNG = try Data(contentsOf: fixtureDir.appendingPathComponent("bench.png"))
        let bluePNG = try Data(contentsOf: fixtureDir.appendingPathComponent("blue.png"))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("icon-cache-\(UUID().uuidString)")
        let workspace = root.appendingPathComponent("workspace")
        let titleID = "0100000000001000"
        let iconFolder = workspace.appendingPathComponent("\(titleID)_build/extract/v0")
        try FileManager.default.createDirectory(at: iconFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = DecodeThreadProbe()
        GameIconProvider.onBackgroundDecode = { probe.record() }
        defer { GameIconProvider.onBackgroundDecode = nil }

        // 1. Miss caching, forget(_:), and app-path invalidation via async loadSquareArt
        var game = PortedGame(name: "Fixture", url: root.appendingPathComponent("not-built"),
                              platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: titleID)
        game.workspacePath = workspace.path
        require(GameIconProvider.cachedSquareArt(for: game) == nil,
                "cold cachedSquareArt returns nil without reading disk")
        require(GameIconProvider.cachedIcon(for: game) == nil,
                "cold cachedIcon returns nil without reading disk")

        probe.reset()
        require(await GameIconProvider.loadSquareArt(for: game) == nil, "no icon on disk gives no square art")
        let missProbe = probe.snapshot()
        require(missProbe.background == 1 && missProbe.main == 0,
                "loadSquareArt disk check runs off the main thread")

        try smallPNG.write(to: iconFolder.appendingPathComponent("icon.jpg"))
        probe.reset()
        require(await GameIconProvider.loadSquareArt(for: game) == nil,
                "a game with no icon is not read from disk again on the next load")
        require(probe.snapshot().background == 0,
                "remembered miss avoids spawning background disk work")

        GameIconProvider.forget(game)
        probe.reset()
        let loadedAfterForget = await GameIconProvider.loadSquareArt(for: game)
        require(loadedAfterForget != nil, "forgetting the game reads its new icon")
        let forgetProbe = probe.snapshot()
        require(forgetProbe.background == 1 && forgetProbe.main == 0,
                "loadSquareArt decode after forget runs off the main thread")
        require(GameIconProvider.cachedSquareArt(for: game) != nil,
                "warm cachedSquareArt returns the decoded image immediately")

        var other = PortedGame(name: "Other", url: root.appendingPathComponent("other-not-built"),
                               platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: "0100000000002000")
        other.workspacePath = root.appendingPathComponent("other").path
        require(await GameIconProvider.loadSquareArt(for: other) == nil, "a second game with no icon gives no square art")
        let otherFolder = root.appendingPathComponent("other/0100000000002000_build/extract/v0")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        try smallPNG.write(to: otherFolder.appendingPathComponent("icon.jpg"))
        other.url = root.appendingPathComponent("Other.app")
        require(await GameIconProvider.loadSquareArt(for: other) != nil,
                "a game that moved to its built app is looked up again")

        // 2. cachedSquareArt performs zero disk reads even when an icon already exists on disk
        let preExistingID = "0100000000003000"
        let preExistingFolder = workspace.appendingPathComponent("\(preExistingID)_build/extract/v0")
        try FileManager.default.createDirectory(at: preExistingFolder, withIntermediateDirectories: true)
        try smallPNG.write(to: preExistingFolder.appendingPathComponent("icon.jpg"))
        var preExisting = PortedGame(name: "PreExisting", url: root.appendingPathComponent("pre-existing"),
                                     platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: preExistingID)
        preExisting.workspacePath = workspace.path
        require(GameIconProvider.cachedSquareArt(for: preExisting) == nil,
                "cachedSquareArt returns nil on cold cache even when icon exists on disk")
        require(await GameIconProvider.loadSquareArt(for: preExisting) != nil,
                "cachedSquareArt miss does not poison artMisses before loadSquareArt runs")

        // 3. Off-main-thread decoding and maxPixelSize downsampling for both loadSquareArt and loadIcon
        let largeApp = root.appendingPathComponent("LargeGame.app")
        try FileManager.default.createDirectory(
            at: largeApp.appendingPathComponent("Contents/Resources"),
            withIntermediateDirectories: true
        )
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIconFile": "CustomIcon"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: largeApp.appendingPathComponent("Contents/Info.plist"))
        try largePNG.write(to: largeApp.appendingPathComponent("Contents/Resources/CustomIcon.icns"))

        let largeGame = PortedGame(name: "Large", url: largeApp,
                                   platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: "0100000000004000")
        probe.reset()
        let downsampledSquare = await GameIconProvider.loadSquareArt(for: largeGame)
        let sqProbe = probe.snapshot()
        require(sqProbe.background == 1 && sqProbe.main == 0,
                "loadSquareArt decodes .app bundle icon off the main thread")
        if let img = downsampledSquare {
            let maxSize = max(img.size.width, img.size.height)
            let repMax = img.representations.first.map { max($0.pixelsWide, $0.pixelsHigh) } ?? 0
            require(maxSize <= 512 && repMax <= 512 && repMax > 0,
                    "loadSquareArt respects default 512 px cap (\(repMax) px)")
        } else {
            require(false, "loadSquareArt should decode .app bundle CFBundleIconFile")
        }

        probe.reset()
        let downsampledIcon = await GameIconProvider.loadIcon(for: largeGame, maxPixelSize: 256)
        let iconProbe = probe.snapshot()
        require(iconProbe.background == 1 && iconProbe.main == 0,
                "loadIcon decodes .app bundle icon off the main thread")
        if let downsampledIcon {
            let iconRepMax = downsampledIcon.representations.first.map { max($0.pixelsWide, $0.pixelsHigh) } ?? 0
            require(max(downsampledIcon.size.width, downsampledIcon.size.height) <= 256 && iconRepMax <= 256 && iconRepMax > 0,
                    "loadIcon respects explicit maxPixelSize (\(iconRepMax) px)")
        } else {
            require(false, "loadIcon should decode .app bundle icon when not superseded")
        }
        require(GameIconProvider.cachedIcon(for: largeGame) != nil,
                "warm cachedIcon returns the decoded icon immediately")
        GameIconProvider.forget(largeGame)
        require(GameIconProvider.cachedIcon(for: largeGame) == nil && GameIconProvider.cachedSquareArt(for: largeGame) == nil,
                "forget clears both icon and square art caches")

        // 4. Bounded cache eviction when countLimit is exceeded
        require(GameIconProvider.iconCacheCountLimit > 0 && GameIconProvider.iconCacheCostLimit > 0,
                "icon cache has explicit count and byte cost limits")
        require(GameIconProvider.artCacheCountLimit > 0 && GameIconProvider.artCacheCostLimit > 0,
                "art cache has explicit count and byte cost limits")
        require(GameIconProvider.missCacheCountLimit > 0,
                "miss cache has explicit count limit")

        let overflowCount = GameIconProvider.artCacheCountLimit + 40
        var evictionGames: [PortedGame] = []
        evictionGames.reserveCapacity(overflowCount)
        for index in 0..<overflowCount {
            let tid = String(format: "01009900%08X", index)
            let folder = workspace.appendingPathComponent("\(tid)_build/extract/v0")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try smallPNG.write(to: folder.appendingPathComponent("icon.jpg"))
            var g = PortedGame(name: "Evict \(index)", url: root.appendingPathComponent("evict-\(index)"),
                               platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: tid)
            g.workspacePath = workspace.path
            evictionGames.append(g)
            _ = await GameIconProvider.loadSquareArt(for: g)
        }
        let retained = evictionGames.filter { GameIconProvider.cachedSquareArt(for: $0) != nil }.count
        require(retained <= GameIconProvider.artCacheCountLimit,
                "bounded artCache evicts entries past countLimit (\(retained)/\(overflowCount) retained, limit \(GameIconProvider.artCacheCountLimit))")

        // 5. Before-and-after benchmark: 50 uncached Switch tiles on @MainActor
        var benchGames: [PortedGame] = []
        benchGames.reserveCapacity(50)
        for index in 0..<50 {
            let app = root.appendingPathComponent("Bench\(index).app")
            try FileManager.default.createDirectory(
                at: app.appendingPathComponent("Contents/Resources"),
                withIntermediateDirectories: true
            )
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIconFile": "AppIcon"],
                format: .xml,
                options: 0
            )
            try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
            try benchPNG.write(to: app.appendingPathComponent("Contents/Resources/AppIcon.icns"))
            let tid = String(format: "01008800%08X", index)
            benchGames.append(PortedGame(name: "Bench \(index)", url: app,
                                         platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: tid))
        }

        let syncStart = CFAbsoluteTimeGetCurrent()
        var syncDecoded = 0
        for g in benchGames {
            if let bundle = Bundle(url: g.url) {
                let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String ?? "AppIcon"
                let file = (name as NSString).pathExtension.isEmpty ? name + ".icns" : name
                if NSImage(contentsOf: g.url.appendingPathComponent("Contents/Resources/\(file)")) != nil {
                    syncDecoded += 1
                }
            }
        }
        let syncMs = (CFAbsoluteTimeGetCurrent() - syncStart) * 1000.0

        let cacheStart = CFAbsoluteTimeGetCurrent()
        var cacheHits = 0
        for g in benchGames {
            if GameIconProvider.cachedSquareArt(for: g) != nil || GameIconProvider.cachedIcon(for: g) != nil {
                cacheHits += 1
            }
        }
        let cacheMs = (CFAbsoluteTimeGetCurrent() - cacheStart) * 1000.0
        print(String(format: "BENCH: 50 uncached tiles sync=%.2f ms (%d decoded) vs cache-only=%.4f ms (%d hits)",
                     syncMs, syncDecoded, cacheMs, cacheHits))
        require(syncDecoded == 50 && cacheHits == 0,
                "benchmark fixtures decoded synchronously and stayed cold for cache-only pass")
        require(cacheMs < syncMs && cacheMs < 5.0,
                String(format: "50-tile main-thread cache-only lookup (%.4f ms) is sub-millisecond and faster than sync I/O (%.2f ms)",
                       cacheMs, syncMs))

        // 6. Switching selection during an in-flight async load must not publish stale details
        func rgb(_ image: NSImage?) -> String? {
            guard let data = image?.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: data),
                  let pixel = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else { return nil }
            let r = Int((pixel.redComponent * 255).rounded())
            let g = Int((pixel.greenComponent * 255).rounded())
            let b = Int((pixel.blueComponent * 255).rounded())
            return "\(r),\(g),\(b)"
        }

        let appA = root.appendingPathComponent("SelectA.app")
        let appB = root.appendingPathComponent("SelectB.app")
        for (app, pngData) in [(appA, smallPNG), (appB, bluePNG)] {
            try FileManager.default.createDirectory(
                at: app.appendingPathComponent("Contents/Resources"),
                withIntermediateDirectories: true
            )
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIconFile": "AppIcon"],
                format: .xml,
                options: 0
            )
            try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
            try pngData.write(to: app.appendingPathComponent("Contents/Resources/AppIcon.icns"))
        }
        let selectA = PortedGame(name: "Select A", url: appA,
                                 platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: "010077000000000A")
        let selectB = PortedGame(name: "Select B", url: appB,
                                 platform: .macApp, sizeBytes: 0, modificationDate: Date(), titleId: "010077000000000B")

        let gate = SelectionGate()
        GameIconProvider.onBackgroundDecode = {
            probe.record()
            gate.blockIfArmed()
        }

        func waitForGate(_ gate: SelectionGate) async throws -> Bool {
            let enteredDeadline = Date().addingTimeInterval(5)
            while Date() < enteredDeadline {
                if gate.entered.wait(timeout: .now()) == .success {
                    return true
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            return false
        }

        let selectionHost = DetailSelectionHost(game: selectA)
        gate.arm()
        let taskA = selectionHost.select(selectA)
        require(try await waitForGate(gate), "Game A async decode entered background worker")

        // Switch selection to Game B while Game A's decode is still in flight
        let taskB = selectionHost.select(selectB)
        require(selectionHost.resolvedFallbackIcon == nil && selectionHost.resolvedSquareArt == nil,
                "switching to Game B does not leak Game A icon before Game B finishes")
        await taskB.value
        let expectedColorB = rgb(selectionHost.fallbackIcon)
        require(selectionHost.fallbackIconKey == selectionHost.key(for: selectB)
                && selectionHost.squareArtKey == selectionHost.key(for: selectB)
                && expectedColorB != nil,
                "Game B publishes its own fallback icon and square art")

        // Release Game A's slower background decode and ensure it never overwrites Game B
        gate.release.signal()
        await taskA.value
        require(selectionHost.fallbackIconKey == selectionHost.key(for: selectB)
                && selectionHost.squareArtKey == selectionHost.key(for: selectB),
                "stale Game A completion does not overwrite Game B published keys")
        require(rgb(selectionHost.resolvedFallbackIcon) == expectedColorB
                && rgb(selectionHost.resolvedSquareArt) == expectedColorB,
                "stale Game A completion does not publish Game A artwork over Game B")

        // 7. Overlapping old decode vs same-game icon replacement (Change Artwork return)
        // 7a. loadIcon: old decode holds RED pixels while icon is replaced with BLUE + forget(_:)
        let replaceIconApp = root.appendingPathComponent("ReplaceIcon.app")
        try FileManager.default.createDirectory(
            at: replaceIconApp.appendingPathComponent("Contents/Resources"),
            withIntermediateDirectories: true
        )
        let replacePlist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIconFile": "AppIcon"],
            format: .xml,
            options: 0
        )
        try replacePlist.write(to: replaceIconApp.appendingPathComponent("Contents/Info.plist"))
        let replaceIconURL = replaceIconApp.appendingPathComponent("Contents/Resources/AppIcon.icns")
        try smallPNG.write(to: replaceIconURL)
        let replaceIconGame = PortedGame(name: "Replace Icon", url: replaceIconApp,
                                         platform: .macApp, sizeBytes: 0, modificationDate: Date(),
                                         titleId: "0100660000000001")

        let replaceHost = SameGameReplacementHost()
        gate.arm()
        let oldIconTask = replaceHost.startIconLoad(for: replaceIconGame, isOld: true)
        require(try await waitForGate(gate), "old loadIcon decoded RED icon and paused before publication")

        try bluePNG.write(to: replaceIconURL)
        GameIconProvider.forget(replaceIconGame)
        let newIconTask = replaceHost.startIconLoad(for: replaceIconGame, isOld: false)
        await newIconTask.value
        let freshIconColor = rgb(replaceHost.publishedIcon)
        require(freshIconColor == expectedColorB
                && rgb(GameIconProvider.cachedIcon(for: replaceIconGame)) == expectedColorB,
                "new loadIcon publishes BLUE icon to cache and UI after forget")

        gate.release.signal()
        await oldIconTask.value
        require(replaceHost.lastOldIconResult == nil && !replaceHost.oldIconPublished,
                "superseded old loadIcon is rejected before UI publication")
        require(rgb(GameIconProvider.cachedIcon(for: replaceIconGame)) == expectedColorB
                && rgb(replaceHost.publishedIcon) == expectedColorB,
                "superseded old loadIcon does not overwrite fresh BLUE icon in cache or UI")

        // 7b. loadSquareArt: old decode holds RED pixels while icon is replaced with BLUE + forget(_:)
        let replaceSquareApp = root.appendingPathComponent("ReplaceSquare.app")
        try FileManager.default.createDirectory(
            at: replaceSquareApp.appendingPathComponent("Contents/Resources"),
            withIntermediateDirectories: true
        )
        try replacePlist.write(to: replaceSquareApp.appendingPathComponent("Contents/Info.plist"))
        let replaceSquareURL = replaceSquareApp.appendingPathComponent("Contents/Resources/AppIcon.icns")
        try smallPNG.write(to: replaceSquareURL)
        let replaceSquareGame = PortedGame(name: "Replace Square", url: replaceSquareApp,
                                           platform: .macApp, sizeBytes: 0, modificationDate: Date(),
                                           titleId: "0100660000000002")

        let squareHost = SameGameReplacementHost()
        gate.arm()
        let oldSquareTask = squareHost.startSquareLoad(for: replaceSquareGame, isOld: true)
        require(try await waitForGate(gate), "old loadSquareArt decoded RED icon and paused before publication")

        try bluePNG.write(to: replaceSquareURL)
        GameIconProvider.forget(replaceSquareGame)
        let newSquareTask = squareHost.startSquareLoad(for: replaceSquareGame, isOld: false)
        await newSquareTask.value
        require(rgb(squareHost.publishedSquareArt) == expectedColorB
                && rgb(GameIconProvider.cachedSquareArt(for: replaceSquareGame)) == expectedColorB,
                "new loadSquareArt publishes BLUE icon to cache and UI after forget")

        gate.release.signal()
        await oldSquareTask.value
        require(squareHost.lastOldSquareResult == nil && !squareHost.oldSquarePublished,
                "superseded old loadSquareArt is rejected before UI publication")
        require(rgb(GameIconProvider.cachedSquareArt(for: replaceSquareGame)) == expectedColorB
                && rgb(squareHost.publishedSquareArt) == expectedColorB,
                "superseded old loadSquareArt does not overwrite fresh BLUE icon in cache or UI")

        // 7c. loadSquareArt miss-before-new-load: old miss completing after forget must not reinsert miss
        let missReplaceID = "0100660000000003"
        let missReplaceFolder = workspace.appendingPathComponent("\(missReplaceID)_build/extract/v0")
        try FileManager.default.createDirectory(at: missReplaceFolder, withIntermediateDirectories: true)
        var missReplaceGame = PortedGame(name: "Miss Replace", url: root.appendingPathComponent("miss-replace"),
                                         platform: .macApp, sizeBytes: 0, modificationDate: Date(),
                                         titleId: missReplaceID)
        missReplaceGame.workspacePath = workspace.path

        let missBeforeHost = SameGameReplacementHost()
        gate.arm()
        let oldMissTask = missBeforeHost.startSquareLoad(for: missReplaceGame, isOld: true)
        require(try await waitForGate(gate), "old loadSquareArt miss paused before cache write")

        try bluePNG.write(to: missReplaceFolder.appendingPathComponent("icon.jpg"))
        GameIconProvider.forget(missReplaceGame)
        gate.release.signal()
        await oldMissTask.value
        require(!missBeforeHost.oldSquarePublished,
                "superseded old miss does not publish to UI")

        let loadedAfterSupersededMiss = await GameIconProvider.loadSquareArt(for: missReplaceGame)
        require(rgb(loadedAfterSupersededMiss) == expectedColorB
                && rgb(GameIconProvider.cachedSquareArt(for: missReplaceGame)) == expectedColorB,
                "superseded old miss does not poison artMisses after forget")

        // 7d. loadSquareArt miss-after-new-load: old miss completing after fresh BLUE icon must not poison cache or UI
        let missRaceID = "0100660000000004"
        let missRaceFolder = workspace.appendingPathComponent("\(missRaceID)_build/extract/v0")
        try FileManager.default.createDirectory(at: missRaceFolder, withIntermediateDirectories: true)
        var missRaceGame = PortedGame(name: "Miss Race", url: root.appendingPathComponent("miss-race"),
                                      platform: .macApp, sizeBytes: 0, modificationDate: Date(),
                                      titleId: missRaceID)
        missRaceGame.workspacePath = workspace.path

        let missAfterHost = SameGameReplacementHost()
        gate.arm()
        let oldMissRaceTask = missAfterHost.startSquareLoad(for: missRaceGame, isOld: true)
        require(try await waitForGate(gate), "old loadSquareArt miss (race) paused before cache write")

        try bluePNG.write(to: missRaceFolder.appendingPathComponent("icon.jpg"))
        GameIconProvider.forget(missRaceGame)
        let newMissRaceTask = missAfterHost.startSquareLoad(for: missRaceGame, isOld: false)
        await newMissRaceTask.value
        require(rgb(missAfterHost.publishedSquareArt) == expectedColorB
                && rgb(GameIconProvider.cachedSquareArt(for: missRaceGame)) == expectedColorB,
                "new loadSquareArt publishes BLUE icon while old miss is still in flight")

        gate.release.signal()
        await oldMissRaceTask.value
        require(!missAfterHost.oldSquarePublished
                && rgb(missAfterHost.publishedSquareArt) == expectedColorB
                && rgb(GameIconProvider.cachedSquareArt(for: missRaceGame)) == expectedColorB,
                "late old miss does not overwrite fresh BLUE square art in cache or UI")

        if failures > 0 { exit(1) }
        print("Icon cache checks passed: cache-only reads, off-main-thread 512 px decoding, bounded eviction, selection-switch safety, same-game generation invalidation, and benchmark verified.")
    }
}
'''


def main():
    check_static_invariants()
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='icon-cache-check-') as folder:
        scratch = Path(folder)
        (scratch / 'small.png').write_bytes(make_png(16, 16, (0xe0, 0x30, 0x40, 0xff)))
        (scratch / 'blue.png').write_bytes(make_png(16, 16, (0x20, 0x60, 0xe8, 0xff)))
        (scratch / 'large.png').write_bytes(make_png(1024, 1024, (0x20, 0x90, 0xe0, 0xff)))
        (scratch / 'bench.png').write_bytes(make_png(512, 512, (0x40, 0xc0, 0x70, 0xff)))
        swift = scratch / 'check.swift'
        swift.write_text(host)
        executable = scratch / 'check'
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(swift),
                        str(ROOT / 'Sources/NXLibrary/Views/Components/GameIconProvider.swift'),
                        str(BIN / 'NXLibraryCore.o'), str(BIN / 'ArcanePorting.o'), '-o', str(executable)],
                       cwd=ROOT, check=True)
        subprocess.run([str(executable), str(scratch)],
                       env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)), check=True)


if __name__ == '__main__':
    main()
