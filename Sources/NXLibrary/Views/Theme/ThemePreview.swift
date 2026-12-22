import SwiftUI
import AppKit
import NXLibraryCore
import ArcanePorting

/// The Theme screen's preview (Selene's ProfileSteps.Preview): a small home in
/// a palette that need not be active yet, over its wallpaper or, without one,
/// its own moonlight backdrop. Tiles show the library's own square art.
struct ThemePreview: View {
    @Environment(\.seleneCanvas) private var canvas
    let palette: SelenePalette
    let wallpaperURL: URL?
    let games: [PortedGame]
    /// Width in Selene units; 16:9.
    let width: CGFloat
    /// A live background to play over the wallpaper's still (a download's file, or an online item's small loop).
    var videoURL: URL? = nil
    /// The home's Background shade, so the preview is as dark as the home and no darker.
    var shade: BackgroundShade = .balanced
    var animated = false
    @Environment(\.seleneReduceMotion) private var reduceMotion

    @Environment(\.seleneBackdropStyle) private var style
    @State private var art: [NSImage] = []
    @State private var loadedArtKey: [String] = []
    @State private var videoReady = false
    @State private var videoPaused = false

    private var shouldPlayVideo: Bool {
        !reduceMotion && !videoPaused
    }

    private var previewKey: [String] {
        games.prefix(6).map { "\($0.uniqueKey)|\($0.url.path)|\($0.workspacePath ?? "")|\(GameIconProvider.generation(for: $0))" }
    }

