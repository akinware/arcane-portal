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

    /// Test hook invoked inside detached decode tasks so verification checks can assert `!Thread.isMainThread`.
    static var onBackgroundDecode: (@Sendable () -> Void)?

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

    /// Zero-I/O in-memory lookup for the game's cached fallback icon.
    static func cachedIcon(for game: PortedGame) -> NSImage? {
        cache.object(forKey: game.uniqueKey as NSString)
    }

    /// Zero-I/O in-memory lookup for the game's cached square icon art.
    static func cachedSquareArt(for game: PortedGame) -> NSImage? {
        artCache.object(forKey: game.uniqueKey as NSString)
    }

    /// The app's icon changed (`AppIconWriter`): read it again.
    static func forget(_ game: PortedGame) {
        cache.removeObject(forKey: game.uniqueKey as NSString)
        artCache.removeObject(forKey: game.uniqueKey as NSString)
        artMisses.removeObject(forKey: missKey(game))
    }

    /// Loads the game's icon off the main thread: `.app` bundle via `Contents/Info.plist`,
    /// then extracted `icon.jpg`, then `NSWorkspace.shared.icon(forFile:)`.
    static func loadIcon(for game: PortedGame, maxPixelSize: Int = defaultMaxPixelSize) async -> NSImage {
        let key = game.uniqueKey as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let appURL = game.url
        let workspacePath = game.workspacePath
        let titleId = game.titleId
        let hook = onBackgroundDecode

        let resolved: NSImage = await Task.detached(priority: .utility) {
            hook?()
            if let cgImage = Self.decodeAppBundleIcon(at: appURL, requireInfoPlist: true, maxPixelSize: maxPixelSize) {
                return Self.makeImage(from: cgImage)
            }
            if let workspacePath, let titleId, !titleId.isEmpty {
                let extracted = URL(fileURLWithPath: workspacePath)
                    .appendingPathComponent("\(titleId)_build/extract/v0/icon.jpg")
                if let cgImage = Self.decodeThumbnail(at: extracted, maxPixelSize: maxPixelSize) {
                    return Self.makeImage(from: cgImage)
                }
            }
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }.value

        cache.setObject(resolved, forKey: key, cost: imageCost(resolved))
        return resolved
    }

    /// Loads the game's own square icon art off the main thread, full bleed: the built app's
    /// icon file (`Contents/Info.plist` -> `CFBundleIconFile`, defaulting to `AppIcon.icns`),
    /// else the icon nxnative extracted into the workspace. Nil when neither exists.
    static func loadSquareArt(for game: PortedGame, maxPixelSize: Int = defaultMaxPixelSize) async -> NSImage? {
        let key = game.uniqueKey as NSString
        if let cached = artCache.object(forKey: key) { return cached }
        let miss = missKey(game)
        if artMisses.object(forKey: miss) != nil { return nil }

        let appURL = game.url
        let workspacePath = game.workspacePath
        let titleId = game.titleId
        let hook = onBackgroundDecode

        let decoded: CGImage? = await Task.detached(priority: .utility) {
            hook?()
            if let cgImage = Self.decodeAppBundleIcon(at: appURL, requireInfoPlist: false, maxPixelSize: maxPixelSize) {
                return cgImage
            }
            if let workspacePath, let titleId, !titleId.isEmpty {
                let extracted = URL(fileURLWithPath: workspacePath)
                    .appendingPathComponent("\(titleId)_build/extract/v0/icon.jpg")
                if let cgImage = Self.decodeThumbnail(at: extracted, maxPixelSize: maxPixelSize) {
                    return cgImage
                }
            }
            return nil
        }.value

        if let decoded {
            let image = makeImage(from: decoded)
            artCache.setObject(image, forKey: key, cost: imageCost(image))
            return image
        } else {
            artMisses.setObject(NSNull(), forKey: miss)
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
        NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
    }
}
