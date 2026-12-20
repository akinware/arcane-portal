import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI

/// Live Play status under Spotlight / in the Console: which step Windows Steam is on, how long it has
/// taken, and what to do when Steam waits on a hidden prompt or stops progressing.
struct GameLaunchStatusPanel: View {
    @Environment(\.seleneCanvas) private var canvas
    var gp = GamePortConsoleModel.shared
    let profile: Profile
    let recipe: Recipe?

    private struct AnnouncementState: Equatable {
        let key: String
        let message: String
        let priority: SeleneAnnouncer.Priority
    }

    private var announcementState: AnnouncementState? {
        switch gp.launchState {
        case .startingSteam(let id) where id == profile.id:
            return AnnouncementState(
                key: "launch.\(profile.id).stage",
                message: SteamLaunchStage.startingSteam.title,
                priority: .medium
            )
        case .waitingForGame(let id, let title) where id == profile.id:
            return AnnouncementState(
                key: "launch.\(profile.id).stage",
                message: "\(SteamLaunchStage.startingGame.title): \(title)",
                priority: .medium
            )
        case .preparing(let id, let progress) where id == profile.id:
            let stepTitle = progress.bridgeStep ?? progress.stage.title
            if progress.looksStuck {
                return AnnouncementState(
                    key: "launch.\(profile.id).stuck",
                    message: "\(stepTitle). Steam window is hidden — open it to see what it is doing.",
                    priority: .high
                )
            }
            if let waiting = progress.waitingForUser {
                return AnnouncementState(
                    key: "launch.\(profile.id).waiting",
                    message: "\(stepTitle). \(waiting)",
                    priority: .high
                )
            }
            return AnnouncementState(
                key: "launch.\(profile.id).stage",
                message: stepTitle,
                priority: .medium
            )
        case .running(let id, _, _) where id == profile.id:
            return AnnouncementState(
                key: "launch.\(profile.id).running",
                message: "\(recipe?.title ?? profile.id): Running",
                priority: .medium
            )
        case .needsAttention(let id, let diagnosis) where id == profile.id:
            return AnnouncementState(
                key: "launch.\(profile.id).attention",
                message: "\(diagnosis.headline). \(diagnosis.explanation)",
                priority: .high
            )
        case .closing(let id) where id == profile.id:
            return AnnouncementState(
                key: "launch.\(profile.id).closing",
                message: "Game closed — shutting down Windows Steam",
                priority: .medium
            )
        default:
            return nil
        }
    }

    var body: some View {
        Group {
            switch gp.launchState {
            case .startingSteam(let id) where id == profile.id:
                preparing(LaunchProgress(title: recipe?.title ?? profile.id, stage: .startingSteam, seconds: 0, secondsWithoutProgress: 0))
            case .waitingForGame(let id, let title) where id == profile.id:
                preparing(LaunchProgress(title: title, stage: .startingGame, seconds: 0, secondsWithoutProgress: 0))
            case .preparing(let id, let progress) where id == profile.id:
                preparing(progress)
            case .running(let id, let seconds, let fps) where id == profile.id:
                running(seconds: seconds, fps: fps)
            case .needsAttention(let id, let diagnosis) where id == profile.id:
                attention(diagnosis)
            case .closing(let id) where id == profile.id:
                HStack(spacing: canvas.u(10)) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Game closed — shutting down Windows Steam (finishing Steam Cloud sync)…"))
                        .seleneFont(14, .medium)
                        .foregroundColor(SeleneTheme.ink82)
                }
                .padding(.horizontal, canvas.u(16))
                .padding(.vertical, canvas.u(10))
                .background(SeleneTheme.glass, in: RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
            default:
                EmptyView()
            }
        }
        .onAppear { announceLaunchState() }
        .onChange(of: announcementState) { _, _ in announceLaunchState() }
        .onDisappear { resetLaunchAnnouncements() }
    }

    private func announceLaunchState() {
        guard let state = announcementState else { return }
        SeleneAnnouncer.shared.announce(state.message, priority: state.priority, key: state.key)
    }

    private func resetLaunchAnnouncements() {
        for suffix in ["stage", "stuck", "waiting", "running", "attention", "closing"] {
            SeleneAnnouncer.shared.reset(key: "launch.\(profile.id).\(suffix)")
        }
    }

    // MARK: Preparing

