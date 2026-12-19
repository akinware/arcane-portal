import AppKit
import CoreImage
import GamePortKit
import NXLibraryCore
import SwiftUI

/// The unified download manager overlay over Spotlight. It observes `DownloadQueueManager` directly
/// so only this layer redraws as downloads report progress, not the whole app shell.
struct SpotlightSteamDownloadOverlay: View {
    let viewModel: AppViewModel
    @ObservedObject var queue = GamePortConsoleModel.shared.downloadQueue

    static func isShowing(_ gp: GamePortConsoleModel) -> Bool {
        gp.downloadQueue.isPresented && gp.downloadQueue.presentedOrigin == .spotlight
    }

    var body: some View {
        if queue.isPresented && queue.presentedOrigin == .spotlight {
            SteamQRDownloadSheet(gamepad: .nxSteamDownloadGamepadAction,
                                 canHandleInput: { viewModel.allowsScreenInput })
                .transition(.opacity)
        }
    }
}

/// Selene glass overlay dialog: unified download manager for Steam (including Mobile QR sign-in),
/// Epic Games, and GOG with FIFO queue, pause/resume, cancel/retry, live transfer speed, ETA,
/// and pre-install disk space warnings.
struct SteamQRDownloadSheet: View {
    @Environment(\.seleneCanvas) private var canvas
    @ObservedObject var queue = GamePortConsoleModel.shared.downloadQueue
    var gamepad: Notification.Name = .nxSteamDownloadGamepadAction
    var canHandleInput: () -> Bool = { true }

    private struct FooterAction: Identifiable {
        let id: String
        let title: String
        let sound: SoundCue
        let perform: () -> Void
    }

    @State private var selectedEntryID: UUID?
    @State private var focusedButtonIndex = 0
    @State private var keyMonitor: Any?

    private var selectedEntry: DownloadQueueEntry? {
        if let id = selectedEntryID, let match = queue.entries.first(where: { $0.id == id }) {
            return match
        }
        return queue.primaryEntry
    }

