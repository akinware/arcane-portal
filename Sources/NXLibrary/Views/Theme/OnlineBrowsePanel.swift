import SwiftUI
import AppKit
import NXLibraryCore

/// One source's grid as the Theme screen browses it: the state, and its pages
/// loading in the background. The screen never waits on the network.
@MainActor
final class OnlineBrowser: ObservableObject {
    typealias PageLoader = @Sendable (BackgroundSourceID, BackgroundCategory, String, Int) async throws -> OnlinePage

    @Published private(set) var state: OnlineBrowseState?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published private(set) var errorMessage: String?
    private var task: Task<Void, Never>?
    private var generation = 0
    private let loadPage: PageLoader

    init(loadPage: @escaping PageLoader = { source, category, query, page in
        try await OnlineBackgroundService.shared.page(source, category: category, query: query, page: page)
    }) {
        self.loadPage = loadPage
    }

    var phase: AsyncBrowsePhase {
        guard let state else { return .idle }
        let isSearchIdle = state.category.isSearch && state.query.isEmpty
        let message = failed
            ? (errorMessage ?? L10n.format("%@ is unavailable right now.", [state.source.title]))
            : nil
        return AsyncBrowsePhase.resolve(
            hasItems: !state.items.isEmpty,
            isLoading: loading,
            errorMessage: message,
            isIdle: isSearchIdle
        )
    }

    func open(_ source: BackgroundSourceID) {
        reset()
        state = OnlineBrowseState(source: source)
        loadIfWanted()
    }

    func close() {
        reset()
        state = nil
    }

    /// Clears any failed state and re-requests the current page for the active category and query.
    func retry() {
        guard state != nil else { return }
        reset()
        loadIfWanted(force: true)
    }

    /// Changes the state; a new category or search drops the page on its way.
    @discardableResult
    func update(_ change: (inout OnlineBrowseState) -> Bool) -> Bool {
        guard var next = state else { return false }
        let before = (next.categoryIndex, next.query, next.nextPage, next.items.isEmpty)
        let changed = change(&next)
        let restarted = (next.categoryIndex, next.query) != (before.0, before.1)
            || next.nextPage < before.2
            || (next.items.isEmpty && !before.3)
            || (next.items.isEmpty && next.nextPage == 1 && (failed || errorMessage != nil))
        if restarted {
            reset()
        }
        state = next
        loadIfWanted()
        return changed
    }

    private func reset() {
        task?.cancel()
        task = nil
        generation += 1
        loading = false
        failed = false
        errorMessage = nil
    }

    private func loadIfWanted(force: Bool = false) {
        guard let state, !loading, !failed else { return }
        guard force ? (state.hasMore && !(state.category.isSearch && state.query.isEmpty)) : state.wantsMore else { return }
        let key = (state.source, state.category, state.query, state.nextPage)
        generation += 1
        let activeGeneration = generation
        let loader = loadPage
        loading = true
        errorMessage = nil
        task = Task { [weak self] in
            do {
                let page = try await loader(key.0, key.1, key.2, key.3)
                guard let self, !Task.isCancelled, self.generation == activeGeneration,
                      var current = self.state, current.source == key.0,
                      current.category == key.1, current.query == key.2, current.nextPage == key.3 else { return }
                self.loading = false
                self.task = nil
                current.append(page)
                self.state = current
                self.loadIfWanted()
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.generation == activeGeneration,
                      let current = self.state, current.source == key.0,
                      current.category == key.1, current.query == key.2, current.nextPage == key.3 else { return }
                self.loading = false
                self.task = nil
                self.failed = true
                self.errorMessage = AsyncBrowsePhase.userFacingMessage(
                    for: error,
                    fallback: L10n.format("%@ is unavailable right now.", [current.source.title])
                )
            }
        }
    }
}

/// The download of the chosen item, with its progress. Cancelling forgets it.
@MainActor
final class OnlineTransfer: ObservableObject {
    @Published private(set) var itemID: String?
    @Published private(set) var progress: Double = 0
    private var task: Task<Void, Never>?

    func start(_ item: OnlineBackground, done: @escaping (Result<String, Error>) -> Void) {
        task?.cancel()
        itemID = item.id
        progress = 0
        let report: @Sendable (Double) -> Void = { share in
            Task { @MainActor in
                if self.itemID == item.id { self.progress = share }
            }
        }
        task = Task { [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try await OnlineBackgroundService.shared.download(item, progress: report))
            } catch {
                result = .failure(error)
            }
            guard let self, self.itemID == item.id else { return }
            self.itemID = nil
            done(result)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        itemID = nil
    }
}

