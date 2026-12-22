import AppKit
import SwiftUI
import NXLibraryCore
import ArcanePorting

/// Holds the session card: the latest ended session waits until Arcane is in front, shows 1.8 s later for 8 s,
/// then leaves. A newer session replaces one still waiting or showing.
@MainActor
final class SessionCardPresenter: ObservableObject {
    static let delay: UInt64 = 1_800_000_000
    static let hold: UInt64 = 8_000_000_000

    @Published private(set) var shown: SessionSummary?
    private var pending: SessionSummary?
    private var task: Task<Void, Never>?

    /// A game closed; `enabled` is the Session card switch.
    func ended(_ summary: SessionSummary?, enabled: Bool) {
        guard enabled, let summary else { return }
        pending = summary
        if NSApp.isActive { schedule() }
    }

    /// Arcane came forward: a waiting card shows.
    func becameActive() {
        if pending != nil { schedule() }
    }

    /// The switch went off: nothing waiting or showing stays.
    func clear() {
        task?.cancel()
        task = nil
        pending = nil
        shown = nil
    }

    private func schedule() {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.delay)
            guard let self, !Task.isCancelled, NSApp.isActive, let summary = self.pending else { return }
            self.pending = nil
            self.shown = summary
            SoundEffectService.shared.play(.success)
            SeleneAnnouncer.shared.announce(
                SessionCardView.accessibilitySummary(for: summary),
                priority: .medium,
                key: "sessionCard.\(summary.id)"
            )
            try? await Task.sleep(nanoseconds: Self.hold)
            guard !Task.isCancelled else { return }
            self.shown = nil
        }
    }
}

/// Selene's session card: "Session ended", the game's name and this session · total on the left, the logo on the
/// right, the game's art faint behind. 640 × 128 units, top right; it takes no input.
struct SessionCardView: View {
    @Environment(\.catalogPersonalizations) private var personalizations
    @Environment(\.seleneCanvas) private var canvas
    let summary: SessionSummary
    let game: PlayedGame?
    let metadata: NintendoStoreMetadata?
    let artwork: ArtworkStore

    @State private var hero: NSImage?
    @State private var logo: NSImage?

    var body: some View {
        ZStack(alignment: .leading) {
            if let hero {
                Image(nsImage: hero)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: canvas.u(640), height: canvas.u(128))
                    .clipped()
                    .opacity(0.42)
                    // Faint on the right, gone under the words on the left.
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0.15),
                                               .init(color: .black, location: 0.85)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
            }
            HStack(spacing: canvas.u(16)) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L10n.text("Session ended"))
                        .seleneFont(15)
                        .foregroundColor(SeleneTheme.ink.opacity(0.62))
                    Text(summary.gameName)
                        .seleneFont(22, .semibold)
                        .foregroundColor(SeleneTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.top, canvas.u(2))
                        .padding(.bottom, canvas.u(8))
                    HStack(alignment: .lastTextBaseline, spacing: canvas.u(12)) {
                        figure(summary.thisSession, L10n.text("this session"))
                        Text("·")
                            .seleneFont(18)
                            .foregroundColor(SeleneTheme.ink.opacity(0.45))
                        figure(summary.total, L10n.text("total"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let logo {
                    Image(nsImage: logo)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: canvas.u(170), maxHeight: canvas.u(88))
                        .shadow(color: .black.opacity(0.6), radius: canvas.u(5))
                        .padding(.trailing, canvas.u(4))
                }
            }
            .padding(.leading, canvas.u(20))
            .padding(.trailing, canvas.u(18))
            // Words wider than the card are cut at its right edge, never pushed past its left one.
            .frame(width: canvas.u(640), alignment: .leading)
        }
        .frame(width: canvas.u(640), height: canvas.u(128))
        .background(Color(hex: ThemeStore.shared.palette.glass, opacity: 0.92))
        .clipShape(RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
            .strokeBorder(SeleneTheme.ink.opacity(0.12), lineWidth: max(1, canvas.u(1))))
        .shadow(color: .black.opacity(0.45), radius: canvas.u(18))
        .environment(\.seleneMinimumFont, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.accessibilitySummary(for: summary))
        .task(id: summary.id) { await loadArt() }
    }

    static func accessibilitySummary(for summary: SessionSummary) -> String {
        let underMinute = L10n.text("under a minute")
        return L10n.format("Session ended, %@: %@ this session, %@ total", [
            String(describing: summary.gameName),
            String(describing: summary.thisSession.replacingOccurrences(of: "<1m", with: underMinute)),
            String(describing: summary.total.replacingOccurrences(of: "<1m", with: underMinute)),
        ])
    }

    private func figure(_ value: String, _ label: String) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: canvas.u(7)) {
            Text(value)
                .seleneFont(20, .semibold)
                .foregroundColor(SeleneTheme.ink)
            Text(L10n.text(label))
                .seleneFont(15)
                .foregroundColor(SeleneTheme.ink.opacity(0.6))
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// The art the game's pages already loaded, else the same lookups they use.
    @MainActor
    private func loadArt() async {
        guard let game else { return }
        hero = GameArtLoader.shared.cachedHero(for: game)
        logo = GameArtLoader.shared.cachedLogo(for: game)
        if hero == nil {
            let loaded = await GameArtLoader.shared.hero(for: game, metadata: metadata, artwork: artwork, personalizations: personalizations)
            withAnimation(.easeOut(duration: 0.3)) { hero = loaded }
        }
        if logo == nil {
            let loaded = await GameArtLoader.shared.logo(for: game, metadata: metadata, artwork: artwork, personalizations: personalizations)
            withAnimation(.easeOut(duration: 0.3)) { logo = loaded }
        }
    }
}

/// The session card's place on the screen: 112 units from the top, 28 from the right, sliding in from the right with a
/// fade as Selene's cards do. It never takes clicks or focus.
struct SessionCardLayer: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    @ObservedObject var presenter: SessionCardPresenter
    /// The ended session's game, nxnative or Steam.
    let game: (UUID) -> PlayedGame?
    let metadata: [UUID: NintendoStoreMetadata]
    let artwork: ArtworkStore

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let summary = presenter.shown {
                SessionCardView(summary: summary,
                                game: game(summary.gameID),
                                metadata: metadata[summary.gameID],
                                artwork: artwork)
                    .id(summary.id)
                    .padding(.top, canvas.u(112))
                    .padding(.trailing, canvas.u(28))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: canvas.u(40))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.25), value: presenter.shown?.id)
    }
}