    private var footerActions: [FooterAction] {
        if let prompt = queue.diskSpacePrompt {
            var actions = [
                FooterAction(id: "disk-cancel", title: "Cancel", sound: .back) {
                    queue.cancelDiskSpacePrompt()
                },
            ]
            let confirmTitle = prompt.check.severity.isInsufficient
                ? "Download Anyway"
                : "Continue"
            actions.append(FooterAction(id: "disk-confirm", title: confirmTitle, sound: .select) {
                queue.confirmDiskSpacePrompt()
            })
            return actions
        }

        guard let entry = selectedEntry else {
            return [
                FooterAction(id: "close", title: "Close", sound: .back) {
                    queue.hide()
                },
            ]
        }

        var actions: [FooterAction] = []
        switch entry.status {
        case .downloading, .preparing:
            actions.append(FooterAction(id: "pause", title: "Pause", sound: .select) {
                queue.pause(id: entry.id)
            })
            actions.append(FooterAction(id: "cancel", title: "Cancel", sound: .back) {
                queue.cancel(id: entry.id)
            })
            actions.append(FooterAction(id: "hide", title: "Hide", sound: .select) {
                queue.hide()
            })
        case .awaitingSignIn:
            actions.append(FooterAction(id: "cancel", title: "Cancel", sound: .back) {
                queue.cancel(id: entry.id)
            })
            actions.append(FooterAction(id: "hide", title: "Hide", sound: .select) {
                queue.hide()
            })
        case .stopping:
            actions.append(FooterAction(id: "hide", title: "Hide", sound: .select) {
                queue.hide()
            })
        case .paused:
            actions.append(FooterAction(id: "resume", title: "Resume", sound: .select) {
                queue.resume(id: entry.id)
            })
            actions.append(FooterAction(id: "remove", title: "Remove", sound: .back) {
                queue.remove(id: entry.id)
            })
            actions.append(FooterAction(id: "hide", title: "Hide", sound: .select) {
                queue.hide()
            })
        case .queued:
            actions.append(FooterAction(id: "pause", title: "Pause", sound: .select) {
                queue.pause(id: entry.id)
            })
            actions.append(FooterAction(id: "remove", title: "Remove", sound: .back) {
                queue.remove(id: entry.id)
            })
            actions.append(FooterAction(id: "hide", title: "Hide", sound: .select) {
                queue.hide()
            })
        case .failed, .cancelled:
            actions.append(FooterAction(id: "retry", title: "Try Again", sound: .select) {
                queue.retry(id: entry.id)
            })
            actions.append(FooterAction(id: "remove", title: "Remove", sound: .back) {
                queue.remove(id: entry.id)
            })
            actions.append(FooterAction(id: "hide", title: "Close", sound: .back) {
                queue.hide()
            })
        case .completed:
            actions.append(FooterAction(id: "remove", title: "Remove", sound: .back) {
                queue.remove(id: entry.id)
            })
            actions.append(FooterAction(id: "done", title: "Done", sound: .select) {
                queue.hide()
            })
        }
        return actions
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { hideOverlay() }

            VStack(alignment: .leading, spacing: canvas.u(18)) {
                if let prompt = queue.diskSpacePrompt {
                    diskSpacePromptView(prompt)
                } else if let entry = selectedEntry {
                    header(entry)
                    detailSection(entry)
                    if entry.vacNote {
                        Label(L10n.text("This game uses VAC. Without Windows Steam it is for offline and local matches only."),
                              systemImage: "shield.lefthalf.filled")
                            .seleneFont(13)
                            .foregroundColor(SeleneTheme.untested)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if queue.entries.count > 1 {
                        queueListSection(selectedID: entry.id)
                    }
                } else {
                    emptyQueueView
                }

                footerBar
            }
            .padding(.horizontal, canvas.u(36))
            .padding(.vertical, canvas.u(30))
            .frame(width: canvas.u(740))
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
            syncSelection()
            installKeyMonitor()
        }
        .onDisappear(perform: removeKeyMonitor)
        .onChange(of: queue.entries.map(\.id)) { _, _ in
            syncSelection()
        }
        .onChange(of: footerActions.count) { _, count in
            if focusedButtonIndex >= count {
                focusedButtonIndex = max(0, count - 1)
            }
        }
        .onExitCommand { hideOverlay() }
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    // MARK: - Sections

    private func diskSpacePromptView(_ prompt: PendingDiskSpaceDownload) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(16)) {
            HStack(spacing: canvas.u(14)) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .seleneFont(28, .semibold)
                    .foregroundColor(SeleneTheme.untested)
                VStack(alignment: .leading, spacing: canvas.u(2)) {
                    Text(prompt.check.severity.isInsufficient
                         ? L10n.text("Not Enough Disk Space")
                         : L10n.text("Low Disk Space"))
                        .seleneFont(24, .semibold)
                        .foregroundColor(SeleneTheme.ink)
                    Text("\(prompt.entry.title) · \(prompt.entry.storefront.displayName)")
                        .seleneFont(14, .medium)
                        .foregroundColor(SeleneTheme.ink60)
                }
                Spacer()
            }

            if let message = prompt.check.severity.message {
                Text(message)
                    .seleneFont(15, .medium)
                    .foregroundColor(SeleneTheme.ink82)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func header(_ entry: DownloadQueueEntry) -> some View {
        HStack(spacing: canvas.u(14)) {
            Image(systemName: entry.storefront.symbolName)
                .seleneFont(28, .semibold)
                .foregroundColor(SeleneTheme.ink)
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(entry.isUpdate
                     ? L10n.format("Update %@", [entry.title])
                     : L10n.format("Download %@", [entry.title]))
                    .seleneFont(24, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                Text(subtitle(for: entry))
                    .seleneFont(14, .medium)
                    .foregroundColor(SeleneTheme.ink60)
                    .lineLimit(1)
            }
            Spacer()
            if queue.entries.count > 1 {
                Text(L10n.format("%lld in queue", [Int64(queue.entries.count)]))
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.ink75)
                    .padding(.horizontal, canvas.u(10))
                    .padding(.vertical, canvas.u(4))
                    .background(SeleneTheme.ink15, in: Capsule())
            }
        }
    }

