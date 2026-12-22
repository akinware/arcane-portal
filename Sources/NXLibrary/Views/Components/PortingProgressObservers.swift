import SwiftUI
import NXLibraryCore
import ArcanePorting

/// Observes `PortingProgressStore` only for a single porting tile so progress ticks do not redraw
/// Spotlight, Collection, or sibling tiles in the row.
struct PortingTileLookObserver: ViewModifier {
    let game: PortedGame
    let portingGameID: UUID?
    @ObservedObject var progressStore: PortingProgressStore
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content.portingLook(
            PortingTileLook.make(game: game, portingGameID: portingGameID, progress: progressStore.progress),
            cornerRadius: cornerRadius
        )
    }
}

/// Leaf ETA text view observing `PortingProgressStore` so Spotlight, Details, and Add Game
/// do not redraw their surrounding hierarchies on every build progress tick.
struct PortingETAText: View {
    @ObservedObject var progressStore: PortingProgressStore
    let isBuilding: Bool
    let lastFinishingSeconds: TimeInterval?
    var fallback: String? = nil
    var fontSize: CGFloat = 16
    var color: Color = SeleneTheme.ink75
    var multilineAlignment: TextAlignment = .leading
    var lineLimit: Int? = nil
    var animated: Bool = false

    private var text: String? {
        guard isBuilding, let progress = progressStore.progress else { return fallback }
        return PortingETA.text(progress, lastFinishingSeconds: lastFinishingSeconds) ?? fallback
    }

    var body: some View {
        if let text {
            let label = Text(text)
                .seleneFont(fontSize)
                .foregroundColor(color)
                .multilineTextAlignment(multilineAlignment)
                .lineLimit(lineLimit)
            if animated {
                label.transition(.opacity)
            } else {
                label
            }
        }
    }
}
