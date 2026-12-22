import AppKit
import ImageIO
import NXLibraryCore
import ArcanePorting

/// The installed app has the game's icon. Before a build succeeds, use the
/// icon nxnative already extracted into the workspace instead of the generic
/// folder icon.
enum GameIconProvider {
    static let iconCacheCountLimit = 200
    static let iconCacheCostLimit = 64 * 1024 * 1024
    static let artCacheCountLimit = 200
    static let artCacheCostLimit = 64 * 1024 * 1024
    static let missCacheCountLimit = 500
    static let defaultMaxPixelSize = 512

    /// Test hook invoked inside detached decode tasks after decoding and before publication so verification
    /// checks can assert `!Thread.isMainThread` and deterministically gate overlapping old/new decodes.
    static var onBackgroundDecode: (@Sendable () -> Void)?

    private final class GenerationState: @unchecked Sendable {
        private let lock = NSLock()
        private var generations: [String: UInt64] = [:]

        func generation(for key: String) -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return generations[key, default: 0]
        }

        func read<T>(for key: String, lookup: () -> T?) -> (value: T?, generation: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            return (lookup(), generations[key, default: 0])
        }

        @discardableResult
        func invalidate(key: String, cleanup: () -> Void) -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            let next = generations[key, default: 0] &+ 1
            generations[key] = next
            cleanup()
            return next
        }

        func commitIfCurrent(generation: UInt64, for key: String, write: () -> Void) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard generations[key, default: 0] == generation else { return false }
            write()
            return true
        }
    }

    private static let state = GenerationState()

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = iconCacheCountLimit
        cache.totalCostLimit = iconCacheCostLimit
        return cache
    }()

    private static let artCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = artCacheCountLimit
        cache.totalCostLimit = artCacheCostLimit
        return cache
    }()

    /// Games with no square art, by where it was looked for: a tile redraws often, and a game with no icon would
    /// otherwise read its app and workspace from disk on every draw. Building the game moves it to its app, a new key.
    private static let artMisses: NSCache<NSString, NSNull> = {
        let cache = NSCache<NSString, NSNull>()
        cache.countLimit = missCacheCountLimit
        return cache
    }()

    private static func missKey(_ game: PortedGame) -> NSString {
        "\(game.uniqueKey)|\(game.url.path)|\(game.workspacePath ?? "")" as NSString
    }

    private static func imageCost(_ image: NSImage) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return rep.pixelsWide * rep.pixelsHigh * 4
        }
        let width = max(Int(image.size.width.rounded()), 1)
        let height = max(Int(image.size.height.rounded()), 1)
        return width * height * 4
    }

    /// Monotonic per-game generation bumped by `forget(_:)` so superseded in-flight decodes cannot publish
    /// stale icons or misses to the shared caches or UI.
    static func generation(for game: PortedGame) -> UInt64 {
        state.generation(for: game.uniqueKey)
    }

    /// Zero-I/O in-memory lookup for the game's cached fallback icon.
    static func cachedIcon(for game: PortedGame) -> NSImage? {
        cache.object(forKey: game.uniqueKey as NSString)
    }

    /// Zero-I/O in-memory lookup for the game's cached square icon art.
    static func cachedSquareArt(for game: PortedGame) -> NSImage? {
        artCache.object(forKey: game.uniqueKey as NSString)
    }

    /// The app's icon changed (`AppIconWriter`): advance the key's generation so any in-flight
    /// detached decodes are rejected, and drop current cached icons and misses.
    static func forget(_ game: PortedGame) {
        let cacheKey = game.uniqueKey
        let nsKey = cacheKey as NSString
        let miss = missKey(game)
        state.invalidate(key: cacheKey) {
            cache.removeObject(forKey: nsKey)
            artCache.removeObject(forKey: nsKey)
            artMisses.removeObject(forKey: miss)
        }
    }

    /// Loads the game's icon off the main thread: `.app` bundle via `Contents/Info.plist`,
    /// then extracted `icon.jpg`, then `NSWorkspace.shared.icon(forFile:)`.
    /// Returns `nil` if `forget(_:)` invalidated this game while decoding was in flight.
    static func loadIcon(for game: PortedGame, maxPixelSize: Int = defaultMaxPixelSize) async -> NSImage? {
        let cacheKey = game.uniqueKey
        let nsKey = cacheKey as NSString
        let initial = state.read(for: cacheKey) { cache.object(forKey: nsKey) }
        if let cached = initial.value { return cached }
        let expectedGeneration = initial.generation

        let appURL = game.url
        let workspacePath = game.workspacePath
        let titleId = game.titleId
        let hook = onBackgroundDecode

        let resolved: NSImage = await Task.detached(priority: .utility) {
            let image: NSImage
            if let cgImage = Self.decodeAppBundleIcon(at: appURL, requireInfoPlist: true, maxPixelSize: maxPixelSize) {
                image = Self.makeImage(from: cgImage)
            } else if let workspacePath, let titleId, !titleId.isEmpty,
                      let cgImage = Self.decodeThumbnail(
                          at: URL(fileURLWithPath: workspacePath)
                              .appendingPathComponent("\(titleId)_build/extract/v0/icon.jpg"),
                          maxPixelSize: maxPixelSize
                      ) {
                image = Self.makeImage(from: cgImage)
            } else {
                image = NSWorkspace.shared.icon(forFile: appURL.path)
            }
            hook?()
            return image
        }.value

        let committed = state.commitIfCurrent(generation: expectedGeneration, for: cacheKey) {
            cache.setObject(resolved, forKey: nsKey, cost: imageCost(resolved))
        }
        return committed ? resolved : nil
    }

    /// Loads the game's own square icon art off the main thread, full bleed: the built app's
    /// icon file (`Contents/Info.plist` -> `CFBundleIconFile`, defaulting to `AppIcon.icns`),
    /// else the icon nxnative extracted into the workspace. Nil when neither exists or when
    /// `forget(_:)` superseded this decode while in flight.
    static func loadSquareArt(for game: PortedGame, maxPixelSize: Int = defaultMaxPixelSize) async -> NSImage? {
        let cacheKey = game.uniqueKey
        let nsKey = cacheKey as NSString
        let miss = missKey(game)
        enum SquareCacheLookup {
            case hit(NSImage)
            case miss
        }
        let initial = state.read(for: cacheKey) { () -> SquareCacheLookup? in
            if let cached = artCache.object(forKey: nsKey) { return .hit(cached) }
            if artMisses.object(forKey: miss) != nil { return .miss }
            return nil
        }
        switch initial.value {
        case .hit(let cached): return cached
        case .miss: return nil
        case nil: break
        }
        let expectedGeneration = initial.generation

        let appURL = game.url
        let workspacePath = game.workspacePath
        let titleId = game.titleId
        let hook = onBackgroundDecode

        let decoded: CGImage? = await Task.detached(priority: .utility) {
            let image: CGImage?
            if let cgImage = Self.decodeAppBundleIcon(at: appURL, requireInfoPlist: false, maxPixelSize: maxPixelSize) {
                image = cgImage
            } else if let workspacePath, let titleId, !titleId.isEmpty {
                let extracted = URL(fileURLWithPath: workspacePath)
                    .appendingPathComponent("\(titleId)_build/extract/v0/icon.jpg")
                image = Self.decodeThumbnail(at: extracted, maxPixelSize: maxPixelSize)
            } else {
                image = nil
            }
            hook?()
            return image
        }.value

        if let decoded {
            let image = makeImage(from: decoded)
            let committed = state.commitIfCurrent(generation: expectedGeneration, for: cacheKey) {
                artCache.setObject(image, forKey: nsKey, cost: imageCost(image))
            }
            return committed ? image : nil
        } else {
            _ = state.commitIfCurrent(generation: expectedGeneration, for: cacheKey) {
                artMisses.setObject(NSNull(), forKey: miss)
            }
            return nil
        }
    }

    private static func decodeAppBundleIcon(at appURL: URL, requireInfoPlist: Bool, maxPixelSize: Int) -> CGImage? {
        guard appURL.pathExtension.lowercased() == "app" else { return nil }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plistData = try? Data(contentsOf: plistURL)
        if requireInfoPlist && plistData == nil { return nil }
        let plist = plistData.flatMap {
            try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any]
        }
        let rawName = (plist?["CFBundleIconFile"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "AppIcon"
        let file = (rawName as NSString).pathExtension.isEmpty ? rawName + ".icns" : rawName
        let iconURL = appURL.appendingPathComponent("Contents/Resources/\(file)")
        return decodeThumbnail(at: iconURL, maxPixelSize: maxPixelSize)
    }

    private static func decodeThumbnail(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func makeImage(from cgImage: CGImage) -> NSImage {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let size = NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}