    private func subtitle(for entry: DownloadQueueEntry) -> String {
        switch entry.storefront {
        case .steam:
            return entry.account.map { L10n.format("Windows version · Steam account %@", [$0]) }
                ?? L10n.text("Windows version · no Windows Steam needed")
        case .epic:
            return L10n.text("Windows version · Epic Games")
        case .gog:
            return L10n.text("Windows version · GOG (DRM-free)")
        }
    }

    @ViewBuilder
    private func detailSection(_ entry: DownloadQueueEntry) -> some View {
        switch entry.status {
        case .awaitingSignIn:
            if let code = queue.activeQRCode, queue.activeEntry?.id == entry.id {
                signIn(code, status: entry.telemetry.statusLine)
            } else {
                working(entry.telemetry.statusLine ?? L10n.text("Waiting for approval in the Steam Mobile App…"))
            }
        case .preparing:
            working(entry.telemetry.statusLine ?? L10n.text("Preparing download…"))
        case .stopping:
            working(entry.telemetry.statusLine ?? L10n.text("Stopping…"))
        case .downloading, .paused:
            downloadingView(entry)
        case .queued:
            working(L10n.text("Queued — waiting for the active download to finish…"))
        case .completed:
            completed(entry.executablePath.map { URL(fileURLWithPath: $0) }, updateChanged: entry.updateChanged)
        case .failed:
            failed(entry.errorMessage ?? L10n.text("Download failed"))
        case .cancelled:
            working(L10n.text("Download cancelled"))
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

    private func downloadingView(_ entry: DownloadQueueEntry) -> some View {
        let percent = entry.telemetry.percent ?? 0
        let isPaused = entry.status == .paused
        return VStack(alignment: .leading, spacing: canvas.u(10)) {
            HStack(alignment: .firstTextBaseline, spacing: canvas.u(12)) {
                Text(String(format: "%.1f%%", percent))
                    .seleneFont(32, .bold)
                    .monospacedDigit()
                    .foregroundColor(SeleneTheme.ink)

                if let bytes = entry.telemetry.formattedBytesProgress {
                    Text(bytes)
                        .seleneFont(14, .medium)
                        .monospacedDigit()
                        .foregroundColor(SeleneTheme.ink75)
                }

                Spacer()

                HStack(spacing: canvas.u(12)) {
                    if !isPaused, let speed = entry.telemetry.formattedSpeed {
                        Text(speed)
                            .seleneFont(14, .semibold)
                            .monospacedDigit()
                            .foregroundColor(SeleneTheme.ink90)
                    }
                    if !isPaused, let eta = entry.telemetry.formattedETA {
                        Text(L10n.format("ETA %@", [eta]))
                            .seleneFont(14, .medium)
                            .monospacedDigit()
                            .foregroundColor(SeleneTheme.ink75)
                    }
                    Text(isPaused ? L10n.text("Paused") : (entry.telemetry.statusLine ?? L10n.text("Downloading")))
                        .seleneFont(14, .medium)
                        .foregroundColor(isPaused ? SeleneTheme.untested : SeleneTheme.ink60)
                        .lineLimit(1)
                }
            }

            GlassProgressBar(fraction: percent / 100)
                .frame(height: canvas.u(10))
                .opacity(isPaused ? 0.55 : 1)

            if let detail = entry.telemetry.detail, !detail.isEmpty {
                Text(detail)
                    .seleneFont(13, .regular, design: .monospaced)
                    .foregroundColor(SeleneTheme.ink75)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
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

    private var emptyQueueView: some View {
        HStack(spacing: canvas.u(12)) {
            Image(systemName: "checkmark.circle")
                .seleneFont(22)
                .foregroundColor(SeleneTheme.ink60)
            Text(L10n.text("No downloads in queue"))
                .seleneFont(16, .medium)
                .foregroundColor(SeleneTheme.ink75)
        }
        .frame(maxWidth: .infinity, minHeight: canvas.u(64), alignment: .leading)
    }

    private func queueListSection(selectedID: UUID) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(8)) {
            HStack {
                Text(L10n.text("Download Queue"))
                    .seleneFont(13, .semibold)
                    .foregroundColor(SeleneTheme.ink60)
                Spacer()
                if !queue.completedEntries.isEmpty || !queue.failedEntries.isEmpty {
                    Button(L10n.text("Clear Finished")) {
                        SoundEffectService.shared.play(.click)
                        queue.clearFinished()
                    }
                    .buttonStyle(.plain)
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.focus)
                }
            }

            ScrollView {
                VStack(spacing: canvas.u(6)) {
                    ForEach(queue.entries) { item in
                        queueRow(item, isSelected: item.id == selectedID)
                    }
                }
            }
            .frame(maxHeight: canvas.u(170))
        }
    }

    private func queueRow(_ item: DownloadQueueEntry, isSelected: Bool) -> some View {
        HStack(spacing: canvas.u(10)) {
            Image(systemName: item.storefront.symbolName)
                .seleneFont(14)
                .foregroundColor(isSelected ? SeleneTheme.ink : SeleneTheme.ink60)

            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(item.title)
                    .seleneFont(14, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                Text(rowSubtitle(item))
                    .seleneFont(12)
                    .foregroundColor(item.status == .failed ? SeleneTheme.untested : SeleneTheme.ink60)
                    .lineLimit(1)
            }

            Spacer()

            if let pct = item.telemetry.percent, item.status == .downloading || item.status == .paused {
                Text(String(format: "%.0f%%", pct))
                    .seleneFont(12, .semibold)
                    .monospacedDigit()
                    .foregroundColor(SeleneTheme.ink75)
            }

            rowQuickAction(item)
        }
        .padding(.horizontal, canvas.u(12))
        .padding(.vertical, canvas.u(8))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(10), style: .continuous)
                .fill(isSelected ? SeleneTheme.ink15 : SeleneTheme.ink.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(10), style: .continuous)
                .strokeBorder(isSelected ? SeleneTheme.focus : Color.clear, lineWidth: max(1, canvas.u(1.5)))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedEntryID = item.id
            focusedButtonIndex = 0
            SoundEffectService.shared.play(.focus)
        }
    }

