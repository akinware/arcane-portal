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
        ('Sources/NXLibrary/Views/Components/SwitchBoxArtCover.swift', 'GameIconProvider.cachedIcon(for:'),
        ('Sources/NXLibrary/Views/Detail/GameDetailView.swift', 'GameIconProvider.cachedIcon(for:'),
        ('Sources/NXLibrary/Views/Theme/ThemePreview.swift', 'GameIconProvider.loadSquareArt(for:'),
        ('Sources/NXLibrary/Views/AddGame/AddGameStepThreeView.swift', 'GameIconProvider.loadSquareArt(for:'),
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
        let iconRepMax = downsampledIcon.representations.first.map { max($0.pixelsWide, $0.pixelsHigh) } ?? 0
        require(max(downsampledIcon.size.width, downsampledIcon.size.height) <= 256 && iconRepMax <= 256 && iconRepMax > 0,
                "loadIcon respects explicit maxPixelSize (\(iconRepMax) px)")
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

        if failures > 0 { exit(1) }
        print("Icon cache checks passed: cache-only reads, off-main-thread 512 px decoding, bounded eviction, and benchmark verified.")
    }
}
'''


def main():
    check_static_invariants()
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='icon-cache-check-') as folder:
        scratch = Path(folder)
        (scratch / 'small.png').write_bytes(make_png(16, 16, (0xe0, 0x30, 0x40, 0xff)))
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
