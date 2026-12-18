import AppKit
import ArcanePorting
import NXLibraryCore
import SwiftUI

/// The selected game's backdrop art and logo for a screen: loads them after a
/// 150 ms settle (a held stick does not load every game it passes) and
/// publishes the hero for `SeleneArtBackground` and `logoTick` so the screen
/// redraws when a logo lands in `GameArtLoader`'s cache. Shared by Spotlight,
/// Collection (and Details).
@MainActor
final class SeleneHeroArt: ObservableObject {
    @Published private(set) var image: NSImage?
    /// Changes whenever `image` does; drives the crossfade.
    @Published private(set) var key = "none"
    @Published private(set) var logoTick = 0

    func heroTaskKey(_ game: PortedGame?, metadata: NintendoStoreMetadata?) -> String {
        guard let game else { return "none" }
        let remote = metadata?.headerImageURL ?? metadata?.imageURL
        return "hero|\(game.id)|\(remote?.absoluteString ?? "")|\(ArtworkPicks.shared.revision)"
    }

    func logoTaskKey(_ game: PortedGame?, metadata: NintendoStoreMetadata?) -> String {
        guard let game else { return "none" }
        return "logo|\(game.id)|\(metadata?.logoURL?.absoluteString ?? "")|\(ArtworkPicks.shared.revision)"
    }

    /// The cached logo; reading `logoTick` makes the caller's body depend on it.
    func logo(for game: PortedGame) -> NSImage? {
        _ = logoTick
        return GameArtLoader.shared.cachedLogo(for: game)
    }

    /// `current` re-reads the screen's selected game after each await.
    /// `settle` is the pause before loading; Collection waits longer so its logo leads.
    func loadHero(game: PortedGame?, current: () -> UUID?, metadata: NintendoStoreMetadata?,
                  artwork: ArtworkStore, personalizations: CatalogPersonalizations,
                  settle: UInt64 = 150_000_000, keepsWithoutGame: Bool = false) async {
        guard let game else {
            // Spotlight keeps the last game's art over a card, so coming back to that game needs no reload.
            if !keepsWithoutGame {
                image = nil
                key = "none"
            }
            return
        }
        // Loaded already, unless the player has picked new art since.
        let loadedFor = "\(game.id.uuidString)|r\(ArtworkPicks.shared.revision)|"
        if key.hasPrefix(loadedFor) { return }
        try? await Task.sleep(nanoseconds: settle)
        guard !Task.isCancelled else { return }
        let loaded = await GameArtLoader.shared.hero(
            for: game, metadata: metadata, artwork: artwork, personalizations: personalizations)
        guard !Task.isCancelled, current() == game.id else { return }
        image = loaded
        key = loaded.map { loadedFor + "\(ObjectIdentifier($0).hashValue)" } ?? "none"
    }

    func steamHeroTaskKey(_ game: CatalogGame?) -> String {
        guard let game, game.integration == .steam else { return "none" }
        return "steam-hero|\(game.id)|\(SteamPersonalizations.shared.artwork.revision)"
    }

    /// A Steam game's hero through the same image, key and crossfade as an nxnative one: the
    /// player's pick, else the automatic choice kept from last time, else a new one (`SteamBackdropChoice`:
    /// screen-shaped store art, LaunchBox's PC fan art, then the first screenshot, the library banner last). No game (or an
    /// nxnative one) leaves the image to `loadHero`.
    func loadSteamHero(game: CatalogGame?, current: () -> UUID?, artwork: ArtworkStore,
                       settle: UInt64 = 150_000_000) async {
        guard let game, game.integration == .steam else { return }
        let picks = SteamPersonalizations.shared.artwork
        let loadedFor = "\(game.id.uuidString)|s\(picks.revision)|"
        if key.hasPrefix(loadedFor) { return }
        try? await Task.sleep(nanoseconds: settle)
        guard !Task.isCancelled else { return }
        let url = await GameArtLoader.steamHeroURL(for: game, artwork: artwork)
        guard !Task.isCancelled else { return }
        // Decoded off the main thread like an nxnative hero; a lazily decoded file cost its first frame 40–60 ms.
        let loaded: NSImage? = if let url { await GameArtLoader.decodeHero(at: url) } else { nil }
        guard !Task.isCancelled, current() == game.id else { return }
        image = loaded
        key = loaded.map { loadedFor + "\(ObjectIdentifier($0).hashValue)" } ?? "none"
    }

    func hubHeroTaskKey(_ game: UnifiedHubGame?) -> String {
        guard let game else { return "none" }
        return "hub-hero|\(game.id)|\(game.preferredHeroURL?.absoluteString ?? "")|\(SteamPersonalizations.shared.artwork.revision)"
    }

    static func hubHeroCacheKey(gameID: UUID, revision: Int) -> NSString {
        "hub-hero|\(gameID.uuidString)|\(revision)" as NSString
    }

    /// Loads full-screen hero backdrop art for a UnifiedHubGame (prefers instant 0ms local Steam
    /// librarycache files, falling back cleanly to Steam CDN / Epic artwork decoded off the main thread).
    func loadHubHero(game: UnifiedHubGame?, current: () -> UUID?, settle: UInt64 = 120_000_000) async {
        guard let game else { return }
        let revision = SteamPersonalizations.shared.artwork.revision
        let loadedFor = "\(game.id.uuidString)|hub\(revision)|"
        if key.hasPrefix(loadedFor) { return }
        try? await Task.sleep(nanoseconds: settle)
        guard !Task.isCancelled, current() == game.id else { return }
        let cacheKey = Self.hubHeroCacheKey(gameID: game.id, revision: revision)
        if let cached = GameArtLoader.shared.steamArt.object(forKey: cacheKey) {
            image = cached
            key = loadedFor + "\(ObjectIdentifier(cached).hashValue)"
            return
        }
        // A game without art of its own shows the wallpaper, never the previous game's backdrop.
        guard let url = game.preferredHeroURL else { image = nil; key = "none"; return }
        let loaded: NSImage?
        if url.isFileURL {
            loaded = await GameArtLoader.decodeHero(at: url)
        } else if let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled {
            loaded = await GameArtLoader.decode(data: data, maxPixelSize: 2560)
        } else {
            loaded = nil
        }
        guard !Task.isCancelled, current() == game.id else { return }
        if let loaded { GameArtLoader.shared.steamArt.setObject(loaded, forKey: cacheKey) }
        image = loaded
        key = loaded.map { loadedFor + "\(ObjectIdentifier($0).hashValue)" } ?? "none"
    }

    func loadLogo(game: PortedGame?, metadata: NintendoStoreMetadata?,
                  artwork: ArtworkStore, personalizations: CatalogPersonalizations) async {
        guard let game, GameArtLoader.shared.cachedLogo(for: game) == nil else { return }
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !Task.isCancelled else { return }
        let loaded = await GameArtLoader.shared.logo(
            for: game, metadata: metadata, artwork: artwork, personalizations: personalizations)
        guard loaded != nil, !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.3)) { logoTick += 1 }
    }
}
