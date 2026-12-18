import AppKit
import Combine
import Foundation
import ImageIO
import os

public enum ArtworkKind: String, Codable {
    case hero, logo, square
    /// A real Switch box cover (GameTDB), never a crop. Replaces the old `cover`
    /// kind (store images cropped to portrait), whose files are no longer read.
    case boxart

    /// Kinds cached as PNG so transparency survives.
    var isPNG: Bool { self == .logo || self == .square }

    public var maxPixelSize: CGFloat {
        switch self {
        case .hero: return 2560
        case .logo: return 1200
        case .square: return 512
        case .boxart: return 1400
        }
    }
}

public protocol ArtworkHTTPClient {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func data(for request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse)
}

public extension ArtworkHTTPClient {
    func data(for request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let (data, http) = try await data(for: request)
        guard data.count <= maxBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return (data, http)
    }
}

public struct URLSessionArtworkClient: ArtworkHTTPClient, Sendable {
    public static let defaultMaxBytes = 16 * 1024 * 1024
    public static let defaultMaxRedirects = 3

    /// Shared default client enforcing `RemoteMediaURL.isPublicHTTPS`, 16 MiB cap, and 3 redirects.
    public static let shared = URLSessionArtworkClient()

    /// Shared Steam CDN client restricting initial URLs and redirect hops to Steam CDN domains.
    public static let steamCDN = URLSessionArtworkClient(validateURL: RemoteMediaURL.isSteamCDN)

    private let session: URLSession
    private let maxBytes: Int
    private let maxRedirects: Int
    private let validateURL: @Sendable (URL) -> Bool

    public init(session: URLSession = .shared,
                maxBytes: Int = URLSessionArtworkClient.defaultMaxBytes,
                maxRedirects: Int = URLSessionArtworkClient.defaultMaxRedirects,
                validateURL: @escaping @Sendable (URL) -> Bool = RemoteMediaURL.isPublicHTTPS) {
        self.session = session
        self.maxBytes = maxBytes
        self.maxRedirects = maxRedirects
        self.validateURL = validateURL
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await BoundedDownload.data(for: request, session: session, limit: maxBytes,
                                       maxRedirects: maxRedirects, validateURL: validateURL)
    }

    public func data(for request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        try await BoundedDownload.data(for: request, session: session, limit: maxBytes,
                                       maxRedirects: maxRedirects, validateURL: validateURL)
    }

    /// Fetches raw artwork bytes from `url` through `BoundedDownload`, returning `nil` on invalid URLs,
    /// unsafe redirects, responses over `maxBytes`, non-2xx status codes, cancellation, or transport errors.
    public func fetchImageData(from url: URL, timeout: TimeInterval = 15) async -> Data? {
        guard !Task.isCancelled else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(AppIdentity.userAgent(), forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await data(for: request),
              (200 ..< 300).contains(response.statusCode),
              !data.isEmpty,
              !Task.isCancelled else {
            return nil
        }
        return data
    }
}

public final class ArtworkStore: ObservableObject {
    public let cacheDirectory: URL
    private let client: ArtworkHTTPClient
    private let automaticIcons: AutomaticIconResolver
    private let fileManager: FileManager
    /// Steam games LaunchBox had no Square for, this session: not searched again until the next launch.
    private let steamIconMisses = OSAllocatedUnfairLock(initialState: Set<String>())

    public init(cacheDirectory: URL = ArtworkStore.defaultDirectory(),
                client: ArtworkHTTPClient = URLSessionArtworkClient(),
                fileManager: FileManager = .default) {
        self.cacheDirectory = cacheDirectory
        self.client = client
        self.automaticIcons = AutomaticIconResolver(directory: cacheDirectory, client: client)
        self.fileManager = fileManager
    }

    public static func defaultDirectory() -> URL {
        AppData.supportRoot.appendingPathComponent("artwork")
    }

    public func cachedURL(titleID: String, kind: ArtworkKind) -> URL? {
        let safe = titleID.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        }.reduce(into: "") { $0.append($1) }
        let dir = cacheDirectory.appendingPathComponent(safe.isEmpty ? "unknown" : safe)
        let primaryExt = kind.isPNG ? "png" : "jpg"
        let fallbackExt = kind.isPNG ? "jpg" : "png"
        let primary = dir.appendingPathComponent("\(kind.rawValue).\(primaryExt)")
        if fileManager.fileExists(atPath: primary.path) { return primary }
        let fallback = dir.appendingPathComponent("\(kind.rawValue).\(fallbackExt)")
        if fileManager.fileExists(atPath: fallback.path) { return fallback }
        return nil
    }

    /// Automatic icons never replace the player's artwork pick. Callers keep picks and the game's own icon first.
    public func automaticIcon(titleID: String, name: String) async -> URL? {
        if let cached = cachedURL(titleID: titleID, kind: .square) { return cached }
        return await automaticIcons.resolve(titleID: titleID, name: name)
    }

    /// The icon of a Steam game with no app of its own (Steam still installing it): LaunchBox's Square for its
    /// Mac or Windows entry, matched by name as for its backgrounds, kept as the game's square. Nil when LaunchBox
    /// has none: the tile stays neutral rather than show another image cropped to a square. The player's pick
    /// and the app's own icon come first, in the caller.
    public func automaticSteamIcon(titleID: String, names: [String]) async -> URL? {
        if let cached = cachedURL(titleID: titleID, kind: .square) { return cached }
        guard !steamIconMisses.withLock({ $0.contains(titleID) }) else { return nil }
        let game = await LaunchBoxArt.game(names: names, switch2: false, computer: true, client: client)
        guard let square = game.flatMap({ LaunchBoxArt.square(in: $0.candidates) }),
              let url = await fetch(titleID: titleID, remoteURL: square, kind: .square) else {
            steamIconMisses.withLock { _ = $0.insert(titleID) }
            return nil
        }
        return url
    }

