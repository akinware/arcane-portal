import AppKit
import CryptoKit
import NXLibraryCore

/// Online backgrounds: listings (cached for the session), the chosen file
/// (downloaded with progress into Wallpapers/online or live, with its credit),
/// and tile thumbnails (on disk for a week). Requests to a source's API are
/// spaced to its limit: Wallhaven 45 a minute, the others one a second.
actor OnlineBackgroundService {
    static let shared = OnlineBackgroundService()

    static let userAgent = AppIdentity.userAgent()
    static let listingMaxBytes = 4 * 1024 * 1024
    static let thumbnailMaxBytes = 8 * 1024 * 1024
    static let downloadMaxBytes: Int64 = 250 * 1024 * 1024
    static let maxRedirects = 3
    private static let spacing: [BackgroundSourceID: TimeInterval] = [.wallhaven: 60.0 / 45, .danbooru: 1,
                                                                      .motionbgs: 1, .steam: 1]
    private let session: URLSession
    private var pages: [URL: OnlinePage] = [:]
    private var nextSlot: [BackgroundSourceID: Date] = [:]
    /// Steam pages by cursor: "<category>|<query>" → page number → the cursor that fetches it.
    private var steamCursors: [String: [Int: String]] = [:]

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: configuration)
    }

    /// The Wallpapers folder beside the player's own (custom/, online/, live/, credits.json).
    static var wallpapersFolder: URL {
        SeleneImporter.defaultDestination.appendingPathComponent("Wallpapers", isDirectory: true)
    }

    // MARK: - Listings

    func page(_ source: BackgroundSourceID, category: BackgroundCategory, query: String,
              page number: Int) async throws -> OnlinePage {
        let url: URL?
        let steamKey = "\(category.id)|\(query)"
        switch source {
        case .wallhaven: url = WallhavenAPI.searchURL(category, query: query, page: number)
        case .danbooru: url = DanbooruAPI.postsURL(category, query: query, page: number)
        case .motionbgs: url = MotionBGsAPI.listingURL(category, query: query, page: number)
        case .steam:
            let cursor = number > 1 ? steamCursors[steamKey]?[number] : nil
            url = number > 1 && cursor == nil ? nil : SteamAPI.queryURL(category, query: query, cursor: cursor)
        }
        guard let url else { return OnlinePage(items: [], hasMore: false) }
        if let cached = pages[url] { return cached }
        let page: OnlinePage
        switch source {
        case .wallhaven: page = try WallhavenAPI.parseSearch(try await fetch(url, pacedFor: source))
        case .danbooru: page = try DanbooruAPI.parsePosts(try await fetch(url, pacedFor: source))
        case .motionbgs: page = MotionBGsAPI.parseListing(String(decoding: try await motionPage(url), as: UTF8.self))
        case .steam:
            let result = try SteamAPI.parseQuery(try await fetch(url, pacedFor: source))
            if let cursor = result.nextCursor { steamCursors[steamKey, default: [:]][number + 1] = cursor }
            page = result.page
        }
        pages[url] = page
        return page
    }

    private static let motionPageLife: TimeInterval = 24 * 3600

    /// A MotionBGs page, kept on disk for a day so browsing again costs the site nothing.
    private func motionPage(_ url: URL) async throws -> Data {
        let folder = ArtworkStore.defaultDirectory().appendingPathComponent("online-pages", isDirectory: true)
        let file = folder.appendingPathComponent(Self.hashName(url) + ".html")
        if let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < Self.motionPageLife, let data = try? Data(contentsOf: file) {
            return data
        }
        let data = try await fetch(url, pacedFor: .motionbgs)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return data
    }

    private static func hashName(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Waits for the source's next free slot, then fetches within the listing byte cap.
    private func fetch(_ url: URL, pacedFor source: BackgroundSourceID) async throws -> Data {
        let now = Date()
        let slot = max(now, nextSlot[source] ?? now)
        nextSlot[source] = slot.addingTimeInterval(Self.spacing[source] ?? 1)
        let wait = slot.timeIntervalSince(now)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, http) = try await BoundedDownload.data(
            for: request, session: session, limit: Self.listingMaxBytes,
            maxRedirects: Self.maxRedirects, validateURL: { source.isTrustedMediaURL($0) }
        )
        guard (200 ..< 300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: - Download

    /// Downloads the full file, records its credit and returns the wallpaper id.
    func download(_ item: OnlineBackground, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard let remote = item.fileURL else { throw URLError(.fileDoesNotExist) }
        guard item.source.isTrustedMediaURL(remote) else { throw URLError(.unsupportedURL) }
        var title = item.title
        var author = item.author
        if item.source == .wallhaven,
           let data = try? await fetch(WallhavenAPI.detailURL(sourceID: item.sourceID), pacedFor: .wallhaven),
           let detail = try? WallhavenAPI.parseDetail(data) {
            title = detail.title ?? title
            author = detail.author ?? author
        }
        if item.source == .steam, let app = SteamAPI.appID(of: item),
           let data = try? await fetch(SteamAPI.gameNamesURL(appIDs: [app]), pacedFor: .steam),
           let name = try? SteamAPI.parseGameNames(data)[app] {
            author = name
        }
        var request = URLRequest(url: remote)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (temporary, http) = try await BoundedDownload.download(
            for: request, session: session, limit: Self.downloadMaxBytes,
            maxRedirects: Self.maxRedirects,
            validateURL: { item.source.isTrustedRedirectURL($0) },
            progress: progress
        )
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (200 ..< 300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: temporary)
            throw URLError(.badServerResponse)
        }
        let folder = Self.wallpapersFolder.appendingPathComponent(OnlineDownload.folder(for: item.kind), isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(OnlineDownload.fileName(for: item, fileURL: remote)).standardizedFileURL
        guard destination.deletingLastPathComponent().path == folder.standardizedFileURL.path else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: temporary, to: destination)

        let id = OnlineDownload.wallpaperID(for: item)
        let creditsFile = Self.wallpapersFolder.appendingPathComponent(BackgroundCredits.fileName)
        var credits = BackgroundCredits.load(from: creditsFile)
        credits[id] = BackgroundCredit(source: item.source, title: title, author: author, pageURL: item.pageURL,
                                       width: item.width, height: item.height)
        try BackgroundCredits.save(credits, to: creditsFile)
        return id
    }

    /// Forgets a removed download's credit.
    static func forgetCredit(for id: String) {
        let file = wallpapersFolder.appendingPathComponent(BackgroundCredits.fileName)
        var credits = BackgroundCredits.load(from: file)
        guard credits.removeValue(forKey: id) != nil else { return }
        try? BackgroundCredits.save(credits, to: file)
    }

    // MARK: - Thumbnails

    private static let thumbnailLife: TimeInterval = 7 * 24 * 3600
    private var pruned = false

    private static var thumbnailFolder: URL {
        ArtworkStore.defaultDirectory().appendingPathComponent("online-thumbs", isDirectory: true)
    }

    /// The thumbnail's file, fetched (no pacing: these come from the sources' image hosts) when missing or stale.
    func thumbnailFile(for url: URL) async -> URL? {
        guard RemoteMediaURL.isPublicHTTPS(url) else { return nil }
        let fileManager = FileManager.default
        let folder = Self.thumbnailFolder
        if !pruned {
            pruned = true
            pruneThumbnails(in: folder)
        }
        let rawExt = url.pathExtension.lowercased()
        let ext = !rawExt.isEmpty && rawExt.count <= 8 && rawExt.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
            ? rawExt : "jpg"
        let file = folder.appendingPathComponent(Self.hashName(url) + "." + ext)
        if let modified = (try? fileManager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < Self.thumbnailLife {
            return file
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, http) = try? await BoundedDownload.data(
            for: request, session: session, limit: Self.thumbnailMaxBytes,
            maxRedirects: Self.maxRedirects, validateURL: RemoteMediaURL.isPublicHTTPS
        ), (200 ..< 300).contains(http.statusCode) else { return nil }
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file
    }

    private func pruneThumbnails(in folder: URL) {
        let fileManager = FileManager.default
        let files = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > Self.thumbnailLife {
                try? fileManager.removeItem(at: file)
            }
        }
    }
}
