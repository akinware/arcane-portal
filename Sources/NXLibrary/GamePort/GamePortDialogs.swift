import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Selene overlay dialog for Epic Games or GOG OAuth authorization code entry.
/// Supports keyboard paste (Cmd+V), Return to connect, Esc to cancel, and gamepad pill navigation/dismissal.
struct GamePortStoreAuthDialog: View {
    @Environment(\.seleneCanvas) private var canvas
    let kind: StorefrontKind
    let gamepad: Notification.Name
    let onCancel: () -> Void
    let onConnect: (String) -> Void

    @State private var authCode = ""
    @State private var focus: SeleneConfirmButton = .confirm
    @FocusState private var fieldFocused: Bool

    private var trimmedCode: String {
        authCode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            SeleneConfirmDialog(
                title: kind == .epic ? "Sign In to Epic Games" : "Sign In to GOG",
                message: kind == .epic
                    ? L10n.text("Sign in on the Epic page that opened in your browser, copy the authorizationCode value, and paste it below.")
                    : L10n.text("Sign in on the GOG page that opened in your browser, copy the code= value from the final URL, and paste it below."),
                confirmTitle: "Connect",
                cancelTitle: "Cancel",
                confirmEnabled: !trimmedCode.isEmpty,
                focus: $focus,
                onCancel: cancel,
                onConfirm: connect
            ) {
                VStack(alignment: .leading, spacing: canvas.u(10)) {
                    TextField(L10n.text("Authorization code"), text: $authCode)
                        .textFieldStyle(.plain)
                        .seleneFont(17, .regular, design: .monospaced)
                        .foregroundColor(SeleneTheme.ink)
                        .focused($fieldFocused)
                        .onSubmit(connect)
                        .onExitCommand(perform: cancel)
                }
                .padding(canvas.u(16))
                .background(
                    RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                        .fill(SeleneTheme.glassLight)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                        .strokeBorder(fieldFocused ? SeleneTheme.focus.opacity(0.6) : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                )
                .padding(.top, canvas.u(24))
                .onAppear { fieldFocused = true }
            }
        }
        .onExitCommand(perform: cancel)
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            switch action {
            case .navigateLeft:
                if focus != .cancel {
                    focus = .cancel
                    SoundEffectService.shared.play(.focus)
                }
            case .navigateRight:
                if focus != .confirm {
                    focus = .confirm
                    SoundEffectService.shared.play(.focus)
                }
            case .confirm:
                if focus == .cancel { cancel() } else { connect() }
            case .cancel:
                cancel()
            default:
                break
            }
        }
    }

    private func cancel() {
        SoundEffectService.shared.play(.back)
        onCancel()
    }

    private func connect() {
        let code = trimmedCode
        guard !code.isEmpty else {
            SoundEffectService.shared.play(.error)
            return
        }
        SoundEffectService.shared.play(.click)
        onConnect(code)
    }
}

/// Selene glass overlay for adding any Windows Steam game by search query, App ID, or Store URL.
struct WindowsAddSteamOverlay: View {
    @Environment(\.seleneCanvas) private var canvas
    @Binding var searchText: String
    let isSearching: Bool
    let results: [SteamStore.SearchResult]
    let gamepad: Notification.Name
    let onSearch: () -> Void
    let onAdd: (SteamStore.SearchResult) -> Void
    let onClose: () -> Void

