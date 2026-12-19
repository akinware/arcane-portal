import AppKit
import CryptoKit
import Foundation
import GamePortKit
import NXLibraryCore

/// One unified PC/Mac game tile displayed directly on Arcane's main Spotlight carousel.
/// Combines GamePort PowerKit profiles, CrossOver bottle games, signed-in Mac Steam owned games,
/// Battle.net, Epic Games, GOG, and Heroic installs into a single native console row.
struct UnifiedHubGame: Identifiable, Equatable, @unchecked Sendable {
    enum Kind: Equatable, @unchecked Sendable {
        case profile(Profile, Recipe?)
        case ownedSteam(OwnedSteamGame, Recipe?)
        case crossOverBottle(CrossOverBottleLaunchItem)
        /// A game in Highball's library, started by Highball with its own settings.
        case highball(HighballGame)
        case storefront(StorefrontGame)
    }

    let id: UUID
    let title: String
    let runnerBadge: String
    let storeBadge: String
    let isReady: Bool
    let supportsMacOS: Bool
    /// Every count of the game's play combined (`counting`).
    var playtimeMinutes: Int
    var lastPlayed: Date?
    let steamAppID: Int?
    let localArtwork: LocalSteamArtwork?
    let remotePosterURL: URL?
    let remoteHeroURL: URL?
    let remoteLogoURL: URL?
    let antiCheat: AntiCheatEntry?
    let kind: Kind
    /// The game's own name when `title` is one the player gave it (in Highball): the `.exe` is looked for by this one.
    var ownTitle: String? = nil

    /// The name the game's files go by: a hint for finding its program among the others in its folder.
    var filesTitle: String { ownTitle ?? title }

    /// The game's play time from every count of it: Mac Steam's (already in), the count of the launcher that runs
    /// it (a Windows Steam, Highball, GamePort), and Arcane's own sessions (`HubPlayWatch`). They count the same
    /// play, so the largest total and the latest date win, never their sum. Arcane's own covers a game no launcher
    /// counts (CrossOver, Epic, GOG) and a session its launcher has not written yet.
    func counting(_ launcher: LauncherPlaytime?, history: PlaySessionStore?) -> UnifiedHubGame {
        var count = LauncherPlaytime(seconds: TimeInterval(playtimeMinutes * 60), lastPlayed: lastPlayed).combined(with: launcher)
        if let history {
            count = count.combined(with: LauncherPlaytime(seconds: history.totalDuration(for: id),
                                                          lastPlayed: history.lastPlayed(for: id)))
        }
        var game = self
        game.playtimeMinutes = count.minutes
        game.lastPlayed = count.lastPlayed
        return game
    }

