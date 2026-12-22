import SwiftUI
import NXLibraryCore
import ArcanePorting

/// Collection's single row of portrait covers (Main.xaml PART_ListGameItems,
/// 400 high). Selene units on the stage: Switch box covers 172 × 278, 14 apart, radius 12.
/// The selected cover grows with the focus ring and sits on top; the selection
/// walks to the anchor slot and then the row slides (`CollectionRow`). The covers sit in the row and one camera
/// slides the whole row, as in Spotlight (`SpotlightRowGeometry`), so it moves as one piece.
struct CollectionCoverRow: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    let games: [CatalogGame]
    /// GamePort's Windows games, after the library's own (`GamePortConsoleModel.visibleHubGames`).
    var hubGames: [UnifiedHubGame] = []
    let selectedID: UUID?
    let artwork: ArtworkStore
    let boxArt: BoxArtService
    let boxArtIndexVersion: Int
    /// The official name, once store metadata has it.
    let officialName: (PortedGame) -> String?
    /// Asks for a game's store metadata (its official name) when its cover shows.
    let needsMetadata: (PortedGame) -> Void
    /// The porting look of a game's cover (`PortingTileLook`), used when no live progress store is passed.
    var tileLook: (PortedGame) -> PortingTileLook = { _ in .normal }
    /// The game currently being ported, paired with `portingProgress` so only that cover observes progress updates.
    var portingGameID: UUID? = nil
    var portingProgress: PortingProgressStore? = nil
    let onSelect: (UUID) -> Void
    let onActivate: (UUID) -> Void

    /// One cover: a library game or a Windows game.
    enum Entry {
        case catalog(CatalogGame)
        case hub(UnifiedHubGame)

        var id: UUID {
            switch self {
            case .catalog(let game): game.id
            case .hub(let game): game.id
            }
        }

        var name: String {
            switch self {
            case .catalog(let game): game.name
            case .hub(let game): game.title
            }
        }
    }

    private var entries: [Entry] { games.map(Entry.catalog) + hubGames.map(Entry.hub) }

    /// The first cover lines up with Spotlight's 80 margin (Selene's list had 14).
    private static let startInset: CGFloat = 80

    /// A critically damped spring of about the old 0.18 s: quick presses retarget it without a surge.
    private static let glide = Animation.spring(response: 0.18, dampingFraction: 1)

    var body: some View {
        let entries = self.entries
        let selected = selectedID.flatMap { id in entries.firstIndex { $0.id == id } }
        let offset = selected.map(CollectionRow.scrollOffset(selectedIndex:)) ?? 0
        let window = visibleRange(count: entries.count, offset: offset)
        ZStack(alignment: .topLeading) {
            ForEach(window.map { (index: $0, game: entries[$0]) }, id: \.game.id) { entry in
                cover(entry.game, selected: entry.index == selected)
                    .offset(x: canvas.u(Self.startInset + CGFloat(entry.index) * CollectionRow.pitch),
                            y: canvas.u((CollectionRow.bandHeight - CollectionRow.coverHeight) / 2))
                    .zIndex(entry.index == selected ? 10 : 0)
                    .transition(.identity)
            }
        }
        // Covers made, and art arriving, during the slide ride it with the rest (`GlideGroup`).
        .modifier(GlideGroup())
        // The camera: the one slide of the whole row.
        .offset(x: canvas.u(-CGFloat(offset) * CollectionRow.pitch))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: canvas.u(CollectionRow.bandHeight), alignment: .topLeading)
        .animation(reduceMotion ? nil : Self.glide, value: selectedID)
        .animation(reduceMotion ? nil : Self.glide, value: entries.map(\.id))
    }

    /// Covers from a few left of the screen to a few past its right edge (the same spare as Spotlight's row).
    private func visibleRange(count: Int, offset: Int) -> Range<Int> {
        let pitch = max(canvas.u(CollectionRow.pitch), 1)
        return SpotlightRowGeometry.window(count: count, offset: offset,
                                           tilesLeftOfStage: Int((canvas.stageOrigin.x / pitch).rounded(.up)),
                                           tilesAcross: Int((canvas.size.width / pitch).rounded(.up)))
    }

    private func cover(_ entry: Entry, selected: Bool) -> some View {
        let w = canvas.u(CollectionRow.coverWidth), h = canvas.u(CollectionRow.coverHeight)
        let face = RoundedRectangle(cornerRadius: canvas.u(12), style: .continuous)
        return ZStack {
            switch entry {
            case .catalog(let game):
                catalogFace(game, width: w, height: h, face: face)
            case .hub(let game):
                UnifiedHubTileArtwork(game: game, width: w, height: h, showsBadge: false)
                    .clipShape(face)
                    .shadow(color: .black.opacity(0.55), radius: canvas.u(9))
            }
            SeleneShine(cornerRadius: canvas.u(12), active: selected)
                .frame(width: w, height: h)
            SeleneTileRing(cornerRadius: canvas.u(18), active: selected)
                .frame(width: w + canvas.u(12), height: h + canvas.u(12))
        }
        .frame(width: w, height: h)
        .scaleEffect(selected ? CollectionRow.selectedScale : 1)
        .contentShape(Rectangle())
        // The single click selects at once; it does not wait for a possible double click.
        .onTapGesture(count: 2) { onActivate(entry.id) }
        .simultaneousGesture(TapGesture().onEnded { onSelect(entry.id) })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .task(id: entry.id) {
            if case .catalog(let game) = entry, let native = game.nxnativeGame { needsMetadata(native) }
        }
    }

    @ViewBuilder
    private func catalogFace(_ game: CatalogGame, width w: CGFloat, height h: CGFloat,
                             face: RoundedRectangle) -> some View {
        ZStack {
            Group {
                if let native = game.nxnativeGame {
                    nativeCover(native, width: w, height: h)
                        .frame(width: w, height: h)
                        .clipShape(face)
                        // One picture that grows and slides whole: a drawn cover's title, a lock or build progress would
                        // otherwise snap to the pixel grid on their own at every step and shake against the cover.
                        .drawingGroup()
                        .shadow(color: .black.opacity(0.55), radius: canvas.u(9))
                } else {
                    CatalogNativeArtwork(game: game, look: PortingTileLook.make(catalog: game))
                        .frame(width: w, height: h)
                        .clipShape(face)
                }
            }
            if game.nxnativeGame == nil {
                PortingDownloadMark(look: PortingTileLook.make(catalog: game), width: w, height: h)
            }
        }
    }

    @ViewBuilder
    private func nativeCover(_ native: PortedGame, width w: CGFloat, height h: CGFloat) -> some View {
        let base = SwitchBoxArtCover(game: native, width: w, height: h, officialName: officialName(native),
                                     boxArt: boxArt, artwork: artwork, indexVersion: boxArtIndexVersion)
        if let portingProgress, native.id == portingGameID {
            base.modifier(PortingTileLookObserver(
                game: native,
                portingGameID: portingGameID,
                progressStore: portingProgress,
                cornerRadius: canvas.u(12)
            ))
        } else if portingProgress != nil {
            base.portingLook(PortingTileLook.make(game: native, portingGameID: nil, progress: nil),
                             cornerRadius: canvas.u(12))
        } else {
            base.portingLook(tileLook(native), cornerRadius: canvas.u(12))
        }
    }
}