    @State private var focusedIndex = 0
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: close)

            VStack(alignment: .leading, spacing: canvas.u(18)) {
                Text(L10n.text("Add Any Steam Windows Game"))
                    .seleneFont(26, .semibold)
                    .foregroundColor(SeleneTheme.ink)

                HStack(spacing: canvas.u(12)) {
                    TextField(L10n.text("Search Steam Store or paste App ID / URL…"), text: $searchText)
                        .textFieldStyle(.plain)
                        .seleneFont(16)
                        .foregroundColor(SeleneTheme.ink)
                        .focused($fieldFocused)
                        .onSubmit(onSearch)
                        .onExitCommand(perform: close)
                        .padding(.horizontal, canvas.u(14))
                        .padding(.vertical, canvas.u(11))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .strokeBorder(fieldFocused ? SeleneTheme.focus.opacity(0.6) : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                        )

                    SelenePillButton(
                        title: "Search",
                        minWidth: 120,
                        height: 44,
                        horizontalPadding: 20,
                        focused: false,
                        enabled: !isSearching && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        SoundEffectService.shared.play(.click)
                        onSearch()
                    }
                }

                if isSearching {
                    HStack(spacing: canvas.u(10)) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Searching Steam…"))
                            .seleneFont(14, .medium)
                            .foregroundColor(SeleneTheme.ink75)
                    }
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: canvas.u(8)) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                resultRow(item, focused: !fieldFocused && focusedIndex == index)
                                    .id(item.id)
                            }
                        }
                    }
                    .frame(height: canvas.u(280))
                    .onChange(of: focusedIndex) { _, idx in
                        guard results.indices.contains(idx) else { return }
                        withAnimation(SeleneTheme.quick) {
                            proxy.scrollTo(results[idx].id, anchor: .center)
                        }
                    }
                }

                HStack {
                    Spacer()
                    SelenePillButton(title: "Close", minWidth: 140, height: 46, horizontalPadding: 24, focused: false) {
                        close()
                    }
                }
            }
            .padding(.horizontal, canvas.u(36))
            .padding(.vertical, canvas.u(30))
            .frame(width: canvas.u(680))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous)
                    .fill(SeleneTheme.glassCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous)
                    .strokeBorder(SeleneTheme.ink.opacity(0.16), lineWidth: max(1, canvas.u(1)))
            )
            .clipShape(RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: canvas.u(30))
            .environment(\.seleneMinimumFont, 12)
        }
        .onAppear {
            focusedIndex = 0
            fieldFocused = true
        }
        .onChange(of: results.count) { _, count in
            if count > 0 {
                focusedIndex = min(focusedIndex, count - 1)
            } else {
                focusedIndex = 0
            }
        }
        .onExitCommand(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    private func resultRow(_ item: SteamStore.SearchResult, focused: Bool) -> some View {
        HStack(spacing: canvas.u(12)) {
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(item.name)
                    .seleneFont(16, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                Text(L10n.format("Steam App ID: %lld", [Int64(item.id)]))
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.ink60)
            }
            Spacer()
            SelenePillButton(title: "Add", minWidth: 96, height: 38, horizontalPadding: 18, focused: focused) {
                SoundEffectService.shared.play(.click)
                onAdd(item)
            }
        }
        .padding(.horizontal, canvas.u(14))
        .padding(.vertical, canvas.u(10))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .fill(focused ? SeleneTheme.glass : SeleneTheme.glassLight)
        )
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .strokeBorder(focused ? SeleneTheme.focus : SeleneTheme.ink15, lineWidth: max(1, canvas.u(focused ? 1.5 : 1)))
        )
    }

    private func close() {
        SoundEffectService.shared.play(.back)
        onClose()
    }

    private func handleGamepad(_ action: GamepadAction) {
        switch action {
        case .navigateDown:
            guard !results.isEmpty else { return }
            if fieldFocused {
                fieldFocused = false
                focusedIndex = 0
            } else {
                focusedIndex = min(focusedIndex + 1, results.count - 1)
            }
            SoundEffectService.shared.play(.focus)
        case .navigateUp:
            guard !results.isEmpty else { return }
            if !fieldFocused {
                if focusedIndex > 0 {
                    focusedIndex -= 1
                } else {
                    fieldFocused = true
                }
                SoundEffectService.shared.play(.focus)
            }
        case .confirm:
            if fieldFocused {
                SoundEffectService.shared.play(.click)
                onSearch()
            } else if results.indices.contains(focusedIndex) {
                SoundEffectService.shared.play(.click)
                onAdd(results[focusedIndex])
            }
        case .cancel:
            close()
        default:
            break
        }
    }
}

/// Selene overlay dialog for running `winetricks` verbs inside a profile's Wine prefix,
/// with common runtime presets and an APFS snapshot safety toggle enabled by default.
struct WinetricksDialog: View {
    @Environment(\.seleneCanvas) private var canvas
    let profileTitle: String
    let gamepad: Notification.Name
    let onCancel: () -> Void
    let onRun: (String, Bool) -> Void

