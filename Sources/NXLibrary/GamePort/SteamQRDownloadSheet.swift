import AppKit
import CoreImage
import GamePortKit
import NXLibraryCore
import SwiftUI

/// One native in-app Steam download (GamePortKit `SteamQRDownloader`, powered by DepotDownloader).
struct SteamDownloadSession: Identifiable, Equatable {
    enum Origin: Equatable { case spotlight, console }

    enum Phase: Equatable {
        case preparing(String)
        case signIn(SteamQRCode)
        case downloading(percent: Double, detail: String)
        case completed(executable: URL?)
        case failed(String)
    }

    let id = UUID()
    let appID: Int
    let title: String
    let origin: Origin
    /// The game uses VAC: Bridge play is offline / local only.
    let vacNote: Bool
    var phase: Phase
    var account: String?
    var statusLine: String?
    /// Updating a game that is already downloaded (only changed files are fetched).
    var isUpdate = false
    /// After an update: false when the game was already up to date.
    var updateChanged: Bool?

    var isActive: Bool {
        switch phase {
        case .completed, .failed: return false
        default: return true
        }
    }

    var progress: Double? {
        if case .downloading(let pct, _) = phase { return pct }
        if case .completed = phase { return 100 }
        return nil
    }

    mutating func apply(_ event: SteamQRDownloadEvent) {
        switch event {
        case .installingTool(let msg):
            phase = .preparing(msg)
        case .status(let msg):
            switch phase {
            case .signIn, .downloading: statusLine = msg
            default: phase = .preparing(msg)
            }
        case .qrCode(let code):
            phase = .signIn(code)
            statusLine = nil
        case .waitingForMobileApproval:
            statusLine = L10n.text("Waiting for approval in the Steam Mobile App…")
        case .signedIn(let acct):
            account = acct
            statusLine = nil
            phase = .preparing(L10n.format("Signed in as %@ — preparing download…", [acct]))
        case .downloading(let pct, let detail):
            phase = .downloading(percent: pct, detail: detail)
        case .updateChecked(let changed):
            updateChanged = changed
        case .completed(_, let exe):
            phase = .completed(executable: exe)
        }
    }
}

/// The Steam download dialog over Spotlight. It observes GamePort itself so only this layer redraws as the
/// download reports progress, not the whole app shell.
struct SpotlightSteamDownloadOverlay: View {
    let viewModel: AppViewModel
    @ObservedObject var gp = GamePortConsoleModel.shared

    static func isShowing(_ gp: GamePortConsoleModel) -> Bool {
        gp.steamDownloadPresented && gp.steamDownload?.origin == .spotlight
    }

    var body: some View {
        if Self.isShowing(gp) {
            SteamQRDownloadSheet(gamepad: .nxSteamDownloadGamepadAction,
                                 canHandleInput: { viewModel.allowsScreenInput })
                .transition(.opacity)
        }
    }
}

/// Selene glass overlay dialog: Steam Mobile QR sign-in, then a live download progress bar.
struct SteamQRDownloadSheet: View {
    @Environment(\.seleneCanvas) private var canvas
    @ObservedObject var gp = GamePortConsoleModel.shared
    var gamepad: Notification.Name = .nxSteamDownloadGamepadAction
    var canHandleInput: () -> Bool = { true }

    @State private var focus: SeleneConfirmButton = .confirm
    @State private var keyMonitor: Any?

    var body: some View {
        ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissOrHide() }
                .accessibilityHidden(true)