    private func rowSubtitle(_ item: DownloadQueueEntry) -> String {
        var parts = [item.storefront.displayName]
        switch item.status {
        case .queued: parts.append(L10n.text("Queued"))
        case .preparing: parts.append(L10n.text("Preparing"))
        case .awaitingSignIn: parts.append(L10n.text("Sign-in required"))
        case .downloading:
            if let speed = item.telemetry.formattedSpeed { parts.append(speed) }
            if let eta = item.telemetry.formattedETA { parts.append(L10n.format("ETA %@", [eta])) }
            if parts.count == 1 { parts.append(L10n.text("Downloading")) }
        case .stopping: parts.append(L10n.text("Stopping"))
        case .paused: parts.append(L10n.text("Paused"))
        case .completed: parts.append(L10n.text("Completed"))
        case .failed: parts.append(L10n.text("Failed"))
        case .cancelled: parts.append(L10n.text("Cancelled"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func rowQuickAction(_ item: DownloadQueueEntry) -> some View {
        switch item.status {
        case .downloading, .preparing:
            Button(L10n.text("Pause")) {
                SoundEffectService.shared.play(.click)
                queue.pause(id: item.id)
            }
            .buttonStyle(.plain)
            .seleneFont(12, .semibold)
            .foregroundColor(SeleneTheme.focus)
        case .paused:
            Button(L10n.text("Resume")) {
                SoundEffectService.shared.play(.click)
                queue.resume(id: item.id)
            }
            .buttonStyle(.plain)
            .seleneFont(12, .semibold)
            .foregroundColor(SeleneTheme.focus)
        case .stopping:
            ProgressView().controlSize(.mini)
        case .failed, .cancelled:
            Button(L10n.text("Try Again")) {
                SoundEffectService.shared.play(.click)
                queue.retry(id: item.id)
            }
            .buttonStyle(.plain)
            .seleneFont(12, .semibold)
            .foregroundColor(SeleneTheme.focus)
        case .queued, .awaitingSignIn, .completed:
            Button(L10n.text("Remove")) {
                SoundEffectService.shared.play(.back)
                queue.remove(id: item.id)
            }
            .buttonStyle(.plain)
            .seleneFont(12, .semibold)
            .foregroundColor(SeleneTheme.ink75)
        }
    }

    private var footerBar: some View {
        let actions = footerActions
        return HStack(spacing: canvas.u(12)) {
            if queue.diskSpacePrompt == nil,
               let entry = selectedEntry,
               entry.status == .awaitingSignIn,
               queue.activeEntry?.id == entry.id,
               let url = queue.activeQRCode?.url {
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
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                SelenePillButton(
                    title: action.title,
                    minWidth: 126,
                    height: 46,
                    horizontalPadding: 20,
                    focused: index == clampedButtonIndex(actions.count)
                ) {
                    SoundEffectService.shared.play(action.sound)
                    action.perform()
                }
                .onHover { hovering in
                    if hovering { focusedButtonIndex = index }
                }
            }
        }
        .padding(.top, canvas.u(4))
    }

    // MARK: - Navigation & Input

    private func clampedButtonIndex(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(focusedButtonIndex, 0), count - 1)
    }

    private func syncSelection() {
        if let id = selectedEntryID, queue.entries.contains(where: { $0.id == id }) {
            return
        }
        selectedEntryID = queue.primaryEntry?.id
        let count = footerActions.count
        focusedButtonIndex = max(0, count - 1)
    }

    private func hideOverlay() {
        SoundEffectService.shared.play(.back)
        if queue.diskSpacePrompt != nil {
            queue.cancelDiskSpacePrompt()
        } else {
            queue.hide()
        }
    }

    private func moveSelection(delta: Int) {
        guard queue.diskSpacePrompt == nil, queue.entries.count > 1 else { return }
        let currentIndex = selectedEntry.flatMap { sel in queue.entries.firstIndex(where: { $0.id == sel.id }) } ?? 0
        let nextIndex = min(max(currentIndex + delta, 0), queue.entries.count - 1)
        guard nextIndex != currentIndex else { return }
        selectedEntryID = queue.entries[nextIndex].id
        focusedButtonIndex = 0
        SoundEffectService.shared.play(.focus)
    }

    private func handleGamepad(_ action: GamepadAction) {
        let actions = footerActions
        switch action {
        case .navigateUp:
            moveSelection(delta: -1)
        case .navigateDown:
            moveSelection(delta: 1)
        case .navigateLeft:
            let next = max(0, clampedButtonIndex(actions.count) - 1)
            if next != focusedButtonIndex {
                focusedButtonIndex = next
                SoundEffectService.shared.play(.focus)
            }
        case .navigateRight:
            let next = min(max(0, actions.count - 1), clampedButtonIndex(actions.count) + 1)
            if next != focusedButtonIndex {
                focusedButtonIndex = next
                SoundEffectService.shared.play(.focus)
            }
        case .confirm:
            guard !actions.isEmpty else { return }
            let target = actions[clampedButtonIndex(actions.count)]
            SoundEffectService.shared.play(target.sound)
            target.perform()
        case .cancel:
            hideOverlay()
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
            case 126: handleGamepad(.navigateUp)
            case 125: handleGamepad(.navigateDown)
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

/// Compact unified download status bar shown under Spotlight and in the Windows Games Console
/// while downloads are running, queued, paused, or failed in the background.
struct SteamDownloadMiniStatus: View {
    @Environment(\.seleneCanvas) private var canvas
    @ObservedObject var queue = GamePortConsoleModel.shared.downloadQueue
    let origin: DownloadOrigin

    var body: some View {
        if !queue.isPresented, queue.hasVisibleActivity, let entry = queue.primaryEntry {
            let extraPending = max(0, queue.queuedEntries.count + queue.pausedEntries.count - (entry.status.isActive ? 0 : 1))
            HStack(spacing: canvas.u(10)) {
                Image(systemName: entry.status == .failed ? "exclamationmark.triangle.fill" : entry.storefront.symbolName)
                    .seleneFont(14)
                    .foregroundColor(entry.status == .failed ? SeleneTheme.untested : SeleneTheme.ink82)

                Text(entry.title)
                    .seleneFont(13, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)

                if let fraction = entry.progressFraction, entry.status == .downloading || entry.status == .paused {
                    GlassProgressBar(fraction: fraction)
                        .frame(width: canvas.u(130), height: canvas.u(6))
                        .opacity(entry.status == .paused ? 0.55 : 1)
                    Text(String(format: "%.0f%%", fraction * 100))
                        .seleneFont(12)
                        .monospacedDigit()
                        .foregroundColor(SeleneTheme.ink75)
                    if entry.status == .downloading, let speed = entry.telemetry.formattedSpeed {
                        Text(speed)
                            .seleneFont(12)
                            .monospacedDigit()
                            .foregroundColor(SeleneTheme.ink75)
                    }
                    if entry.status == .downloading, let eta = entry.telemetry.formattedETA {
                        Text(L10n.format("ETA %@", [eta]))
                            .seleneFont(12)
                            .monospacedDigit()
                            .foregroundColor(SeleneTheme.ink60)
                    }
                } else if entry.status == .stopping {
                    ProgressView().controlSize(.mini)
                    Text(L10n.text("Stopping"))
                        .seleneFont(12, .medium)
                        .foregroundColor(SeleneTheme.ink75)
                } else if entry.status == .paused {
                    Text(L10n.text("Paused"))
                        .seleneFont(12, .medium)
                        .foregroundColor(SeleneTheme.untested)
                } else if entry.status == .failed {
                    Text(L10n.text("Failed"))
                        .seleneFont(12, .medium)
                        .foregroundColor(SeleneTheme.untested)
                } else if entry.status == .queued {
                    Text(L10n.text("Queued"))
                        .seleneFont(12, .medium)
                        .foregroundColor(SeleneTheme.ink75)
                } else {
                    ProgressView().controlSize(.mini)
                }

                if extraPending > 0 {
                    Text("+\(extraPending)")
                        .seleneFont(11, .semibold)
                        .foregroundColor(SeleneTheme.ink75)
                        .padding(.horizontal, canvas.u(6))
                        .padding(.vertical, canvas.u(2))
                        .background(SeleneTheme.ink15, in: Capsule())
                }

                if entry.status == .downloading || entry.status == .preparing {
                    Button(L10n.text("Pause")) {
                        SoundEffectService.shared.play(.click)
                        queue.pause(id: entry.id)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.ink82)
                } else if entry.status == .paused {
                    Button(L10n.text("Resume")) {
                        SoundEffectService.shared.play(.click)
                        queue.resume(id: entry.id)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.focus)
                } else if entry.status == .failed {
                    Button(L10n.text("Try Again")) {
                        SoundEffectService.shared.play(.click)
                        queue.retry(id: entry.id)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.focus)
                }

                if entry.status != .stopping {
                    Button(L10n.text("Cancel")) {
                        SoundEffectService.shared.play(.back)
                        queue.cancel(id: entry.id)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(12, .semibold)
                    .foregroundColor(SeleneTheme.ink60)
                }

                Button(L10n.text("Show")) {
                    SoundEffectService.shared.play(.click)
                    queue.present(from: origin)
                }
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