    @State private var verbInput = ""
    @State private var takeSnapshotFirst = true
    @State private var focus: SeleneConfirmButton = .confirm
    @FocusState private var fieldFocused: Bool

    private var trimmedVerbs: String {
        verbInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedVerbs: Set<String> {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        return Set(
            verbInput
                .components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            SeleneConfirmDialog(
                title: "Winetricks",
                message: "Enter one or more Winetricks verbs to install into \(profileTitle)'s Wine prefix (separated by spaces).",
                confirmTitle: "Run",
                cancelTitle: "Cancel",
                confirmEnabled: !trimmedVerbs.isEmpty,
                focus: $focus,
                onCancel: cancel,
                onConfirm: run
            ) {
                VStack(alignment: .leading, spacing: canvas.u(14)) {
                    TextField("e.g. vcrun2022 d3dcompiler_47", text: $verbInput)
                        .textFieldStyle(.plain)
                        .seleneFont(17, .regular, design: .monospaced)
                        .foregroundColor(SeleneTheme.ink)
                        .focused($fieldFocused)
                        .onSubmit(run)
                        .onExitCommand(perform: cancel)
                        .padding(canvas.u(14))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .strokeBorder(fieldFocused ? SeleneTheme.focus.opacity(0.6) : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                        )

                    VStack(alignment: .leading, spacing: canvas.u(8)) {
                        Text("Common runtimes")
                            .seleneFont(13, .semibold)
                            .foregroundColor(SeleneTheme.ink60)
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: canvas.u(8)),
                                GridItem(.flexible(), spacing: canvas.u(8)),
                                GridItem(.flexible(), spacing: canvas.u(8)),
                            ],
                            spacing: canvas.u(8)
                        ) {
                            ForEach(WinetricksVerbParser.recommendedVerbs, id: \.self) { verb in
                                let active = selectedVerbs.contains(verb.lowercased())
                                Button {
                                    SoundEffectService.shared.play(.focus)
                                    verbInput = WinetricksVerbParser.toggling(verb, in: verbInput)
                                } label: {
                                    Text(verb)
                                        .seleneFont(14, .medium, design: .monospaced)
                                        .foregroundColor(active ? SeleneTheme.ink : SeleneTheme.ink75)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, canvas.u(7))
                                        .background(
                                            RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous)
                                                .fill(active ? SeleneTheme.focus.opacity(0.28) : SeleneTheme.glassLight)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous)
                                                .strokeBorder(active ? SeleneTheme.focus : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(verb)
                                .accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }
                    }

                    Toggle(isOn: $takeSnapshotFirst) {
                        VStack(alignment: .leading, spacing: canvas.u(2)) {
                            Text("Take an APFS snapshot first (recommended)")
                                .seleneFont(15, .medium)
                                .foregroundColor(SeleneTheme.ink)
                            Text("Lets you roll back this game's prefix if a runtime causes issues.")
                                .seleneFont(13)
                                .foregroundColor(SeleneTheme.ink60)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.top, canvas.u(4))
                }
                .padding(.top, canvas.u(20))
                .onAppear { fieldFocused = true }
            }
        }
        .onExitCommand(perform: cancel)
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            switch action {
            case .navigateLeft:
                if focus != .cancel {
                    focus = .cancel
                    SoundEffectService.shared.play(.focus)
                }
            case .navigateRight:
                if focus != .confirm {
                    focus = .confirm
                    SoundEffectService.shared.play(.focus)
                }
            case .confirm:
                if focus == .cancel { cancel() } else { run() }
            case .cancel:
                cancel()
            default:
                break
            }
        }
    }

    private func cancel() {
        SoundEffectService.shared.play(.back)
        onCancel()
    }

    private func run() {
        let verbs = trimmedVerbs
        guard !verbs.isEmpty else {
            SoundEffectService.shared.play(.error)
            return
        }
        SoundEffectService.shared.play(.click)
        onRun(verbs, takeSnapshotFirst)
    }
}
