#!/usr/bin/env python3
"""Check off-thread decoding, TileArtMemo caching, and hero cache invalidation for UnifiedHubGame artwork.

Compiles the real GameArtLoader, TileArtMemo, SeleneHeroArt, and UnifiedHubTileArtwork without
windows, network, or player data. Includes a 12-tile local artwork benchmark comparing synchronous
NSImage(contentsOf:) against warm TileArtMemo redraws and off-thread hero decoding.
"""
import os
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def check_static_invariants():
    hub_info = (ROOT / 'Sources/NXLibrary/GamePort/UnifiedHubSpotlightInfo.swift').read_text()
    tile_view = hub_info[hub_info.index('struct UnifiedHubTileArtwork: View'):]
    assert 'NSImage(contentsOf:' not in tile_view, 'UnifiedHubTileArtwork must not call NSImage(contentsOf:)'
    assert 'AsyncImage(' not in tile_view, 'UnifiedHubTileArtwork must not call AsyncImage('

    windows_console = (ROOT / 'Sources/NXLibrary/GamePort/WindowsGamesConsoleView.swift').read_text()
    assert 'AsyncImage(' not in windows_console, 'WindowsGamesConsoleView must not call AsyncImage('

    played = (ROOT / 'Sources/NXLibrary/Views/Spotlight/GameArtLoader+Played.swift').read_text()
    assert 'NSImage(data:' not in played, 'GameArtLoader+Played must not call NSImage(data:)'
    assert 'URLSession.shared' not in played, 'GameArtLoader+Played must not call URLSession.shared'

    hero = (ROOT / 'Sources/NXLibrary/Views/Spotlight/SeleneHeroArt.swift').read_text()
    assert 'NSImage(data:' not in hero, 'SeleneHeroArt must not call NSImage(data:)'
    assert 'URLSession.shared' not in hero, 'SeleneHeroArt must not call URLSession.shared'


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


