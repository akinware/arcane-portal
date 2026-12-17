import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Selene confirmation overlay for moving GamePort's data folder to another drive or back to the internal SSD.
struct GamePortStorageMoveDialog: View {
    @Environment(\.seleneCanvas) private var canvas
    let pending: PendingStorageMove
    let gamepad: Notification.Name
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @State private var focus: SeleneConfirmButton = .cancel
    @State private var keyMonitor: Any?

    private var isInternal: Bool {
        pending.plan.destination.standardizedFileURL == StoragePreference.anchorDirectory.standardizedFileURL
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            SeleneConfirmDialog(
                title: isInternal ? "Move Games Back to Internal SSD?" : "Move Games to Another Drive?",
                message: pending.plan.summary,
                confirmTitle: "Move",
                cancelTitle: "Cancel",
                focus: $focus,
                onCancel: cancel,
                onConfirm: confirm
            ) {
                VStack(alignment: .leading, spacing: canvas.u(10)) {
                    Text(pending.plan.destination.path)
                        .seleneFont(14, .regular, design: .monospaced)
                        .foregroundColor(SeleneTheme.ink75)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let warning = pending.nonAPFSWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .seleneFont(14, .medium)
                            .foregroundColor(SeleneTheme.untested)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(canvas.u(16))
                .background(
                    RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                        .fill(SeleneTheme.glassLight)
                )
                .padding(.top, canvas.u(20))
            }
        }
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
        .onExitCommand(perform: cancel)
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    private func cancel() {
        SoundEffectService.shared.play(.back)
        onCancel()
    }

    private func confirm() {
        SoundEffectService.shared.play(.click)
        onConfirm()
    }

    private func handleGamepad(_ action: GamepadAction) {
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
            if focus == .confirm { confirm() } else { cancel() }
        case .cancel:
            cancel()
        default:
            break
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            switch event.keyCode {
            case 123: handleGamepad(.navigateLeft)
            case 124: handleGamepad(.navigateRight)
            case 36, 76, 49: handleGamepad(.confirm)
            case 53: handleGamepad(.cancel)
            default: return event
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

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
