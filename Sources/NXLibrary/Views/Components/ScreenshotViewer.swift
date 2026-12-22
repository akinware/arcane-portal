import SwiftUI
import AppKit
import NXLibraryCore

/// Full-screen screenshot viewer (spec §6, Selene captures player): a 0.92
/// scrim, the image fitted, a "3 / 6" counter and hints. A pure view: the host
/// owns the state and routes input through `ScreenshotViewer.handle`. Present
/// it as an overlay inside the canvas root so the canvas scaling applies.
struct ScreenshotViewer: View {
    @Environment(\.seleneCanvas) private var canvas

    let titleID: String
    let urls: [URL]
    let state: ScreenshotViewerState
    let artwork: ArtworkStore
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    @State private var images: [Int: NSImage] = [:]
    /// The index on screen: stays on the last ready image until the new one lands.
    @State private var shown: Int?
    @State private var loads = ScreenshotLoadTracker()
    @State private var retryRound: UInt64 = 0
    @State private var refreshIndex: Int?

    private struct LoadKey: Hashable {
        let index: Int
        let retryRound: UInt64
    }

    enum Outcome { case ignored, moved, retry, close }

    /// Left/Right (and L/R) page, A requests retry of a failed image, B closes.
    static func handle(_ action: GamepadAction, state: inout ScreenshotViewerState) -> Outcome {
        switch action {
        case .navigateLeft, .tabPrevious: return state.previous() ? .moved : .ignored
        case .navigateRight, .tabNext: return state.next() ? .moved : .ignored
        case .confirm: state.requestRetry(); return .retry
        case .cancel: return .close
        default: return .ignored
        }
    }

    var body: some View {
        let presentation = loads.presentation(index: state.index, shown: shown)
        ZStack {
            Color.black.opacity(0.92)
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)

            if presentation != .failed, let shown, let image = images[shown] {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .contentShape(Rectangle())
                    .onTapGesture {} // A click on the image keeps it open.
                    .padding(.horizontal, canvas.u(64))
                    .padding(.vertical, canvas.u(96))
                    .id(shown)
                    .accessibilityHidden(shown != state.index)
                    .transition(.opacity)
            }

            if presentation == .failed {
                VStack(spacing: canvas.u(16)) {
                    Text(L10n.text("Screenshot could not be loaded."))
                        .seleneFont(19, .medium)
                        .foregroundStyle(SeleneTheme.ink)
                    SeleneActionButton(accessibilityLabel: L10n.text("Try again"), action: retrySelected) {
                        HStack(spacing: canvas.u(10)) {
                            SelenePromptBadge(button: .a, height: 22)
                            Text(L10n.text("Try again")).seleneFont(18, .semibold)
                        }
                        .foregroundStyle(SeleneTheme.onFocus)
                        .padding(.horizontal, canvas.u(24))
                        .frame(minHeight: canvas.u(44))
                        .background(Capsule().fill(SeleneTheme.focus))
                    }
                }
                .padding(canvas.u(24))
                .background(RoundedRectangle(cornerRadius: canvas.u(16)).fill(SeleneTheme.glassSolid))
            } else if case .loading(let previous) = presentation {
                // The old image may remain briefly, but is labelled as the previous image while loading.
                VStack(spacing: canvas.u(8)) {
                    Text(L10n.text("Loading…")).seleneFont(19, .medium)
                    if previous != nil {
                        Text(L10n.text("Showing previous screenshot")).seleneFont(15)
                    }
                }
                .foregroundStyle(SeleneTheme.ink)
                .padding(canvas.u(24))
                .background(RoundedRectangle(cornerRadius: canvas.u(16)).fill(SeleneTheme.glassSolid))
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text(state.label)
                    .seleneFont(17)
                    .foregroundStyle(SeleneTheme.ink60)
                    .padding(.bottom, canvas.u(52))
                    .allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                SeleneHintsBar(left: [HintItem(.b, L10n.text("Back"), action: onClose)],
                               right: [HintItem(.lb, "‹", accessibilityLabel: L10n.text("Previous screenshot"), action: onPrevious),
                                       HintItem(.rb, "›", accessibilityLabel: L10n.text("Next screenshot"), action: onNext)],
                               bottom: SeleneBottomScrim.hintsBottom, leftInset: 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Opacity animations always run, reduce motion or not.
        .animation(.easeOut(duration: 0.2), value: shown)
        .onChange(of: state.retryRevision) { retrySelected() }
        .task(id: LoadKey(index: state.index, retryRound: retryRound)) {
            let current = state.index
            let refresh = refreshIndex == current
            refreshIndex = nil
            let request = loads.begin(index: current)
            await load(current, for: request, forceRefresh: refresh)
            guard loads.accepts(request, cancelled: Task.isCancelled) else { return }
            if images[current] != nil { shown = current } else if loads.failed.contains(current) { shown = nil }
            for neighbour in [current + 1, current - 1] {
                guard loads.accepts(request, cancelled: Task.isCancelled) else { return }
                await load(neighbour, for: request)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.format("Screenshot %@", [String(describing: state.label)]))
    }

    private func retrySelected() {
        guard loads.retry(index: state.index) else { return }
        SoundEffectService.shared.play(.click)
        refreshIndex = state.index
        retryRound &+= 1
    }

    @MainActor
    private func load(_ index: Int, for request: ScreenshotLoadTracker.Request, forceRefresh: Bool = false) async {
        guard loads.accepts(request, for: index, cancelled: Task.isCancelled),
              images[index] == nil, !loads.failed.contains(index), urls.indices.contains(index) else { return }
        guard let file = await artwork.screenshot(titleID: titleID, index: index, remoteURL: urls[index], forceRefresh: forceRefresh),
              let decoded = await GameArtLoader.decode(at: file, maxPixelSize: 2560) else {
            loads.recordFailure(index: index, for: request, cancelled: Task.isCancelled)
            return
        }
        guard loads.accepts(request, for: index, cancelled: Task.isCancelled) else { return }
        images[index] = decoded
        // Keep only the current image and its neighbours.
        for key in images.keys where abs(key - state.index) > 1 && key != shown { images[key] = nil }
    }
}