            if let session = gp.steamDownload {
                content(session)
                    .padding(.horizontal, canvas.u(36))
                    .padding(.vertical, canvas.u(32))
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
        }
        .seleneModalContainer(onTabCycle: cycleFocus)
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
        .onExitCommand { cancelOrDismiss() }
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    @ViewBuilder
    private func content(_ session: SteamDownloadSession) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(20)) {
            header(session)

            switch session.phase {
            case .signIn(let code):
                signIn(code, status: session.statusLine)
            case .preparing(let message):
                working(message)
            case .downloading(let pct, let detail):
                downloading(percent: pct, detail: detail, status: session.statusLine)
            case .completed(let exe):
                completed(exe, updateChanged: session.updateChanged)
            case .failed(let message):
                failed(message)
            }

            if session.vacNote {
                Label(L10n.text("This game uses VAC. Without Windows Steam it is for offline and local matches only."),
                      systemImage: "shield.lefthalf.filled")
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.untested)
                    .fixedSize(horizontal: false, vertical: true)
            }

            footer(session)
        }
    }

    private func header(_ session: SteamDownloadSession) -> some View {
        HStack(spacing: canvas.u(14)) {
            Image(systemName: "arrow.down.circle.fill")
                .seleneFont(28, .semibold)
                .foregroundColor(SeleneTheme.ink)
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(session.isUpdate
                     ? L10n.format("Update %@", [session.title])
                     : L10n.format("Download %@", [session.title]))
                    .seleneFont(24, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(session.account.map { L10n.format("Windows version · Steam account %@", [$0]) }
                     ?? L10n.text("Windows version · no Windows Steam needed"))
                    .seleneFont(14, .medium)
                    .foregroundColor(SeleneTheme.ink60)
            }
            Spacer()
        }
    }

    private func signIn(_ code: SteamQRCode, status: String?) -> some View {
        HStack(alignment: .center, spacing: canvas.u(22)) {
            SteamQRCodeView(code: code)
                .frame(width: canvas.u(196), height: canvas.u(196))
                .padding(canvas.u(12))
                .background(Color.white, in: RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: canvas.u(12), y: canvas.u(4))
                .accessibilityLabel(L10n.text("Steam sign-in QR code"))

            VStack(alignment: .leading, spacing: canvas.u(10)) {
                Text(L10n.text("Scan with the Steam Mobile App to sign in once — no password needed"))
                    .seleneFont(17, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.text("In the Steam app, tap the shield (Steam Guard) and choose Scan a QR code. Arcane Portal remembers the sign-in, so later downloads start straight away."))
                    .seleneFont(14)
                    .foregroundColor(SeleneTheme.ink75)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: canvas.u(8)) {
                    ProgressView().controlSize(.small)
                    Text(status ?? L10n.text("Waiting for approval in the Steam Mobile App…"))
                        .seleneFont(14, .medium)
                        .foregroundColor(SeleneTheme.ink82)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func working(_ message: String) -> some View {
        HStack(spacing: canvas.u(12)) {
            ProgressView().controlSize(.small)
            Text(message)
                .seleneFont(16, .medium)
                .foregroundColor(SeleneTheme.ink90)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: canvas.u(64), alignment: .leading)
    }

    private func downloading(percent: Double, detail: String, status: String?) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.1f%%", percent))
                    .seleneFont(32, .bold)
                    .monospacedDigit()
                    .foregroundColor(SeleneTheme.ink)
                Spacer()
                Text(status ?? L10n.text("Downloading"))
                    .seleneFont(14, .medium)
                    .foregroundColor(SeleneTheme.ink60)
                    .lineLimit(1)
            }
            GlassProgressBar(fraction: percent / 100)
                .frame(height: canvas.u(10))
            Text(detail)
                .seleneFont(13, .regular, design: .monospaced)
                .foregroundColor(SeleneTheme.ink75)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func completed(_ exe: URL?, updateChanged: Bool?) -> some View {
        let text: String
        switch updateChanged {
        case false?: text = L10n.text("Already up to date — nothing to download")
        case true?: text = L10n.text("Updated to the latest version — ready to play")
        case nil: text = exe.map { L10n.format("Ready to play — %@", [$0.lastPathComponent]) } ?? L10n.text("Download finished")
        }
        return VStack(alignment: .leading, spacing: canvas.u(10)) {
            GlassProgressBar(fraction: 1).frame(height: canvas.u(10))
            Label(text, systemImage: "checkmark.circle.fill")
                .seleneFont(16, .semibold)
                .foregroundColor(SeleneTheme.success)
        }
    }

    private func failed(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .seleneFont(14, .medium)
            .foregroundColor(SeleneTheme.untested)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func footer(_ session: SteamDownloadSession) -> some View {
        HStack(spacing: canvas.u(14)) {
            if case .signIn(let code) = session.phase, let url = code.url {
                Button(L10n.text("Copy Link")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                    SoundEffectService.shared.play(.click)
                }
                .buttonStyle(.plain)
                .seleneFont(14, .semibold)
                .foregroundColor(SeleneTheme.focus)
            }
            Spacer()
            if session.isActive {
                if case .downloading = session.phase {
                    SelenePillButton(title: "Cancel", minWidth: 140, height: 48, horizontalPadding: 24,
                                     focused: focus == .cancel) {
                        SoundEffectService.shared.play(.back)
                        gp.cancelSteamDownload()
                    }
                    .onHover { if $0 { focus = .cancel } }

                    SelenePillButton(title: "Hide", minWidth: 140, height: 48, horizontalPadding: 24,
                                     focused: focus == .confirm) {
                        SoundEffectService.shared.play(.click)
                        gp.dismissSteamDownload()
                    }
                    .onHover { if $0 { focus = .confirm } }
                } else {
                    SelenePillButton(title: "Cancel", minWidth: 160, height: 48, horizontalPadding: 28,
                                     focused: true) {
                        SoundEffectService.shared.play(.back)
                        gp.cancelSteamDownload()
                    }
                }
            } else if case .failed = session.phase {
                SelenePillButton(title: "Close", minWidth: 140, height: 48, horizontalPadding: 24,
                                 focused: focus == .cancel) {
                    SoundEffectService.shared.play(.back)
                    gp.dismissSteamDownload()
                }
                .onHover { if $0 { focus = .cancel } }

                SelenePillButton(title: "Try Again", minWidth: 160, height: 48, horizontalPadding: 24,
                                 focused: focus == .confirm) {
                    SoundEffectService.shared.play(.click)
                    gp.retrySteamDownload()
                }
                .onHover { if $0 { focus = .confirm } }
            } else {
                SelenePillButton(title: "Done", minWidth: 160, height: 48, horizontalPadding: 28,
                                 focused: true) {
                    SoundEffectService.shared.play(.click)
                    gp.dismissSteamDownload()
                }
            }
        }
        .padding(.top, canvas.u(6))
    }

    private func dismissOrHide() {
        guard let session = gp.steamDownload else { return }
        if !session.isActive {
            SoundEffectService.shared.play(.back)
            gp.dismissSteamDownload()
        } else if case .downloading = session.phase {
            SoundEffectService.shared.play(.back)
            gp.dismissSteamDownload()
        }
    }

    private func cycleFocus(_ reverse: Bool) {
        let next: SeleneConfirmButton = focus == .cancel ? .confirm : .cancel
        if next != focus {
            focus = next
            SoundEffectService.shared.play(.focus)
        }
    }

    private func cancelOrDismiss() {
        guard let session = gp.steamDownload else { return }
        SoundEffectService.shared.play(.back)
        if session.isActive {
            if case .downloading = session.phase {
                gp.dismissSteamDownload()
            } else {
                gp.cancelSteamDownload()
            }
        } else {
            gp.dismissSteamDownload()
        }
    }

    private func handleGamepad(_ action: GamepadAction) {
        guard let session = gp.steamDownload else { return }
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
            SoundEffectService.shared.play(.click)
            if session.isActive {
                if case .downloading = session.phase {
                    if focus == .cancel { gp.cancelSteamDownload() } else { gp.dismissSteamDownload() }
                } else {
                    gp.cancelSteamDownload()
                }
            } else if case .failed = session.phase {
                if focus == .cancel { gp.dismissSteamDownload() } else { gp.retrySteamDownload() }
            } else {
                gp.dismissSteamDownload()
            }
        case .cancel:
            cancelOrDismiss()
        default:
            break
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard canHandleInput(),
                  !NativeMenuCommands.shared.isTracking,
                  let window = event.window, !window.isSheet, window.attachedSheet == nil,
                  NSApp.modalWindow == nil,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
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

/// Crisp QR code: regenerated natively by Core Image from the decoded Steam URL, or drawn
/// module-by-module from DepotDownloader's matrix when the URL could not be decoded.
struct SteamQRCodeView: View {
    let code: SteamQRCode

    var body: some View {
        if let url = code.url, let image = Self.render(url) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
        } else {
            Canvas { ctx, size in
                let n = CGFloat(code.size)
                guard n > 0 else { return }
                let cell = min(size.width, size.height) / n
                var path = Path()
                for (y, row) in code.modules.enumerated() {
                    for (x, dark) in row.enumerated() where dark {
                        path.addRect(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell))
                    }
                }
                ctx.fill(path, with: .color(.black))
            }
            .aspectRatio(1, contentMode: .fit)
        }
    }

    static func render(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        // Drop Core Image's 1-module margin; the white card provides the quiet zone.
        let trimmed = output.cropped(to: output.extent.insetBy(dx: 1, dy: 1))
        let scaled = trimmed.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

struct GlassProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(SeleneTheme.ink15)
                Capsule()
                    .fill(LinearGradient(colors: [SeleneTheme.focus, SeleneTheme.focus.opacity(0.7)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(geo.size.height, geo.size.width * min(max(fraction, 0), 1)))
                    .shadow(color: SeleneTheme.focusGlow, radius: 6)
            }
        }
        .animation(.easeOut(duration: 0.25), value: fraction)
    }
}

/// Compact row shown under Spotlight / in the Console while a hidden download keeps running.
struct SteamDownloadMiniStatus: View {
    @Environment(\.seleneCanvas) private var canvas
    @ObservedObject var gp = GamePortConsoleModel.shared
    let origin: SteamDownloadSession.Origin

    var body: some View {
        if let s = gp.steamDownload, s.origin == origin, !gp.steamDownloadPresented {
            HStack(spacing: canvas.u(10)) {
                Image(systemName: s.isActive ? "arrow.down.circle" : "exclamationmark.triangle.fill")
                    .seleneFont(14)
                    .foregroundColor(s.isActive ? SeleneTheme.ink82 : SeleneTheme.untested)
                Text(s.title).seleneFont(13, .semibold).foregroundColor(SeleneTheme.ink)
                if let pct = s.progress {
                    GlassProgressBar(fraction: pct / 100).frame(width: canvas.u(160), height: canvas.u(6))
                    Text(String(format: "%.0f%%", pct)).seleneFont(12).monospacedDigit().foregroundColor(SeleneTheme.ink75)
                } else if case .failed = s.phase {
                    Text(L10n.text("Failed")).seleneFont(12).foregroundColor(SeleneTheme.untested)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Button(L10n.text("Show")) { gp.steamDownloadPresented = true }
                    .buttonStyle(.plain)
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.focus)
            }
            .padding(.horizontal, canvas.u(12))
            .padding(.vertical, canvas.u(6))
            .background(SeleneTheme.glass, in: Capsule())
        }
    }
}