/// The left column while browsing a source: category chips, the search field on
/// Search, a status line, and the grid of thumbnails with their resolution badges.
struct OnlineBrowsePanel: View {
    let state: OnlineBrowseState
    let phase: AsyncBrowsePhase
    let loading: Bool
    let failed: Bool
    let errorMessage: String?
    let downloadingID: String?
    let progress: Double
    /// Ids (online/<source>-<id>) already downloaded.
    let downloaded: Set<String>
    @Binding var searchText: String
    var searchFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onChip: (Int) -> Void
    let onTile: (Int) -> Void
    let onRetry: () -> Void
    let onClearSearch: () -> Void

    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    static let gridHeight: CGFloat = 500

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            chips
                .padding(.bottom, canvas.u(14))
            if state.category.isSearch {
                searchField
                    .padding(.bottom, canvas.u(10))
            }
            Text(status)
                .seleneFont(13, .semibold)
                .foregroundColor(SeleneTheme.ink.opacity(0.55))
                .padding(.leading, canvas.u(10))
                .padding(.bottom, canvas.u(10))
            grid
        }
    }

    private var status: String {
        let source = state.source.title
        if failed { return L10n.format("%@ IS UNAVAILABLE RIGHT NOW", [String(describing: source.uppercased())]) }
        if state.category.isSearch && state.query.isEmpty { return L10n.text("TYPE WHAT YOU'RE LOOKING FOR, THEN RETURN") }
        if state.items.isEmpty { return loading ? L10n.format("LOOKING ON %@…", [String(describing: source.uppercased())]) : L10n.text("NOTHING FOUND") }
        return L10n.format("ONLINE · %@ · %@", [String(describing: source.uppercased()), String(describing: state.category.displayTitle.uppercased())])
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: canvas.u(6)) {
                    ForEach(Array(state.categories.enumerated()), id: \.offset) { index, category in
                        let selected = index == state.categoryIndex
                        Text(category.displayTitle)
                            .seleneFont(16, .semibold)
                            .foregroundColor(selected ? SeleneTheme.ink : SeleneTheme.ink60)
                            .padding(.horizontal, canvas.u(16))
                            .padding(.vertical, canvas.u(8))
                            .background(Capsule().fill(selected ? SeleneTheme.glassSolid : Color.clear))
                            .overlay(Capsule().strokeBorder(SeleneTheme.focus, lineWidth: canvas.u(2.5))
                                .padding(canvas.u(-3))
                                .opacity(selected && state.focus == .chips ? 1 : 0))
                            .contentShape(Capsule())
                            .onTapGesture { onChip(index) }
                            .id(index)
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(canvas.u(5))
            }
            .scrollIndicators(.hidden)
            .frame(width: canvas.u(3 * 226))
            .onChange(of: state.categoryIndex) { _, index in
                withAnimation(reduceMotion ? nil : SeleneTheme.quick) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: canvas.u(10)) {
            MaterialIconView(.search, size: 22).foregroundColor(SeleneTheme.ink60)
            TextField("", text: $searchText, prompt: Text(L10n.format("Search %@", [String(describing: state.source.title)])).foregroundColor(SeleneTheme.ink60))
                .textFieldStyle(.plain)
                .seleneFont(18)
                .foregroundColor(SeleneTheme.ink)
                .focused(searchFocused)
                .onSubmit(onSubmit)
        }
        .padding(.horizontal, canvas.u(16))
        .padding(.vertical, canvas.u(10))
        .background(Capsule().fill(SeleneTheme.glassSolid))
        .frame(width: canvas.u(3 * 226 - 20))
        .padding(.leading, canvas.u(10))
    }

    private var grid: some View {
        let height = Self.gridHeight - (state.category.isSearch ? 58 : 0)
        let items = state.items
        let focusedIndex: Int? = { if case .tile(let index) = state.focus { return index } else { return nil } }()
        return Group {
            if items.isEmpty {
                SeleneAsyncStateView(
                    phase: phase,
                    placeholderStyle: .grid(columns: OnlineBrowseState.columns, rows: 3),
                    idleIcon: .search,
                    idleTitle: L10n.format("Search %@", [state.source.title]),
                    idleMessage: L10n.text("Type what you're looking for, then press Return."),
                    loadingMessage: L10n.format("Looking on %@…", [state.source.title]),
                    emptyIcon: .search,
                    emptyTitle: L10n.text("Nothing found"),
                    emptyMessage: state.category.isSearch
                        ? L10n.text("Try different keywords or clear your search.")
                        : L10n.text("No wallpapers are available in this category right now."),
                    errorTitle: L10n.format("Couldn't load %@", [state.source.title]),
                    primaryAction: emptyGridPrimaryAction,
                    secondaryAction: emptyGridSecondaryAction
                )
                .frame(width: canvas.u(3 * 226), height: canvas.u(height))
                .clipped()
                .mask {
                        if phase.isLoading {
                            LinearGradient(stops: [.init(color: .black, location: 0),
                                                   .init(color: .black, location: 1 - 150 / height),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        } else {
                            Color.black
                        }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(stride(from: 0, to: items.count, by: OnlineBrowseState.columns)), id: \.self) { first in
                                HStack(spacing: 0) {
                                    ForEach(first..<min(first + OnlineBrowseState.columns, items.count), id: \.self) { index in
                                        let item = items[index]
                                        SeleneActionButton(
                                            accessibilityLabel: L10n.format("%@, %@ by %@", [String(describing: item.title), String(describing: item.width), String(describing: item.height)]),
                                            action: { onTile(index) }
                                        ) {
                                            OnlineTile(item: item, focused: index == focusedIndex,
                                                       downloaded: downloaded.contains(OnlineDownload.wallpaperID(for: item)),
                                                       progress: downloadingID == item.id ? progress : nil)
                                        }
                                        .accessibilityAddTraits(index == focusedIndex ? .isSelected : [])
                                        .id(index)
                                    }
                                }
                            }
                            if failed {
                                HStack(spacing: canvas.u(14)) {
                                    MaterialIconView(.info, size: 20)
                                        .foregroundColor(SeleneTheme.danger)
                                    Text(errorMessage ?? L10n.format("%@ is unavailable right now.", [state.source.title]))
                                        .seleneFont(14)
                                        .foregroundColor(SeleneTheme.ink75)
                                        .lineLimit(2)
                                    Spacer()
                                    SelenePillButton(
                                        title: L10n.text("Retry"),
                                        icon: .restartAlt,
                                        iconSize: 16,
                                        minWidth: 112,
                                        height: 38,
                                        horizontalPadding: 18,
                                        focused: false,
                                        action: onRetry
                                    )
                                }
                                .padding(.horizontal, canvas.u(16))
                                .padding(.vertical, canvas.u(12))
                                .background(
                                    RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                        .fill(SeleneTheme.glassLight)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                        .strokeBorder(SeleneTheme.danger.opacity(0.45), lineWidth: 1)
                                )
                                .padding(.horizontal, canvas.u(11))
                                .padding(.top, canvas.u(10))
                            }
                        }
                        .padding(.vertical, canvas.u(10))
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: canvas.u(3 * 226), height: canvas.u(height))
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black, location: 1 - 150 / height),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom)
                    }
                    .onChange(of: focusedIndex) { _, index in
                        guard let index else { return }
                        withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                            proxy.scrollTo(index - index % OnlineBrowseState.columns, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var emptyGridPrimaryAction: SeleneAsyncStateAction? {
        switch phase {
        case .failed:
            return SeleneAsyncStateAction(
                title: L10n.text("Retry"),
                icon: .restartAlt,
                focused: !searchFocused.wrappedValue,
                action: onRetry
            )
        case .empty where state.category.isSearch:
            return SeleneAsyncStateAction(
                title: "Clear Search",
                icon: .close,
                focused: false,
                action: onClearSearch
            )
        default:
            return nil
        }
    }

    private var emptyGridSecondaryAction: SeleneAsyncStateAction? {
        if case .failed = phase, state.category.isSearch, !state.query.isEmpty {
            return SeleneAsyncStateAction(
                title: "Clear Search",
                icon: .close,
                focused: false,
                action: onClearSearch
            )
        }
        return nil
    }
}

/// An online item: its thumbnail, a resolution badge, a check once downloaded,
/// and a progress ring while it downloads.
private struct OnlineTile: View {
    let item: OnlineBackground
    let focused: Bool
    let downloaded: Bool
    let progress: Double?

    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: canvas.u(12), style: .continuous)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(SeleneTheme.baseGradient)
            WallpaperThumb(url: item.thumbnailURL)
            HStack(spacing: canvas.u(4)) {
                if item.kind == .video { MaterialIconView(.play, size: 13) }
                Text(ResolutionBadge.label(width: item.width, height: item.height)).seleneFont(12, .semibold)
            }
            .foregroundColor(.white)
            .padding(.horizontal, canvas.u(7))
            .padding(.vertical, canvas.u(3))
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .padding(canvas.u(7))
            if downloaded {
                MaterialIconView(.check, size: 20)
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.6), radius: canvas.u(4))
                    .padding(canvas.u(7))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let progress {
                Color.black.opacity(0.45)
                ZStack {
                    Circle().stroke(Color.white.opacity(0.25), lineWidth: canvas.u(4))
                    Circle().trim(from: 0, to: max(0.02, progress))
                        .stroke(SeleneTheme.focus, style: StrokeStyle(lineWidth: canvas.u(4), lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .linear(duration: 0.15), value: progress)
                }
                .frame(width: canvas.u(44), height: canvas.u(44))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: canvas.u(204), height: canvas.u(115))
        .clipShape(shape)
        .overlay(shape.strokeBorder(SeleneTheme.ink15, lineWidth: 1))
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(15), style: .continuous)
                .strokeBorder(SeleneTheme.focus, lineWidth: canvas.u(3))
                .padding(canvas.u(-4))
                .opacity(focused ? 1 : 0))
        .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
        .animation(reduceMotion ? nil : SeleneTheme.quick, value: focused)
        .padding(.horizontal, canvas.u(11))
        .padding(.top, canvas.u(13))
        .padding(.bottom, canvas.u(14))
    }
}