    private func preparing(_ p: LaunchProgress) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            HStack(spacing: canvas.u(10)) {
                if p.looksStuck {
                    SeleneDecorativeIcon("exclamationmark.triangle.fill")
                        .seleneFont(16, .semibold)
                        .foregroundColor(SeleneTheme.untested)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text("\(p.bridgeStep ?? p.stage.title)…")
                    .seleneFont(17, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                Text(Self.clock(p.seconds))
                    .seleneFont(14, .medium)
                    .monospacedDigit()
                    .foregroundColor(SeleneTheme.ink60)
                Spacer(minLength: 0)
            }

            if p.bridgeStep == nil {
                steps(current: p.stage)
            }

            Text(p.bridgeStep != nil
                    ? L10n.text("Playing without Windows Steam — the game signs in through native Mac Steam.")
                    : p.waitingForUser ?? (p.looksStuck
                    ? L10n.format("Steam has been on this step for %lld seconds. Its window is hidden — open it to see what it is doing.", [Int64(p.secondsWithoutProgress)])
                    : p.stage.hint))
                .seleneFont(13)
                .foregroundColor(p.looksStuck ? SeleneTheme.untested : SeleneTheme.ink75)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: canvas.u(10)) {
                if p.looksStuck {
                    actionButton(L10n.text("Show Steam"), icon: "macwindow", prominent: true) { showSteam() }
                }
                actionButton(L10n.text("Stop"), icon: "stop.fill", prominent: false) { stop() }
            }
        }
        .padding(canvas.u(16))
        .frame(maxWidth: canvas.u(620), alignment: .leading)
        .background(SeleneTheme.glass, in: RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .strokeBorder(p.looksStuck ? SeleneTheme.untested.opacity(0.55) : SeleneTheme.ink15)
        )
        .animation(SeleneTheme.quick, value: p.stage)
    }

    private func steps(current: SteamLaunchStage) -> some View {
        var shown = SteamLaunchStage.indicatorSteps
        if [.updatingGame, .syncingCloud].contains(current), let i = shown.firstIndex(of: .preparingGame) {
            shown.insert(current, at: i)
        }
        return HStack(spacing: canvas.u(6)) {
            ForEach(Array(shown.enumerated()), id: \.element) { index, step in
                let done = step < current
                let active = step == current
                HStack(spacing: canvas.u(5)) {
                    Circle()
                        .fill(done ? SeleneTheme.success : (active ? SeleneTheme.focus : SeleneTheme.ink25))
                        .frame(width: canvas.u(8), height: canvas.u(8))
                    Text(step.shortTitle)
                        .seleneFont(12, active ? .semibold : .regular)
                        .foregroundColor(active ? SeleneTheme.ink : (done ? SeleneTheme.ink75 : SeleneTheme.ink60))
                }
                if index < shown.count - 1 {
                    Rectangle()
                        .fill(done ? SeleneTheme.success.opacity(0.6) : SeleneTheme.ink15)
                        .frame(width: canvas.u(18), height: max(1, canvas.u(1.5)))
                }
            }
        }
    }

    // MARK: Running / attention

    private func running(seconds: Int, fps: Double?) -> some View {
        HStack(spacing: canvas.u(10)) {
            SeleneDecorativeIcon("play.circle.fill")
                .seleneFont(18)
                .foregroundColor(SeleneTheme.success)
            Text(L10n.text("Running"))
                .seleneFont(16, .semibold)
                .foregroundColor(SeleneTheme.ink)
            Text(Self.clock(seconds) + (fps.map { L10n.format(" · %lld FPS", [Int64($0.rounded())]) } ?? ""))
                .seleneFont(14)
                .monospacedDigit()
                .foregroundColor(SeleneTheme.ink60)
            Spacer(minLength: canvas.u(12))
            actionButton(L10n.text("Stop"), icon: "stop.fill", prominent: false) { stop() }
        }
        .padding(.horizontal, canvas.u(16))
        .padding(.vertical, canvas.u(10))
        .frame(maxWidth: canvas.u(620), alignment: .leading)
        .background(SeleneTheme.glass, in: RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
    }

    private func attention(_ diagnosis: LaunchDiagnosis) -> some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            Label(diagnosis.headline, systemImage: "wrench.and.screwdriver.fill")
                .seleneFont(16, .semibold)
                .foregroundColor(SeleneTheme.untested)
            Text(diagnosis.explanation)
                .seleneFont(13)
                .foregroundColor(SeleneTheme.ink82)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: canvas.u(10)) {
                if diagnosis.viaBridge {
                    actionButton(L10n.text("Try Again"), icon: "arrow.clockwise", prominent: true) { gp.retryBridgeLaunch() }
                    actionButton(L10n.text("Open Mac Steam"), icon: "macwindow", prominent: false) { openMacSteam() }
                } else {
                    if let recipe, let first = diagnosis.actions.first {
                        actionButton(L10n.format("%@ & Retry", [first.title]), icon: "arrow.clockwise", prominent: true) {
                            gp.applyRecovery(first, to: profile, recipe: recipe, retry: true)
                        }
                    }
                    actionButton(L10n.text("Show Steam"), icon: "macwindow", prominent: false) { showSteam() }
                }
                actionButton("View Logs", icon: "doc.text.magnifyingglass", prominent: false) {
                    gp.openLogViewer(
                        profileID: profile.id,
                        title: recipe?.title ?? profile.title,
                        initialSource: diagnosis.viaBridge ? .bridge : .latest
                    )
                }
                actionButton(L10n.text("Dismiss"), icon: "xmark", prominent: false) { gp.launchState = .idle }
            }
        }
        .padding(canvas.u(16))
        .frame(maxWidth: canvas.u(620), alignment: .leading)
        .background(SeleneTheme.untested.opacity(0.14), in: RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .strokeBorder(SeleneTheme.untested.opacity(0.35))
        )
    }

    // MARK: Actions

    private func showSteam() {
        gp.job(L10n.text("Opening Windows Steam")) { k, p in
            _ = try k.openSteam(profile.id, progress: p)
            return L10n.text("Windows Steam window opened")
        }
    }

    private func openMacSteam() {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MacSteam.bundleID) {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func stop() {
        gp.stopLaunch(profileID: profile.id)
    }

    private func actionButton(_ title: String, icon: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: canvas.u(6)) {
                SeleneDecorativeIcon(icon).seleneFont(12, .semibold)
                Text(title).seleneFont(13, .semibold)
            }
            .foregroundColor(prominent ? SeleneTheme.onFocus : SeleneTheme.ink)
            .padding(.horizontal, canvas.u(14))
            .padding(.vertical, canvas.u(7))
            .background(Capsule().fill(prominent ? SeleneTheme.focus : SeleneTheme.glassLight))
            .overlay(Capsule().strokeBorder(prominent ? Color.clear : SeleneTheme.ink15))
        }
        .buttonStyle(.plain)
    }

    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