    public func automaticIconSource(titleID: String) -> String? {
        try? String(contentsOf: cacheDirectory.appendingPathComponent(Self.folderName(for: titleID.uppercased()))
            .appendingPathComponent("square-source.txt"), encoding: .utf8)
    }

    public func fetch(titleID: String, remoteURL: URL?, kind: ArtworkKind) async -> URL? {
        if let cached = cachedURL(titleID: titleID, kind: kind) { return cached }

        var targetURL = remoteURL
        if targetURL == nil && kind == .hero && titleID.count == 16 && titleID.hasPrefix("0100") {
            targetURL = URL(string: "https://api.nlib.cc/nx/\(titleID)/banner")
        }
        guard let fetchURL = targetURL else { return nil }

        var request = URLRequest(url: fetchURL)
        request.timeoutInterval = 15
        request.setValue(AppIdentity.userAgent(),
                         forHTTPHeaderField: "User-Agent")

        do {
            let (data, http) = try await client.data(for: request)
            guard (200 ..< 300).contains(http.statusCode), !data.isEmpty else {
                if kind == .hero, fetchURL.absoluteString != "https://api.nlib.cc/nx/\(titleID)/banner",
                   titleID.count == 16, titleID.hasPrefix("0100") {
                    return await fetch(titleID: titleID,
                                       remoteURL: URL(string: "https://api.nlib.cc/nx/\(titleID)/banner"),
                                       kind: kind)
                }
                return cachedURL(titleID: titleID, kind: kind)
            }

            if let url = try await downsampleAndWrite(data, titleID: titleID, kind: kind) {
                return url
            }
            return cachedURL(titleID: titleID, kind: kind)
        } catch {
            if kind == .hero, fetchURL.absoluteString != "https://api.nlib.cc/nx/\(titleID)/banner",
               titleID.count == 16, titleID.hasPrefix("0100") {
                return await fetch(titleID: titleID,
                                   remoteURL: URL(string: "https://api.nlib.cc/nx/\(titleID)/banner"),
                                   kind: kind)
            }
            return cachedURL(titleID: titleID, kind: kind)
        }
    }

    /// Downsamples `data` to `kind.maxPixelSize` and writes it atomically to the artwork cache.
    public func store(_ data: Data, titleID: String, kind: ArtworkKind) async -> URL? {
        try? await downsampleAndWrite(data, titleID: titleID, kind: kind)
    }

    /// True when `data` contains at least one decodable image frame.
    public static func isValidImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private func downsampleAndWrite(_ data: Data, titleID: String, kind: ArtworkKind) async throws -> URL? {
        let maxPixelSize = kind.maxPixelSize
        let asPNG = kind.isPNG
        let encoded = await Task.detached(priority: .utility) {
            Self.downsample(data, maxPixelSize: maxPixelSize, png: asPNG)
        }.value
        guard let encoded else { return nil }

        let url = fileURL(titleID: titleID, kind: kind)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
        try encoded.write(to: url, options: .atomic)
        return url
    }

    /// Cached title screenshot (`screen-<index>.jpg`, max 1600 px). Cache hit needs no network.
    public func screenshot(titleID: String, index: Int, remoteURL: URL) async -> URL? {
        let safe = titleID.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        }.reduce(into: "") { $0.append($1) }
        let dir = cacheDirectory.appendingPathComponent(safe.isEmpty ? "unknown" : safe)
        let target = dir.appendingPathComponent("screen-\(index).jpg")
        if fileManager.fileExists(atPath: target.path) { return target }

        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 15
        request.setValue(AppIdentity.userAgent(), forHTTPHeaderField: "User-Agent")
        do {
            let (data, http) = try await client.data(for: request)
            guard (200 ..< 300).contains(http.statusCode), !data.isEmpty else { return nil }
            let jpeg = await Task.detached(priority: .utility) {
                Self.downsample(data, maxPixelSize: 1600)
            }.value
            guard let jpeg else { return nil }
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            try jpeg.write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }

    public func cacheSize() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            guard values?.isDirectory != true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }

    public func trimCache(maxBytes: Int64 = 300 * 1024 * 1024) {
        guard maxBytes > 0,
              let enumerator = fileManager.enumerator(
                  at: cacheDirectory,
                  includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
              ) else { return }
        var files: [(URL, Int64, Date)] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
            )
            guard values?.isDirectory != true else { continue }
            files.append((url, Int64(values?.fileSize ?? 0),
                          values?.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(Int64(0)) { $0 + $1.1 }
        for file in files.sorted(by: { $0.2 < $1.2 }) where total > maxBytes {
            try? fileManager.removeItem(at: file.0)
            total -= file.1
        }
    }

    public func clear() {
        try? fileManager.removeItem(at: cacheDirectory)
    }

    private func fileURL(titleID: String, kind: ArtworkKind) -> URL {
        let safe = titleID.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        }.reduce(into: "") { $0.append($1) }
        let ext = kind.isPNG ? "png" : "jpg"
        return cacheDirectory
            .appendingPathComponent(safe.isEmpty ? "unknown" : safe)
            .appendingPathComponent("\(kind.rawValue).\(ext)")
    }

    /// A title ID as a safe folder name.
    static func folderName(for titleID: String) -> String {
        let safe = titleID.map {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_"
        }.reduce(into: "") { $0.append($1) }
        return safe.isEmpty ? "unknown" : safe
    }

    static func downsample(_ data: Data, maxPixelSize: CGFloat, png: Bool = false) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if png { return rep.representation(using: .png, properties: [:]) }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.94])
    }
}
