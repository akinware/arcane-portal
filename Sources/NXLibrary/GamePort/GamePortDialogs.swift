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
    @Environment(\.seleneReduceMotion) private var reduceMotion
    @Binding var searchText: String
    let phase: AsyncBrowsePhase
    let results: [SteamStore.SearchResult]
    let addError: String?
    let gamepad: Notification.Name
    let onSearch: () -> Void
    let onClearSearch: () -> Void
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
                        enabled: !phase.isLoading && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        SoundEffectService.shared.play(.click)
                        onSearch()
                    }
                }

                if let addError, !addError.isEmpty {
                    HStack(spacing: canvas.u(10)) {
                        MaterialIconView(.info, size: 18)
                            .foregroundColor(SeleneTheme.danger)
                            .accessibilityHidden(true)
                        Text(addError)
                            .seleneFont(14, .medium)
                            .foregroundColor(SeleneTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, canvas.u(14))
                    .padding(.vertical, canvas.u(10))
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .fill(SeleneTheme.danger.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                            .strokeBorder(SeleneTheme.danger.opacity(0.55), lineWidth: max(1, canvas.u(1)))
                    )
                }

                Group {
                    if phase.isLoaded && !results.isEmpty {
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
                                withAnimation(reduceMotion ? nil : SeleneTheme.quick) {
                                    proxy.scrollTo(results[idx].id, anchor: .center)
                                }
                            }
                        }
                    } else {
                        SeleneAsyncStateView(
                            phase: phase,
                            placeholderStyle: .list(rows: 3),
                            idleIcon: .search,
                            idleTitle: L10n.text("Search Steam Store"),
                            idleMessage: L10n.text("Enter a game name, Steam App ID, or Store URL to find any Windows game."),
                            loadingMessage: L10n.text("Searching Steam…"),
                            emptyIcon: .search,
                            emptyTitle: L10n.text("No Steam games found"),
                            emptyMessage: L10n.text("Check the spelling, paste a Steam App ID, or try another search."),
                            errorTitle: L10n.text("Couldn't search Steam Store"),
                            primaryAction: recoveryPrimaryAction,
                            secondaryAction: recoverySecondaryAction
                        )
                        .frame(height: canvas.u(280))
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

    private var recoveryPrimaryAction: SeleneAsyncStateAction? {
        guard phase.isFailed || phase.isEmpty else { return nil }
        return SeleneAsyncStateAction(
            title: "Retry",
            icon: .restartAlt,
            focused: !fieldFocused,
            action: {
                SoundEffectService.shared.play(.click)
                onSearch()
            }
        )
    }

    private var recoverySecondaryAction: SeleneAsyncStateAction? {
        guard phase.isFailed || phase.isEmpty else { return nil }
        return SeleneAsyncStateAction(
            title: "Clear Search",
            icon: .close,
            focused: false,
            action: {
                SoundEffectService.shared.play(.click)
                onClearSearch()
                fieldFocused = true
            }
        )
    }

    private func close() {
        SoundEffectService.shared.play(.back)
        onClose()
    }

    private func handleGamepad(_ action: GamepadAction) {
        switch action {
        case .navigateDown:
            if !results.isEmpty {
                if fieldFocused {
                    fieldFocused = false
                    focusedIndex = 0
                } else {
                    focusedIndex = min(focusedIndex + 1, results.count - 1)
                }
                SoundEffectService.shared.play(.focus)
            } else if fieldFocused && (phase.isFailed || phase.isEmpty) {
                fieldFocused = false
                SoundEffectService.shared.play(.focus)
            }
        case .navigateUp:
            if !fieldFocused {
                if !results.isEmpty && focusedIndex > 0 {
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
            } else if phase.isFailed || phase.isEmpty {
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
