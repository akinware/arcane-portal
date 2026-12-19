import SwiftUI
import AppKit
import NXLibraryCore

/// Adds the player's SteamGridDB API key: pasted, checked with SteamGridDB, then kept on this Mac. Shown from
/// Settings → Online services and from Change artwork. Return saves, Esc cancels; on a controller A chooses the focused pill,
/// Left/Right move between them and B cancels. The owner stops its own input while the dialog is open.
struct SteamGridDBKeyDialog: View {
    @ObservedObject var viewModel: AppViewModel
    /// Where the owner's screen posts controller actions.
    let gamepad: Notification.Name
    /// True when a key was saved.
    let onClose: (Bool) -> Void

    @State private var draft = ""
    @State private var message: String?
    @State private var checking = false
    @State private var focus: SeleneConfirmButton = .confirm
    private enum Field: Hashable { case apiKey, getKey }
    private enum TabTarget: Equatable { case apiKey, getKey, cancel, confirm }
    @FocusState private var field: Field?
    @State private var tabTarget: TabTarget = .apiKey
    @Environment(\.seleneCanvas) private var canvas

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture { close(saved: false) }
                .accessibilityHidden(true)
            SeleneConfirmDialog(title: L10n.text("SteamGridDB key"),
                                message: L10n.text("Paste the API key from Preferences → API in your SteamGridDB profile. It stays on this Mac."),
                                confirmTitle: checking ? "Checking…" : L10n.text("Save"),
                                confirmEnabled: !checking && SteamGridDBKey.normalized(draft) != nil,
                                managesModalContainer: false,
                                focus: $focus, onCancel: { close(saved: false) }, onConfirm: save) {
                VStack(alignment: .leading, spacing: canvas.u(12)) {
                    TextField(L10n.text("API key"), text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: max(13, canvas.u(17)), design: .monospaced))
                        .focused($field, equals: .apiKey)
                        .onSubmit(save)
                        .onExitCommand { close(saved: false) }
                        .disabled(checking)
                    HStack(spacing: canvas.u(6)) {
                        Text(message ?? L10n.text("Free with a SteamGridDB account."))
                            .foregroundColor(message == nil ? SeleneTheme.ink60 : SeleneTheme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(L10n.text("Get a key")) { NSWorkspace.shared.open(SteamGridDBArt.keyPage) }
                            .buttonStyle(.plain)
                            .foregroundColor(SeleneTheme.focus)
                            .focused($field, equals: .getKey)
                    }
                    .seleneFont(14)
                }
                .seleneFont(17)
                .foregroundColor(SeleneTheme.ink)
                .padding(canvas.u(16))
                .background(RoundedRectangle(cornerRadius: canvas.u(12)).fill(SeleneTheme.glassLight))
                .padding(.top, canvas.u(24))
                .onAppear {
                    field = .apiKey
                    tabTarget = .apiKey
                }
            }
        }
        .seleneModalContainer(onTabCycle: cycleFocus)
        .onChange(of: field) { _, newField in
            switch newField {
            case .apiKey: tabTarget = .apiKey
            case .getKey: tabTarget = .getKey
            case nil: break
            }
        }
        .onExitCommand { close(saved: false) }
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            switch action {
            case .navigateLeft: focus = .cancel
            case .navigateRight: focus = .confirm
            case .confirm: focus == .cancel ? close(saved: false) : save()
            case .cancel: close(saved: false)
            default: break
            }
        }
    }

    private var tabOrder: [TabTarget] {
        var targets: [TabTarget] = []
        if !checking {
            targets.append(.apiKey)
        }
        targets.append(.getKey)
        targets.append(.cancel)
        if !checking && SteamGridDBKey.normalized(draft) != nil {
            targets.append(.confirm)
        }
        return targets
    }

    private func cycleFocus(_ reverse: Bool) {
        let order = tabOrder
        guard !order.isEmpty else { return }
        let currentIndex = order.firstIndex(of: tabTarget) ?? (reverse ? 0 : order.count - 1)
        let nextIndex = (currentIndex + (reverse ? order.count - 1 : 1)) % order.count
        let next = order[nextIndex]
        tabTarget = next
        switch next {
        case .apiKey:
            field = .apiKey
        case .getKey:
            field = .getKey
        case .cancel:
            field = nil
            focus = .cancel
            SoundEffectService.shared.play(.focus)
        case .confirm:
            field = nil
            focus = .confirm
            SoundEffectService.shared.play(.focus)
        }
    }

    private func close(saved: Bool) {
        guard !checking else { return }
        if !saved { SoundEffectService.shared.play(.focus) }
        onClose(saved)
    }

    private func save() {
        guard !checking, SteamGridDBKey.normalized(draft) != nil else {
            message = SteamGridDBError.invalidKey.localizedDescription
            SoundEffectService.shared.play(.error)
            return
        }
        checking = true
        message = nil
        let text = draft
        Task { @MainActor in
            let problem = await viewModel.saveSteamGridDBKey(text)
            checking = false
            if let problem {
                message = problem
                SoundEffectService.shared.play(.error)
            } else {
                SoundEffectService.shared.play(.click)
                close(saved: true)
            }
        }
    }
}