    /// Deterministic UUID derived from a canonical string key so Spotlight's selection and saved
    /// row order remain stable across restarts.
    static func stableUUID(for key: String) -> UUID {
        let digest = SHA256.hash(data: Data(key.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// The key of the player's own art (Game Options → Change Artwork), kept with Steam games' picks.
    /// A Steam game keeps its art by AppID, so the pick survives setting it up in GamePort.
    var artworkKey: String {
        steamAppID.map { "windows-steam-\($0)" } ?? "windows-\(id.uuidString)"
    }

    /// The art the player chose for this slot, if any.
    @MainActor
    func pickedArtwork(_ slot: ArtworkSlot) -> URL? {
        SteamPersonalizations.shared.artwork.url(titleID: artworkKey, slot: slot)
    }

    /// A Steam-shaped record for Spotlight's page below the head (About this game, Details, More like this),
    /// read from the store by AppID like a Steam game's. Nothing on this Mac is attached to it.
    var steamPageRecord: CatalogGame? {
        guard let appID = steamAppID.flatMap({ UInt32(exactly: $0) }) else { return nil }
        return CatalogGame(steam: SteamCatalogGame(id: id, appID: appID, name: title))
    }

    @MainActor
    var preferredTileURL: URL? {
        pickedArtwork(.cover) ?? localArtwork?.poster ?? localArtwork?.header ?? remotePosterURL
    }

    /// Steam's wide header: almost every app has one, unlike the portrait library cover.
    var steamHeaderURL: URL? {
        steamAppID.flatMap { URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\($0)/header.jpg") }
    }

    @MainActor
    var preferredHeroURL: URL? {
        pickedArtwork(.background) ?? localArtwork?.hero ?? localArtwork?.header ?? remoteHeroURL
    }

    @MainActor
    var preferredLogoURL: URL? {
        pickedArtwork(.logo) ?? localArtwork?.logo ?? remoteLogoURL
    }

    var playtimeSummary: String? {
        guard playtimeMinutes > 0 else { return nil }
        if playtimeMinutes < 60 { return "\(playtimeMinutes) min played" }
        let hours = Double(playtimeMinutes) / 60.0
        return String(format: "%.1f hrs played", hours)
    }

    /// Builds the deduplicated unified carousel list, ready games first, then owned Steam/Epic/GOG titles
    /// ordered by most recently played / playtime.
    static func buildAll(
        profiles: [Profile],
        recipes: [Recipe],
        externalEnv: ExternalEnvironment,
        crossOverInstallation: CrossOverInstallation?,
        crossOverGames: [CrossOverBottleLaunchItem],
        storefrontGames: [StorefrontGame],
        epicLibrary: [StorefrontGame],
        gogLibrary: [StorefrontGame] = [],
        steamDepot: SteamDepotManager
    ) -> [UnifiedHubGame] {
        let recipeByID = Dictionary(recipes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let recipeByAppID = Dictionary(recipes.compactMap { r in r.steamAppID.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        let ownedByAppID = Dictionary(externalEnv.macSteamOwnedGames.map { ($0.appID, $0) }, uniquingKeysWith: { a, _ in a })
        let cxLabel = crossOverInstallation.map { "CrossOver \($0.version ?? "")".trimmingCharacters(in: .whitespaces) } ?? "PowerKit"

        var items: [UnifiedHubGame] = []
        var seenAppIDs = Set<Int>()

        func steamRemoteURLs(_ appID: Int?) -> (poster: URL?, hero: URL?, logo: URL?) {
            guard let id = appID else { return (nil, nil, nil) }
            return (
                URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(id)/library_600x900_2x.jpg"),
                URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(id)/library_hero.jpg"),
                URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(id)/logo.png")
            )
        }

        // 1. Ready GamePort profiles (Steam, Battle.net, etc.)
        for profile in profiles {
            let recipe = profile.recipeID.flatMap { recipeByID[$0] }
            let appID = recipe?.steamAppID
            if let appID { seenAppIDs.insert(appID) }
            let owned = appID.flatMap { ownedByAppID[$0] }
            let localArt = appID.map { ExternalDiscovery.localSteamArtwork(appID: $0) }
            let remote = steamRemoteURLs(appID)
            let ac = recipe.flatMap { AntiCheatDB.bundled.entry(for: $0) } ?? appID.flatMap { AntiCheatDB.bundled.entry(steamAppID: $0) }
            let runner = profile.engineID == CrossOverInstallation.engineID ? cxLabel : "PowerKit"
            // A game added by hand (Add Game → Add a Windows game) comes from no store.
            let store = recipe?.launch == .battlenet ? "Battle.net" : (recipe == nil && profile.program != nil ? "Windows" : "Steam")
            items.append(UnifiedHubGame(
                id: stableUUID(for: "hub:profile:\(profile.id)"),
                title: recipe?.title ?? profile.title,
                runnerBadge: runner,
                storeBadge: store,
                isReady: true,
                supportsMacOS: owned?.supportsMacOS ?? false,
                playtimeMinutes: owned?.playtimeMinutes ?? 0,
                lastPlayed: owned?.lastPlayed,
                steamAppID: appID,
                localArtwork: localArt,
                remotePosterURL: remote.poster,
                remoteHeroURL: remote.hero,
                remoteLogoURL: remote.logo,
                antiCheat: ac,
                kind: .profile(profile, recipe)
            ))
        }

        // 2. Existing CrossOver bottle games (1-click Play)
        for cxItem in crossOverGames {
            var appID: Int? = nil
            if case .steam(let id) = cxItem.kind {
                appID = id
                if seenAppIDs.contains(id) { continue }
                seenAppIDs.insert(id)
            }
            let owned = appID.flatMap { ownedByAppID[$0] }
            let localArt = appID.map { ExternalDiscovery.localSteamArtwork(appID: $0) }
            let remote = steamRemoteURLs(appID)
            let ac = appID.flatMap { AntiCheatDB.bundled.entry(steamAppID: $0) }
            items.append(UnifiedHubGame(
                id: stableUUID(for: "hub:cx:\(cxItem.id)"),
                title: cxItem.title,
                runnerBadge: cxLabel,
                storeBadge: "CrossOver · \(cxItem.bottleName)",
                isReady: true,
                supportsMacOS: owned?.supportsMacOS ?? false,
                playtimeMinutes: owned?.playtimeMinutes ?? 0,
                lastPlayed: owned?.lastPlayed,
                steamAppID: appID,
                localArtwork: localArt,
                remotePosterURL: remote.poster,
                remoteHeroURL: remote.hero,
                remoteLogoURL: remote.logo,
                antiCheat: ac,
                kind: .crossOverBottle(cxItem)
            ))
        }

        // 2b. Games in Highball's library (Play asks Highball to start them)
        if externalEnv.highballApp != nil {
            for game in externalEnv.highballGames {
                let appID = game.steamAppID
                if let appID {
                    if seenAppIDs.contains(appID) { continue }
                    seenAppIDs.insert(appID)
                }
                let owned = appID.flatMap { ownedByAppID[$0] }
                let remote = steamRemoteURLs(appID)
                items.append(UnifiedHubGame(
                    id: stableUUID(for: "hub:highball:\(game.id)"),
                    title: game.displayTitle,
                    runnerBadge: "Highball",
                    storeBadge: appID == nil ? "Highball · \(game.environment)" : "Steam",
                    isReady: true,
                    supportsMacOS: owned?.supportsMacOS ?? false,
                    playtimeMinutes: owned?.playtimeMinutes ?? 0,
                    lastPlayed: owned?.lastPlayed,
                    steamAppID: appID,
                    localArtwork: appID.map { ExternalDiscovery.localSteamArtwork(appID: $0) },
                    remotePosterURL: remote.poster,
                    remoteHeroURL: remote.hero,
                    remoteLogoURL: remote.logo,
                    antiCheat: appID.flatMap { AntiCheatDB.bundled.entry(steamAppID: $0) },
                    kind: .highball(game),
                    ownTitle: game.customName == nil ? nil : game.title
                ))
            }
        }

        // 3. Installed Epic / GOG / Heroic games + owned Epic / GOG games
        items.append(contentsOf: storefrontItems(
            storefrontGames: storefrontGames,
            epicLibrary: epicLibrary,
            gogLibrary: gogLibrary,
            crossOverInstallation: crossOverInstallation
        ))

        // 4. The Mac Steam library: played games (localconfig.vdf, with Steam's play time), then the never-played rest
        // (Steam's library cache), enriched with appinfo.vdf titles & OS support
        for owned in externalEnv.macSteamOwnedGames + externalEnv.macSteamLibraryGames {
            guard !seenAppIDs.contains(owned.appID) else { continue }
            let recipe = recipeByAppID[owned.appID]
            guard let title = owned.title ?? recipe?.title, !title.isEmpty else { continue }
            seenAppIDs.insert(owned.appID)
            let localArt = ExternalDiscovery.localSteamArtwork(appID: owned.appID)
            let remote = steamRemoteURLs(owned.appID)
            let ac = recipe.flatMap { AntiCheatDB.bundled.entry(for: $0) } ?? AntiCheatDB.bundled.entry(steamAppID: owned.appID)
            let depotReady = steamDepot.downloadedExecutable(appID: owned.appID, preferredName: title) != nil
            // Any install in Mac Steam plays: the Mac version natively, a Windows version the way Mac Steam was set up.
            let macInstalled = externalEnv.macSteamGame(appID: owned.appID) != nil
            let windowsInMacSteam = externalEnv.macSteamWindowsGame(appID: owned.appID) != nil
            let runner: String
            if owned.supportsMacOS && externalEnv.macSteamNativeGame(appID: owned.appID) != nil {
                runner = "Mac Native"
            } else if windowsInMacSteam {
                runner = externalEnv.notProtonInstalled ? "Mac Steam · NotProton" : "Mac Steam"
            } else if owned.supportsMacOS {
                runner = "Mac Native · \(cxLabel)"
            } else {
                runner = cxLabel
            }
            items.append(UnifiedHubGame(
                id: stableUUID(for: "hub:steam:\(owned.appID)"),
                title: title,
                runnerBadge: runner,
                storeBadge: "Steam",
                isReady: macInstalled || depotReady,
                supportsMacOS: owned.supportsMacOS,
                playtimeMinutes: owned.playtimeMinutes,
                lastPlayed: owned.lastPlayed,
                steamAppID: owned.appID,
                localArtwork: localArt,
                remotePosterURL: remote.poster,
                remoteHeroURL: remote.hero,
                remoteLogoURL: remote.logo,
                antiCheat: ac,
                kind: .ownedSteam(owned, recipe)
            ))
        }

        return items
    }

    /// Pure in-memory construction of section 3 (installed Epic / GOG / Heroic games + owned Epic / GOG games).
    static func storefrontItems(
        storefrontGames: [StorefrontGame],
        epicLibrary: [StorefrontGame],
        gogLibrary: [StorefrontGame] = [],
        crossOverInstallation: CrossOverInstallation?
    ) -> [UnifiedHubGame] {
        let cxLabel = crossOverInstallation.map { "CrossOver \($0.version ?? "")".trimmingCharacters(in: .whitespaces) } ?? "PowerKit"
        let libraryArtworkByID: [String: URL] = Dictionary(
            (epicLibrary + gogLibrary).compactMap { g in g.artworkURL.map { (g.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var seenStoreIDs = Set<String>()
        var result: [UnifiedHubGame] = []
        for game in storefrontGames + epicLibrary + gogLibrary {
            guard seenStoreIDs.insert(game.id).inserted else { continue }
            let artwork = game.artworkURL ?? libraryArtworkByID[game.id]
            let safeArtworkURL = artwork.flatMap { RemoteMediaURL.isPublicHTTPS($0) ? $0 : nil }
            result.append(UnifiedHubGame(
                id: stableUUID(for: "hub:store:\(game.id)"),
                title: game.title,
                runnerBadge: cxLabel,
                storeBadge: game.store.displayName,
                isReady: game.isInstalled,
                supportsMacOS: false,
                playtimeMinutes: 0,
                lastPlayed: nil,
                steamAppID: nil,
                localArtwork: nil,
                remotePosterURL: safeArtworkURL,
                remoteHeroURL: safeArtworkURL,
                remoteLogoURL: nil,
                antiCheat: nil,
                kind: .storefront(game)
            ))
        }
        return result
    }

    /// Replaces only the `.storefront` slice in a cached base `UnifiedHubGame` array without re-probing
    /// local Steam artwork or depots, preserving exact section ordering (profiles, CrossOver, Highball,
    /// storefronts, owned Steam).
    static func replacingStorefrontItems(
        in base: [UnifiedHubGame],
        storefrontGames: [StorefrontGame],
        epicLibrary: [StorefrontGame],
        gogLibrary: [StorefrontGame] = [],
        crossOverInstallation: CrossOverInstallation?
    ) -> [UnifiedHubGame] {
        let replacement = storefrontItems(
            storefrontGames: storefrontGames,
            epicLibrary: epicLibrary,
            gogLibrary: gogLibrary,
            crossOverInstallation: crossOverInstallation
        )
        var beforeStorefronts: [UnifiedHubGame] = []
        var afterStorefronts: [UnifiedHubGame] = []
        beforeStorefronts.reserveCapacity(base.count)
        for item in base {
            switch item.kind {
            case .profile, .crossOverBottle, .highball:
                beforeStorefronts.append(item)
            case .storefront:
                continue
            case .ownedSteam:
                afterStorefronts.append(item)
            }
        }
        return beforeStorefronts + replacement + afterStorefronts
    }
}