    var body: some View {
        let w = canvas.u(width)
        let h = w * 9 / 16
        let shape = RoundedRectangle(cornerRadius: canvas.u(16), style: .continuous)
        return VStack(alignment: .leading, spacing: canvas.u(10)) {
            HStack {
                Text(L10n.text("PREVIEW"))
                    .seleneFont(13, .semibold)
                    .foregroundColor(SeleneTheme.ink.opacity(0.55))
                    .padding(.leading, canvas.u(2))
                    .accessibilityHidden(true)
                Spacer()
                if videoURL != nil && !reduceMotion {
                    Button {
                        videoPaused.toggle()
                    } label: {
                        HStack(spacing: canvas.u(6)) {
                            SeleneDecorativeIcon(videoPaused ? "play.fill" : "pause.fill")
                                .seleneFont(12, .semibold)
                            Text(videoPaused ? L10n.text("Play") : L10n.text("Pause"))
                                .seleneFont(12, .semibold)
                        }
                        .foregroundColor(SeleneTheme.ink82)
                        .padding(.horizontal, canvas.u(10))
                        .padding(.vertical, canvas.u(4))
                        .frame(minWidth: 24, minHeight: 24)
                        .background(Capsule().fill(SeleneTheme.glass))
                        .overlay(Capsule().strokeBorder(SeleneTheme.ink25, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(videoPaused ? L10n.text("Play") : L10n.text("Pause"))
                }
            }
            .frame(width: w)
            ZStack(alignment: .topLeading) {
                // The home's own layers (SeleneBackdrop): scrim, base gradient at 0.6, the wallpaper.
                Color(hex: palette.scrim)
                Rectangle().fill(SeleneTheme.baseGradient(for: palette)).opacity(0.6)
                if let wallpaperURL {
                    WallpaperThumb(url: wallpaperURL).mask { style.brightness.mask }
                    if let videoURL, !reduceMotion {
                        // Fades in over the still once its first frame shows.
                        LiveBackdrop(url: videoURL, playing: shouldPlayVideo, onReady: { videoReady = $0 })
                            .id(videoURL)
                            .mask { style.brightness.mask }
                            .opacity(videoReady ? 1 : 0)
                            .seleneAnimation(.easeOut(duration: 0.3), value: videoReady)
                            .onDisappear { videoReady = false }
                    }
                } else {
                    MoonlightBackdrop(accent: Color(hex: palette.glyph), ink: Color(hex: palette.ink),
                                      moving: animated && !reduceMotion,
                                      asImage: !animated || reduceMotion,
                                      surface: palette.surface)
                }
                SeleneShades(shade: shade, scrim: Color(hex: palette.scrim))
                home(w: w, h: h)
            }
            .frame(width: w, height: h)
            .clipShape(shape)
            .overlay(shape.strokeBorder(SeleneTheme.ink25, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: canvas.u(20))
            .seleneAnimation(.easeOut(duration: 0.25), value: palette.id)
            .seleneAnimation(.easeOut(duration: 0.25), value: wallpaperURL)
            .accessibilityHidden(true)
        }
        .task(id: previewKey) {
            let key = previewKey
            let previewGames = Array(games.prefix(6))
            let expectedGenerations = previewGames.map { GameIconProvider.generation(for: $0) }
            var loaded: [NSImage] = []
            loaded.reserveCapacity(previewGames.count)
            for (game, expectedGeneration) in zip(previewGames, expectedGenerations) {
                let image: NSImage?
                if let square = await GameIconProvider.loadSquareArt(for: game) {
                    image = square
                } else {
                    guard !Task.isCancelled, GameIconProvider.generation(for: game) == expectedGeneration else { return }
                    image = await GameIconProvider.loadIcon(for: game)
                }
                guard !Task.isCancelled,
                      GameIconProvider.generation(for: game) == expectedGeneration,
                      let image else { return }
                loaded.append(image)
            }
            guard !Task.isCancelled else { return }
            art = loaded
            loadedArtKey = key
        }
    }

    private func home(w: CGFloat, h: CGFloat) -> some View {
        let ink = Color(hex: palette.ink)
        let focus = Color(hex: palette.focus)
        let glass = Color(hex: palette.glass, opacity: 0.72)
        let tile = w * 0.085
        let displayedArt = loadedArtKey == previewKey ? art : []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: w * 0.02) {
                Text(L10n.text("Spotlight")).foregroundColor(ink)
                Text(L10n.text("Collection")).foregroundColor(ink.opacity(0.6))
            }
            .font(.system(size: w * 0.018, weight: .semibold))
            HStack(spacing: w * 0.016) {
                ForEach(0..<6, id: \.self) { index in
                    ZStack {
                        glass
                        if index < displayedArt.count {
                            Image(nsImage: displayedArt[index]).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        }
                    }
                    .frame(width: tile, height: tile)
                    .clipShape(RoundedRectangle(cornerRadius: tile * 0.14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: tile * 0.2, style: .continuous)
                            .strokeBorder(focus, lineWidth: max(1, w * 0.003))
                            .padding(-w * 0.005)
                            .opacity(index == 0 ? 1 : 0))
                    .scaleEffect(index == 0 ? 1.3 : 1, anchor: .leading)
                    .padding(.trailing, index == 0 ? tile * 0.3 : 0)
                }
            }
            .padding(.top, h * 0.12)
            Text(games.first?.name ?? L10n.text("Your games"))
                .font(.system(size: w * 0.034, weight: .semibold))
                .foregroundColor(ink)
                .lineLimit(1)
                .padding(.top, h * 0.2)
            HStack(spacing: w * 0.012) {
                Text(L10n.text("Play"))
                    .foregroundColor(Color(hex: palette.onFocus))
                    .padding(.horizontal, w * 0.04)
                    .padding(.vertical, w * 0.01)
                    .background(Capsule().fill(focus))
                Text(L10n.text("Details"))
                    .foregroundColor(ink)
                    .padding(.horizontal, w * 0.032)
                    .padding(.vertical, w * 0.01)
                    .background(Capsule().fill(glass))
                    .overlay(Capsule().strokeBorder(ink.opacity(0.22), lineWidth: 1))
            }
            .font(.system(size: w * 0.02, weight: .semibold))
            .padding(.top, h * 0.04)
        }
        .padding(.leading, w * 0.045)
        .padding(.top, w * 0.035)
    }
}
