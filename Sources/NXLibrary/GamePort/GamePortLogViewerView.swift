import AppKit
import NXLibraryCore
import SwiftUI

/// Shell-level wrapper that observes `GamePortConsoleModel.shared` independently so `AppShellView`
/// never redraws when GamePort state changes.
struct GamePortLogViewerOverlay: View {
    let viewModel: AppViewModel
    let showsHints: Bool
    var gp = GamePortConsoleModel.shared

    var body: some View {
        if let request = gp.logViewerRequest {
            GamePortLogViewerView(
                request: request,
                viewModel: viewModel,
                showsHints: showsHints,
                onClose: { gp.closeLogViewer() }
            )
            .id(request.id)
            .transition(.opacity)
        }
    }
}

/// One row in the per-game log viewer.
private struct GamePortLogDisplayLine: Identifiable, Equatable {
    let id: String
    let timestamp: String?
    let text: String
    let level: LogLevel
}

/// Controls in the single horizontal toolbar of `GamePortLogViewerView`.
private enum GamePortLogViewerControl: Hashable {
    case source(GamePortLogSourceKind)
    case file
    case search
    case liveTail
    case copy
    case reveal
}

/// Selene-styled per-game Wine, Bridge, Steam, and GamePort status log viewer overlay.
///
/// Starts with the single selected file and defaults `Live tail` off. When `Live tail` is
/// explicitly enabled, only the selected file is polled incrementally off `@MainActor`.
///
/// Input: Left/Right move across controls, LB/RB (or Q/E) switch source tabs, A activates,
/// Up/Down scroll 8 lines at a time (scrolling up pauses Live tail), Cmd+F starts search,
/// B or Esc leaves search first and then closes the viewer.
struct GamePortLogViewerView: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    var gp = GamePortConsoleModel.shared

    let request: GamePortLogViewerRequest
    let viewModel: AppViewModel
    let showsHints: Bool
    let onClose: () -> Void

    @State private var source: GamePortLogSourceKind
    @State private var snapshot: GamePortLogSnapshot?
    @State private var selectedFileID: String?
    @State private var activeTail: GamePortLogTail?
    @State private var isLoading = false
    @State private var liveTail = false
    @State private var searchText = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var focus: GamePortLogViewerControl
    @State private var didCopy = false
    @State private var scrollIndex: Int?
    @State private var scrollTarget: String?
    @State private var scrollTick = 0
    @State private var keyMonitor: Any?

    private static let statusTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(
        request: GamePortLogViewerRequest,
        viewModel: AppViewModel,
        showsHints: Bool = true,
        onClose: @escaping () -> Void
    ) {
        self.request = request
        self.viewModel = viewModel
        self.showsHints = showsHints
        self.onClose = onClose
        _source = State(initialValue: request.initialSource)
        _focus = State(initialValue: .source(request.initialSource))
    }

    private var sourceFiles: [GamePortLogFile] {
        guard source != .status, let snapshot else { return [] }
        return snapshot.files(for: source)
    }

    private var activeFile: GamePortLogFile? {
        guard source != .status else { return nil }
        let candidates = sourceFiles
        if let selectedFileID, let match = candidates.first(where: { $0.id == selectedFileID }) {
            return match
        }
        return candidates.first
    }

    private var visibleControls: [GamePortLogViewerControl] {
        var list: [GamePortLogViewerControl] = GamePortLogSourceKind.allCases.map { .source($0) }
        if sourceFiles.count > 1 {
            list.append(.file)
        }
        list.append(contentsOf: [.search, .liveTail, .copy, .reveal])
        return list
    }

    private var rawLines: [GamePortLogDisplayLine] {
        switch source {
        case .status:
            return gp.statusLogEntries.map { entry in
                GamePortLogDisplayLine(
                    id: "status-\(entry.id.uuidString)",
                    timestamp: Self.statusTimeFormatter.string(from: entry.timestamp),
                    text: entry.message,
                    level: Self.inferredLevel(for: entry.message)
                )
            }
        case .latest, .bridge, .steam:
            guard let tail = activeTail else { return [] }
            let fileKey = activeFile?.id ?? source.rawValue
            return tail.lines.enumerated().map { idx, line in
                GamePortLogDisplayLine(
                    id: "\(fileKey)-\(idx)",
                    timestamp: nil,
                    text: line,
                    level: Self.inferredLevel(for: line)
                )
            }
        }
    }

    private var filteredLines: [GamePortLogDisplayLine] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = rawLines
        guard !query.isEmpty else { return lines }
        return lines.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private var isTruncated: Bool {
        guard source != .status else { return false }
        return activeTail?.wasTruncated ?? false
    }

    private var loadTaskID: String {
        "\(request.profileID ?? "")|\(source.rawValue)|\(selectedFileID ?? "")"
    }

    private var liveTailTaskID: String {
        "\(loadTaskID)|\(liveTail)"
    }

    private var headerSubtitle: String {
        let lines = filteredLines
        let total = rawLines.count
        var parts: [String] = []
        if let file = activeFile, source != .status {
            if sourceFiles.count > 1, let idx = sourceFiles.firstIndex(of: file) {
                parts.append("\(file.name) (\(idx + 1)/\(sourceFiles.count))")
            } else {
                parts.append(file.name)
            }
        } else if source == .status {
            parts.append("GamePort statusLog")
        }
        if lines.count == total {
            parts.append(L10n.count("%lld lines", total))
        } else {
            parts.append(L10n.format("Visible lines: %@ / %@", [String(lines.count), String(total)]))
        }
        if isTruncated {
            parts.append("Tail capped")
        }
        if let omitted = snapshot?.omittedFileCount, omitted > 0, source != .status {
            parts.append("+\(omitted) older files omitted")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let lines = filteredLines
        ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }

            VStack(spacing: 0) {
                column(lines)
                if showsHints {
                    SeleneHintsBar(
                        left: [
                            HintItem(.b, searching ? L10n.text("Done") : L10n.text("Close"), action: {
                                if searching { endSearch() } else { close() }
                            }),
                            HintItem(.lb, L10n.text("Prev tab"), action: { shiftSource(by: -1) }),
                            HintItem(.rb, L10n.text("Next tab"), action: { shiftSource(by: 1) }),
                        ],
                        right: [HintItem(.a, aLabel)],
                        bottom: SeleneBottomScrim.hintsBottom,
                        leftInset: 18
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            installKeyMonitor()
            SeleneAnnouncer.shared.announce(
                "Logs for \(request.title), \(source.title)",
                priority: .medium,
                key: "gameport.logViewer.open"
            )
        }
        .onDisappear {
            removeKeyMonitor()
            SeleneAnnouncer.shared.cancel(key: "gameport.logViewer.filter")
            SeleneAnnouncer.shared.reset(key: "gameport.logViewer.filter")
            SeleneAnnouncer.shared.reset(key: "gameport.logViewer.open")
        }
        .task(id: loadTaskID) {
            await loadSelectedLog(showSpinner: true, incremental: false)
        }
        .task(id: liveTailTaskID) {
            guard liveTail, source != .status, request.profileID != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { break }
                await loadSelectedLog(showSpinner: false, incremental: true)
            }
        }
        .onChange(of: source) { _, _ in
            if focus == .file && sourceFiles.count <= 1 {
                focus = .source(source)
            }
            announceCount(debounce: 0)
        }
        .onChange(of: searchText) { _, _ in
            announceCount(debounce: SeleneAnnouncer.searchDebounce)
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxGamePortLogViewerGamepadAction)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    // MARK: - Layout

    private func column(_ lines: [GamePortLogDisplayLine]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("GAMEPORT LOGS")
                .seleneFont(15, .semibold)
                .tracking(1.2)
                .foregroundColor(SeleneTheme.ink60)
                .padding(.leading, canvas.u(8))

            HStack(alignment: .firstTextBaseline) {
                Text(request.title)
                    .seleneFont(38)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: canvas.u(20))
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Text(headerSubtitle)
                    .seleneFont(14)
                    .monospacedDigit()
                    .foregroundColor(SeleneTheme.ink60)
                    .lineLimit(1)
            }
            .padding(.horizontal, canvas.u(6))

            controls
                .padding(.top, canvas.u(14))
                .padding(.bottom, sourceFiles.count > 1 ? canvas.u(8) : canvas.u(16))

            if sourceFiles.count > 1 {
                fileStrip
                    .padding(.bottom, canvas.u(12))
            }

            logPanel(lines)
        }
        .frame(width: canvas.u(1240), alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, canvas.u(90))
        .padding(.bottom, canvas.u(28))
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private var controls: some View {
        HStack(spacing: canvas.u(6)) {
            ForEach(GamePortLogSourceKind.allCases) { kind in
                pill(.source(kind)) {
                    Text(kind.title)
                        .seleneFont(15, source == kind ? .semibold : .regular)
                        .foregroundColor(source == kind ? SeleneTheme.ink : SeleneTheme.ink60)
                }
                .background(Capsule().fill(source == kind ? SeleneTheme.glassLight : Color.clear))
            }

            if sourceFiles.count > 1, let file = activeFile {
                let idx = (sourceFiles.firstIndex(of: file) ?? 0) + 1
                pill(.file) {
                    Text("File \(idx)/\(sourceFiles.count)")
                        .seleneFont(14)
                        .monospacedDigit()
                        .foregroundColor(SeleneTheme.ink)
                }
                .background(Capsule().fill(SeleneTheme.glassLight))
            }

            Spacer(minLength: canvas.u(12))

            pill(.search) {
                HStack(spacing: canvas.u(8)) {
                    MaterialIconView(.search, size: 16)
                        .foregroundColor(SeleneTheme.ink60)
                    if searching {
                        TextField(L10n.text("Search"), text: $searchText)
                            .textFieldStyle(.plain)
                            .seleneFont(15)
                            .foregroundColor(SeleneTheme.ink)
                            .focused($searchFocused)
                            .onSubmit(endSearch)
                    } else {
                        Text(searchText.isEmpty ? L10n.text("Search") : searchText)
                            .seleneFont(15)
                            .foregroundColor(searchText.isEmpty ? SeleneTheme.ink60 : SeleneTheme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .frame(width: canvas.u(180), alignment: .leading)
            }
            .background(Capsule().fill(SeleneTheme.glassLight))

            pill(.liveTail) {
                HStack(spacing: canvas.u(8)) {
                    Circle()
                        .fill(liveTail ? PortingLogBox.softGreen : SeleneTheme.ink25)
                        .frame(width: canvas.u(7), height: canvas.u(7))
                    Text("Live tail")
                        .seleneFont(15)
                        .foregroundColor(liveTail ? SeleneTheme.ink : SeleneTheme.ink60)
                }
            }

            pill(.copy) {
                Text(didCopy ? L10n.text("Copied") : "Copy Log")
                    .seleneFont(15)
                    .foregroundColor(SeleneTheme.ink)
            }

            pill(.reveal) {
                Text("Show Logs in Finder")
                    .seleneFont(15)
                    .foregroundColor(SeleneTheme.ink)
            }
        }
        .padding(.horizontal, canvas.u(4))
    }

    private var fileStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: canvas.u(6)) {
                ForEach(sourceFiles) { file in
                    let isSelected = file.id == activeFile?.id
                    Button {
                        selectFile(file)
                    } label: {
                        Text(file.name)
                            .seleneFont(13, isSelected ? .semibold : .regular, design: .monospaced)
                            .foregroundColor(isSelected ? SeleneTheme.ink : SeleneTheme.ink60)
                            .padding(.horizontal, canvas.u(12))
                            .frame(height: canvas.u(28))
                            .background(
                                Capsule().fill(isSelected ? SeleneTheme.glassLight : Color.white.opacity(0.05))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, canvas.u(6))
        }
        .scrollIndicators(.hidden)
    }

    private func pill<Label: View>(_ control: GamePortLogViewerControl, @ViewBuilder label: () -> Label) -> some View {
        label()
            .padding(.horizontal, canvas.u(15))
            .frame(height: canvas.u(36))
            .contentShape(Capsule())
            .seleneRowFocus(focus == control, radius: canvas.u(18))
            .onTapGesture {
                focus = control
                activate(control)
            }
            .accessibilityAddTraits(.isButton)
    }

    private func logPanel(_ lines: [GamePortLogDisplayLine]) -> some View {
        let radius = canvas.u(18)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if lines.isEmpty {
                        emptyState
                    } else {
                        ForEach(lines) { line in
                            logRow(line).id(line.id)
                        }
                    }
                }
                .padding(.vertical, canvas.u(16))
            }
            .scrollIndicators(.hidden)
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: canvas.u(14))
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: canvas.u(14))
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(SeleneTheme.glassLight))
            .onAppear { scrollToEnd(proxy, animated: false) }
            .onChange(of: lines.last?.id) { _, _ in
                if liveTail { scrollToEnd(proxy, animated: false) }
            }
            .onChange(of: source) { _, _ in resetScroll(proxy) }
            .onChange(of: selectedFileID) { _, _ in resetScroll(proxy) }
            .onChange(of: searchText) { _, _ in resetScroll(proxy) }
            .onChange(of: scrollTick) { _, _ in
                if let scrollTarget {
                    withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                        proxy.scrollTo(scrollTarget, anchor: .center)
                    }
                } else {
                    scrollToEnd(proxy, animated: true)
                }
            }
        }
    }

    private func logRow(_ line: GamePortLogDisplayLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: canvas.u(14)) {
            if let timestamp = line.timestamp {
                Text(timestamp)
                    .seleneFont(12, .regular, design: .monospaced)
                    .foregroundColor(SeleneTheme.ink60)
                    .frame(width: canvas.u(64), alignment: .leading)
            }
            Text(line.text)
                .seleneFont(13, line.level == .step ? .medium : .regular, design: .monospaced)
                .foregroundColor(color(for: line.level))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, canvas.u(24))
        .padding(.vertical, canvas.u(3))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line.timestamp.map { "\($0), \(line.text)" } ?? line.text)
    }

    private var emptyState: some View {
        let hasAnyRaw = !rawLines.isEmpty
        return VStack(spacing: canvas.u(8)) {
            MaterialIconView(.terminal, size: 30)
                .foregroundColor(SeleneTheme.ink60)
            Text(hasAnyRaw ? L10n.text("No lines match") : L10n.text("Nothing yet"))
                .seleneFont(19, .medium)
                .foregroundColor(SeleneTheme.ink82)
            Text(emptyMessage(hasAnyRaw: hasAnyRaw))
                .seleneFont(14)
                .foregroundColor(SeleneTheme.ink60)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: canvas.u(360))
        .padding(.horizontal, canvas.u(40))
    }

    private func emptyMessage(hasAnyRaw: Bool) -> String {
        if hasAnyRaw {
            return L10n.text("Try another filter or search.")
        }
        if source == .status {
            return "GamePort activity and launch events will appear here."
        }
        if request.profileID == nil {
            return "No Windows game profile is selected. Switch to Status to inspect GamePort activity."
        }
        switch source {
        case .latest:
            return "No Wine, Bridge, or Steam log files exist yet for this game. Try launching it or switch to Status."
        case .bridge:
            return "No bridge-game.log or profile log file exists yet for this game."
        case .steam:
            return "No Windows Steam log files (cef_log.txt, bootstrap_log.txt) exist yet for this game."
        case .status:
            return "GamePort activity and launch events will appear here."
        }
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .info: return SeleneTheme.ink75
        case .step: return SeleneTheme.ink
        case .success: return PortingLogBox.softGreen
        case .warning: return Color(hex: 0xF0D29A)
        case .error: return PortingPillCopy.softRed
        }
    }

    private static func inferredLevel(for text: String) -> LogLevel {
        if text.hasPrefix("✗") || text.localizedCaseInsensitiveContains("error") || text.localizedCaseInsensitiveContains("fatal") {
            return .error
        }
        if text.hasPrefix("✓") {
            return .success
        }
        if text.hasPrefix("▶") || text.hasPrefix("--- ") {
            return .step
        }
        if text.localizedCaseInsensitiveContains("warn") || text.localizedCaseInsensitiveContains("fixme") {
            return .warning
        }
        return .info
    }

    // MARK: - Loading & Actions

    private func loadSelectedLog(showSpinner: Bool, incremental: Bool) async {
        guard source != .status else {
            isLoading = false
            return
        }
        guard let profileID = request.profileID else {
            snapshot = nil
            activeTail = nil
            isLoading = false
            return
        }
        if showSpinner { isLoading = true }
        let priorTail = incremental ? activeTail : nil
        let fresh = await gp.readProfileLogs(
            profileID: profileID,
            source: source,
            selectedFileID: selectedFileID,
            previousTail: priorTail
        )
        guard !Task.isCancelled else { return }
        let freshTail = fresh.selectedTail(for: source)
        if snapshot?.files != fresh.files || snapshot?.totalDiscoveredFileCount != fresh.totalDiscoveredFileCount {
            snapshot = fresh
        } else if snapshot == nil {
            snapshot = fresh
        }
        if !incremental || freshTail?.didChange == true || activeTail != freshTail {
            activeTail = freshTail
        }
        if showSpinner { isLoading = false }
    }

    private func selectFile(_ file: GamePortLogFile) {
        guard activeFile?.id != file.id else { return }
        selectedFileID = file.id
        activeTail = nil
        SoundEffectService.shared.play(.key)
        SeleneAnnouncer.shared.announce(file.name, priority: .low, key: "gameport.logViewer.filter")
    }

    private func cycleSelectedFile() {
        let candidates = sourceFiles
        guard candidates.count > 1 else { return }
        let currentIdx = activeFile.flatMap { candidates.firstIndex(of: $0) } ?? 0
        let next = candidates[(currentIdx + 1) % candidates.count]
        selectFile(next)
    }

    private var aLabel: String {
        switch focus {
        case .source(let kind): return kind.title
        case .file: return activeFile?.name ?? "Next file"
        case .search: return searching ? L10n.text("Done") : L10n.text("Search")
        case .liveTail: return liveTail ? L10n.text("Stop following") : "Live tail"
        case .copy: return "Copy Log"
        case .reveal: return "Show Logs in Finder"
        }
    }

    private func shiftSource(by delta: Int) {
        let all = GamePortLogSourceKind.allCases
        guard let idx = all.firstIndex(of: source) else { return }
        let next = all[(idx + delta + all.count) % all.count]
        source = next
        selectedFileID = nil
        activeTail = nil
        focus = .source(next)
        SoundEffectService.shared.play(.key)
    }

    private func move(by delta: Int) {
        let all = visibleControls
        let current = all.firstIndex(of: focus) ?? 0
        let next = min(max(current + delta, 0), all.count - 1)
        guard next != current else { return }
        focus = all[next]
        SoundEffectService.shared.play(.focus)
    }

    private func activate(_ control: GamePortLogViewerControl) {
        switch control {
        case .source(let kind):
            guard source != kind else { return }
            source = kind
            selectedFileID = nil
            activeTail = nil
            SoundEffectService.shared.play(.key)
        case .file:
            cycleSelectedFile()
        case .search:
            searching ? endSearch() : startSearch()
        case .liveTail:
            liveTail.toggle()
            if liveTail {
                scrollIndex = nil
                scrollTarget = nil
                scrollTick += 1
            }
            SoundEffectService.shared.play(.key)
        case .copy:
            copyActiveLog()
        case .reveal:
            revealLogs()
        }
    }

    private func copyActiveLog() {
        let lines = filteredLines.map { line in
            if let timestamp = line.timestamp {
                return "[\(timestamp)] \(line.text)"
            }
            return line.text
        }
        let scrubbed = GamePortLogReader.scrubbedCopyText(lines: lines, home: NSHomeDirectory())
        guard !scrubbed.isEmpty else {
            SoundEffectService.shared.play(.error)
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(scrubbed, forType: .string)
        SoundEffectService.shared.play(.success)
        didCopy = true
        SeleneAnnouncer.shared.announce(L10n.text("Copied"), priority: .medium)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            didCopy = false
        }
    }

    private func revealLogs() {
        let revealed = gp.revealProfileLogsInFinder(profileID: request.profileID, file: activeFile?.url)
        SoundEffectService.shared.play(revealed ? .click : .error)
        if revealed {
            SeleneAnnouncer.shared.announce("Revealed logs in Finder", priority: .medium)
        }
    }

    private func startSearch() {
        focus = .search
        searching = true
        SoundEffectService.shared.play(.click)
        DispatchQueue.main.async { searchFocused = true }
    }

    private func endSearch() {
        searchFocused = false
        searching = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func close() {
        endSearch()
        removeKeyMonitor()
        onClose()
    }

    private func announceCount(debounce: TimeInterval) {
        let lines = filteredLines
        let message = lines.isEmpty
            ? (rawLines.isEmpty ? L10n.text("Nothing yet") : L10n.text("No lines match"))
            : "\(source.title), \(L10n.count("%lld lines", lines.count))"
        SeleneAnnouncer.shared.announce(
            message,
            priority: .low,
            key: "gameport.logViewer.filter",
            debounce: debounce
        )
    }

    // MARK: - Scrolling

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let last = filteredLines.last else { return }
        DispatchQueue.main.async {
            withAnimation(animated && !reduceMotion ? SeleneTheme.quick : nil) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private func resetScroll(_ proxy: ScrollViewProxy) {
        scrollIndex = nil
        scrollTarget = nil
        scrollToEnd(proxy, animated: false)
    }

    private func scroll(by delta: Int) {
        let lines = filteredLines
        guard !lines.isEmpty else { return }
        let current = scrollIndex ?? lines.count - 1
        let next = min(max(current + delta * 8, 0), lines.count - 1)
        if next >= lines.count - 1 {
            scrollIndex = nil
            scrollTarget = nil
        } else {
            scrollIndex = next
            scrollTarget = lines[next].id
            if liveTail {
                liveTail = false
            }
        }
        scrollTick += 1
    }

    // MARK: - Input

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard gp.logViewerRequest?.id == request.id,
                  viewModel.allowsScreenInput,
                  !NativeMenuCommands.shared.isTracking,
                  let window = event.window,
                  !window.isSheet,
                  window.attachedSheet == nil,
                  NSApp.modalWindow == nil else { return event }
            if window.firstResponder is NSText {
                guard [36, 76, 48, 53].contains(event.keyCode) else { return event }
                endSearch()
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            if modifiers == .command, event.keyCode == 3 {
                startSearch()
                return nil
            }
            guard modifiers.isEmpty else { return event }
            let action: GamepadAction
            switch event.keyCode {
            case 126: action = .navigateUp
            case 125: action = .navigateDown
            case 123: action = .navigateLeft
            case 124: action = .navigateRight
            case 12: action = .tabPrevious
            case 14: action = .tabNext
            case 36, 76, 49: action = .confirm
            case 53: action = .cancel
            default: return event
            }
            handleGamepad(action)
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func handleGamepad(_ action: GamepadAction) {
        if searching {
            if action == .confirm || action == .cancel { endSearch() }
            return
        }
        switch action {
        case .navigateLeft: move(by: -1)
        case .navigateRight: move(by: 1)
        case .navigateUp: scroll(by: -1)
        case .navigateDown: scroll(by: 1)
        case .tabPrevious: shiftSource(by: -1)
        case .tabNext: shiftSource(by: 1)
        case .confirm: activate(focus)
        case .cancel: close()
        default: break
        }
    }
}
