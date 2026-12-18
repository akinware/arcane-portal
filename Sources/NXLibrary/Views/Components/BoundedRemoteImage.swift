import AppKit
import NXLibraryCore
import SwiftUI

/// Loads a remote HTTPS image through `URLSessionArtworkClient` (`BoundedDownload`) and decodes it
/// off the main thread via `GameArtLoader.decode(data:maxPixelSize:)`, caching decoded images in
/// `TileArtMemo` and rendering `placeholder` while loading or when a URL/response is rejected.
struct BoundedRemoteImage<Placeholder: View>: View {
    let url: URL
    let fallbackURL: URL?
    let maxPixelSize: Int
    let client: URLSessionArtworkClient
    let fallbackClient: URLSessionArtworkClient
    private let placeholder: () -> Placeholder

    @State private var loaded: NSImage?
    @State private var loadedKey = ""

    init(
        url: URL,
        fallbackURL: URL? = nil,
        maxPixelSize: Int = 900,
        client: URLSessionArtworkClient = .shared,
        fallbackClient: URLSessionArtworkClient = .shared,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.fallbackURL = fallbackURL
        self.maxPixelSize = maxPixelSize
        self.client = client
        self.fallbackClient = fallbackClient
        self.placeholder = placeholder
    }

    private var cacheKey: String {
        "remote|\(maxPixelSize)|\(url.absoluteString)|\(fallbackURL?.absoluteString ?? "")"
    }

    private var shownImage: NSImage? {
        if loadedKey == cacheKey, let loaded { return loaded }
        return TileArtMemo.shared.object(forKey: cacheKey as NSString)
    }

    var body: some View {
        Group {
            if let image = shownImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholder()
            }
        }
        .task(id: cacheKey) {
            await load()
        }
    }

    @MainActor
    private func load() async {
        let key = cacheKey
        if let cached = TileArtMemo.shared.object(forKey: key as NSString) {
            loaded = cached
            loadedKey = key
            return
        }
        var decoded: NSImage?
        if let data = await client.fetchImageData(from: url) {
            decoded = await GameArtLoader.decode(data: data, maxPixelSize: maxPixelSize)
        }
        if decoded == nil, !Task.isCancelled, let fallbackURL, fallbackURL != url,
           let data = await fallbackClient.fetchImageData(from: fallbackURL) {
            decoded = await GameArtLoader.decode(data: data, maxPixelSize: maxPixelSize)
        }
        guard !Task.isCancelled else { return }
        if let decoded {
            TileArtMemo.store(decoded, for: key as NSString)
        }
        loaded = decoded
        loadedKey = key
    }
}