def main():
    check_static_invariants()
    from products import BIN

    with tempfile.TemporaryDirectory(prefix='arcane-hub-artwork-cache-') as temporary:
        scratch = Path(temporary)

        # Extract real TileArtMemo from SpotlightTileArtwork.swift
        spotlight_art = (ROOT / 'Sources/NXLibrary/Views/Components/SpotlightTileArtwork.swift').read_text()
        tile_memo_src = 'import AppKit\n\n' + spotlight_art[spotlight_art.index('enum TileArtMemo {'):]
        (scratch / 'TileArtMemo.swift').write_text(tile_memo_src)

        # Extract real UnifiedHubTileArtwork from UnifiedHubSpotlightInfo.swift
        hub_info = (ROOT / 'Sources/NXLibrary/GamePort/UnifiedHubSpotlightInfo.swift').read_text()
        hub_tile_src = (
            'import SwiftUI\nimport AppKit\nimport NXLibraryCore\n\n'
            + hub_info[hub_info.index('struct UnifiedHubTileArtwork: View'):]
                .replace('SteamPersonalizations.shared.artwork', 'Fixture.steamPicks')
                .replace('private ', '')
        )
        (scratch / 'UnifiedHubTileArtwork.swift').write_text(hub_tile_src)

        # Real SeleneHeroArt.swift with isolated picks
        selene_hero_src = (
            (ROOT / 'Sources/NXLibrary/Views/Spotlight/SeleneHeroArt.swift').read_text()
            .replace('SteamPersonalizations.shared.artwork', 'Fixture.steamPicks')
            .replace('ArtworkPicks.shared', 'Fixture.nativePicks')
        )
        (scratch / 'SeleneHeroArt.swift').write_text(selene_hero_src)

        # Generate fixture PNGs: large image for downsampling, distinct covers/heroes, and 12-tile benchmark fixture
        (scratch / 'large.png').write_bytes(make_png(1200, 800, (0x20, 0x80, 0xe0, 0xff)))
        (scratch / 'cover_a.png').write_bytes(make_png(600, 900, (0xe0, 0x30, 0x60, 0xff)))
        (scratch / 'cover_b.png').write_bytes(make_png(600, 900, (0x30, 0xd0, 0x70, 0xff)))
        (scratch / 'hero_a.png').write_bytes(make_png(1600, 900, (0x40, 0x50, 0xf0, 0xff)))
        (scratch / 'hero_b.png').write_bytes(make_png(1600, 900, (0xf0, 0xa0, 0x20, 0xff)))

        tiles_dir = scratch / 'tiles'
        tiles_dir.mkdir()
        for idx in range(12):
            (tiles_dir / f'tile_{idx}.png').write_bytes(
                make_png(600, 900, ((idx * 20) % 255, (idx * 37) % 255, (idx * 53) % 255, 0xff))
            )

        host = scratch / 'check.swift'
        host.write_text(r'''
import SwiftUI
import AppKit
import Foundation
@testable import NXLibraryCore
@testable import ArcanePorting

@MainActor enum Fixture {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1])
    static let nativePicks = ArtworkPicks(directory: root.appendingPathComponent("native-picks"))
    static let steamPicks = SteamPersonalizationStore(directory: root.appendingPathComponent("steam-picks"))
    static let artwork = ArtworkStore(cacheDirectory: root.appendingPathComponent("artwork"))
}

@MainActor enum Capture { static var image: NSImage? }
struct Image: View {
    init(nsImage: NSImage) { Capture.image = nsImage }
    init(systemName: String) { Capture.image = nil }
    func resizable() -> Self { self }
    var body: some View { Color.clear }
}

enum SeleneTheme {
    static var success: Color { .green }
    static var danger: Color { .red }
    static var untested: Color { .orange }
    static var ink: Color { .white }
    static var ink60: Color { .white.opacity(0.60) }
    static var ink25: Color { .white.opacity(0.25) }
}

@MainActor enum AppViewModel {
    static var automaticIconArtwork: ArtworkStore { Fixture.artwork }
}

@MainActor enum OnlineArtwork {
    static func find(names: [String], slot: ArtworkSlot? = nil,
                     platform: CriticRatingQuery.Platform = .switch) async -> [ArtworkCandidate] { [] }
}

extension GameArtLoader {
    static func steamHeroURL(for game: CatalogGame, artwork: ArtworkStore) async -> URL? { nil }
}

struct UnifiedHubGame: Identifiable, Equatable {
    let id: UUID
    let title: String
    let runnerBadge = "PowerKit"
    let storeBadge = "Steam"
    let isReady = true
    let supportsMacOS = false
    let artworkKey: String
    let localTileURL: URL?
    let localHeroURL: URL?
    let steamHeaderURL: URL? = nil

    @MainActor
    func pickedArtwork(_ slot: ArtworkSlot) -> URL? {
        Fixture.steamPicks.url(titleID: artworkKey, slot: slot)
    }

    @MainActor
    var preferredTileURL: URL? {
        pickedArtwork(.cover) ?? localTileURL
    }

    @MainActor
    var preferredHeroURL: URL? {
        pickedArtwork(.background) ?? localHeroURL
    }
}

@main struct Check {
    @MainActor static func main() async throws {
        var failures = 0
        func require(_ condition: Bool, _ message: String) {
            if condition { print("PASS: " + message) }
            else { failures += 1; print("FAIL: " + message) }
        }
        func draw<V: View>(_ view: V) -> NSImage? {
            Capture.image = nil
            _ = view.body
            return Capture.image
        }

        let root = Fixture.root

        // 1. GameArtLoader.decode(data:maxPixelSize:) downsamples off the main thread
        let largeData = try Data(contentsOf: root.appendingPathComponent("large.png"))
        let decodedDataImage = await GameArtLoader.decode(data: largeData, maxPixelSize: 256)
        require(decodedDataImage != nil, "GameArtLoader.decode(data:maxPixelSize:) returns an NSImage")
        if let img = decodedDataImage {
            let maxDim = max(img.size.width, img.size.height)
            require(maxDim <= 256 && maxDim > 0, "decode(data:maxPixelSize:) downsamples to maxPixelSize (\(Int(img.size.width))x\(Int(img.size.height)))")
        }
        let invalidDecoded = await GameArtLoader.decode(data: Data("not-an-image".utf8), maxPixelSize: 256)
        require(invalidDecoded == nil, "decode(data:maxPixelSize:) returns nil for invalid data")

        // 2. UnifiedHubTileArtwork: cold body shows placeholder (no synchronous NSImage(contentsOf:)),
        // async decode populates TileArtMemo at 512 px (square) and 900 px (portrait), warm redraw hits cache,
        // and picks.revision invalidates cache.
        let coverA = root.appendingPathComponent("cover_a.png")
        let coverBData = try Data(contentsOf: root.appendingPathComponent("cover_b.png"))
        let game = UnifiedHubGame(id: UUID(), title: "Hub Fixture", artworkKey: "windows-steam-42",
                                  localTileURL: coverA, localHeroURL: root.appendingPathComponent("hero_a.png"))

        let coldPortrait = UnifiedHubTileArtwork(game: game, width: 180, height: 270, showsBadge: false)
        require(draw(coldPortrait) == nil, "cold UnifiedHubTileArtwork body shows placeholder without synchronous decode")
        require(coldPortrait.tileDecodeMaxPixelSize == 900, "portrait UnifiedHubTileArtwork decodes at 900 px")

        let portraitKey = coldPortrait.localTileKey(for: coverA)
        await coldPortrait.loadLocalTile(for: coverA, key: portraitKey)
        let warmPortrait = UnifiedHubTileArtwork(game: game, width: 180, height: 270, showsBadge: false)
        let warmPortraitImage = draw(warmPortrait)
        require(warmPortraitImage != nil, "warm portrait UnifiedHubTileArtwork paints immediately from TileArtMemo")

        let coldSquare = UnifiedHubTileArtwork(game: game, side: 160)
        require(coldSquare.tileDecodeMaxPixelSize == 512, "square UnifiedHubTileArtwork decodes at 512 px")
        require(draw(coldSquare) == nil, "square tile uses distinct size-class cache key from portrait tile")
        let squareKey = coldSquare.localTileKey(for: coverA)
        await coldSquare.loadLocalTile(for: coverA, key: squareKey)
        let warmSquareImage = draw(UnifiedHubTileArtwork(game: game, side: 160))
        require(warmSquareImage != nil, "warm square UnifiedHubTileArtwork paints immediately from TileArtMemo")
        if let sq = warmSquareImage {
            require(max(sq.size.width, sq.size.height) <= 512, "square tile image is downsampled to <= 512 px")
        }

        // Invalidate tile cache by saving a personal pick (bumps picks.revision)
        try Fixture.steamPicks.save(fields: [:], images: [.cover: coverBData], automatic: [], titleID: game.artworkKey)
        let afterPickPortrait = UnifiedHubTileArtwork(game: game, width: 180, height: 270, showsBadge: false)
        require(draw(afterPickPortrait) == nil, "picks.revision increment invalidates cached portrait tile")
        if let pickedURL = game.preferredTileURL {
            await afterPickPortrait.loadLocalTile(for: pickedURL, key: afterPickPortrait.localTileKey(for: pickedURL))
            let updatedImage = draw(UnifiedHubTileArtwork(game: game, width: 180, height: 270, showsBadge: false))
            require(updatedImage != nil && updatedImage !== warmPortraitImage, "new pick decodes and replaces cached tile")
        } else {
            require(false, "preferredTileURL should resolve saved cover pick")
        }

        // 3. SeleneHeroArt.loadHubHero caches in GameArtLoader.shared.steamArt and invalidates on picks.revision
        let heroArt1 = SeleneHeroArt()
        await heroArt1.loadHubHero(game: game, current: { game.id }, settle: 0)
        let firstHero = heroArt1.image
        let heroKey1 = SeleneHeroArt.hubHeroCacheKey(gameID: game.id, revision: Fixture.steamPicks.revision)
        require(firstHero != nil, "loadHubHero decodes hero artwork")
        require(GameArtLoader.shared.steamArt.object(forKey: heroKey1) === firstHero,
                "loadHubHero stores decoded hero in GameArtLoader.shared.steamArt")

        // Remove the source file on disk: a second lookup at the same revision must return the cached NSImage without re-decoding
        try FileManager.default.removeItem(at: root.appendingPathComponent("hero_a.png"))
        let heroArt2 = SeleneHeroArt()
        await heroArt2.loadHubHero(game: game, current: { game.id }, settle: 0)
        require(heroArt2.image === firstHero, "second loadHubHero lookup returns cached hero without re-decoding")

        // Bump picks.revision with a new background pick -> old cache entry is invalidated
        let heroBData = try Data(contentsOf: root.appendingPathComponent("hero_b.png"))
        try Fixture.steamPicks.save(fields: [:], images: [.background: heroBData], automatic: [], titleID: game.artworkKey)
        let heroArt3 = SeleneHeroArt()
        await heroArt3.loadHubHero(game: game, current: { game.id }, settle: 0)
        require(heroArt3.image != nil && heroArt3.image !== firstHero,
                "picks.revision increment invalidates cached hub hero and decodes new pick")

        // 4. 12-tile local artwork fixture benchmark (baseline sync NSImage(contentsOf:) vs warm TileArtMemo)
        let tileURLs = (0..<12).map { root.appendingPathComponent("tiles/tile_\($0).png") }
        let benchGames = tileURLs.enumerated().map { idx, url in
            UnifiedHubGame(id: UUID(), title: "Bench \(idx)", artworkKey: "bench-\(idx)",
                           localTileURL: url, localHeroURL: nil)
        }
        let syncStart = CFAbsoluteTimeGetCurrent()
        for url in tileURLs {
            if let img = NSImage(contentsOf: url) {
                _ = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
        let syncMs = (CFAbsoluteTimeGetCurrent() - syncStart) * 1000.0

        for g in benchGames {
            let tile = UnifiedHubTileArtwork(game: g, width: 180, height: 270, showsBadge: false)
            if let url = g.preferredTileURL {
                await tile.loadLocalTile(for: url, key: tile.localTileKey(for: url))
            }
        }
        let warmStart = CFAbsoluteTimeGetCurrent()
        var warmHits = 0
        for g in benchGames {
            let tile = UnifiedHubTileArtwork(game: g, width: 180, height: 270, showsBadge: false)
            if draw(tile) != nil { warmHits += 1 }
        }
        let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000.0
        require(warmHits == 12, "all 12 benchmark tiles painted from warm TileArtMemo")
        print(String(format: "BENCHMARK: 12-tile sync NSImage(contentsOf:) = %.2f ms, warm TileArtMemo body = %.2f ms", syncMs, warmMs))

        exit(failures == 0 ? 0 : 1)
    }
}
''')

        executable = scratch / 'check'
        subprocess.run(
            [
                'xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN),
                str(host),
                str(scratch / 'TileArtMemo.swift'),
                str(ROOT / 'Sources/NXLibrary/Views/Components/BoundedRemoteImage.swift'),
                str(ROOT / 'Sources/NXLibrary/Views/Theme/SeleneCanvasEnvironment.swift'),
                str(ROOT / 'Sources/NXLibrary/Views/Components/SeleneStatusIndicator.swift'),
                str(scratch / 'UnifiedHubTileArtwork.swift'),
                str(scratch / 'SeleneHeroArt.swift'),
                str(ROOT / 'Sources/NXLibrary/Views/Spotlight/GameArtLoader.swift'),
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
