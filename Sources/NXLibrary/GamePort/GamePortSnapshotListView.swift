import GamePortKit
import NXLibraryCore
import SwiftUI

/// Reusable APFS snapshot history list shared by `WindowsOptionsView` and `WindowsGamesConsoleView`.
/// Displays each snapshot's name, timestamp, and engine with per-row `Restore` and confirmed `Delete` actions.
struct GamePortSnapshotListView: View {
    enum Style {
        case selene
        case console
    }

    let snapshots: [GamePortKit.Snapshot]
    let disabled: Bool
    let blockReason: String?
    let style: Style
    let onRestore: (GamePortKit.Snapshot) -> Void
    let onRequestDelete: (GamePortKit.Snapshot) -> Void

    @Environment(\.seleneCanvas) private var canvas

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        switch style {
        case .selene:
            seleneBody
        case .console:
            consoleBody
        }
    }

    private var seleneBody: some View {
        VStack(alignment: .leading, spacing: canvas.u(10)) {
            HStack(spacing: canvas.u(8)) {
                Text("Snapshot History (\(snapshots.count))")
                    .seleneFont(15, .semibold)
                    .foregroundColor(SeleneTheme.ink75)
                Spacer()
                if let blockReason {
                    Text(blockReason)
                        .seleneFont(13)
                        .foregroundColor(SeleneTheme.ink60)
                        .lineLimit(1)
                }
            }

            if snapshots.isEmpty {
                Text("No snapshots yet. Take a snapshot before changing engine or game files.")
                    .seleneFont(14)
                    .foregroundColor(SeleneTheme.ink60)
            } else {
                VStack(spacing: canvas.u(8)) {
                    ForEach(snapshots, id: \.name) { snapshot in
                        seleneRow(snapshot)
                    }
                }
            }
        }
        .padding(canvas.u(18))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: canvas.u(16), style: .continuous)
                .fill(SeleneTheme.glass)
        )
    }

    private func seleneRow(_ snapshot: GamePortKit.Snapshot) -> some View {
        HStack(spacing: canvas.u(12)) {
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(snapshot.name)
                    .seleneFont(15, .semibold, design: .monospaced)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                Text("\(Self.timestampFormatter.string(from: snapshot.createdAt)) · \(snapshot.engineID)")
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.ink60)
                    .lineLimit(1)
            }
            Spacer(minLength: canvas.u(12))
            Button {
                SoundEffectService.shared.play(.click)
                onRestore(snapshot)
            } label: {
                Text(L10n.text("Restore"))
                    .seleneFont(14, .semibold)
                    .foregroundColor(disabled ? SeleneTheme.ink25 : SeleneTheme.ink)
                    .padding(.horizontal, canvas.u(14))
                    .padding(.vertical, canvas.u(7))
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(10), style: .continuous)
                            .fill(SeleneTheme.glassLight)
                    )
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel("Restore snapshot \(snapshot.name)")

            Button {
                SoundEffectService.shared.play(.click)
                onRequestDelete(snapshot)
            } label: {
                Text(L10n.text("Delete"))
                    .seleneFont(14, .semibold)
                    .foregroundColor(disabled ? SeleneTheme.ink25 : Color.red.opacity(0.9))
                    .padding(.horizontal, canvas.u(14))
                    .padding(.vertical, canvas.u(7))
                    .background(
                        RoundedRectangle(cornerRadius: canvas.u(10), style: .continuous)
                            .fill(Color.red.opacity(disabled ? 0.06 : 0.16))
                    )
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel("Delete snapshot \(snapshot.name)")
        }
        .padding(.horizontal, canvas.u(14))
        .padding(.vertical, canvas.u(10))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(12), style: .continuous)
                .fill(SeleneTheme.glassLight.opacity(0.65))
        )
    }

    private var consoleBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let blockReason {
                Text(blockReason)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
            }
            if snapshots.isEmpty {
                Text("No snapshots yet. Click Snapshot Now to save a restore point.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                ForEach(snapshots, id: \.name) { snapshot in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snapshot.name)
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("\(Self.timestampFormatter.string(from: snapshot.createdAt)) · \(snapshot.engineID)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(L10n.text("Restore")) {
                            onRestore(snapshot)
                        }
                        .controlSize(.small)
                        .disabled(disabled)
                        .accessibilityLabel("Restore snapshot \(snapshot.name)")

                        Button(L10n.text("Delete"), role: .destructive) {
                            onRequestDelete(snapshot)
                        }
                        .controlSize(.small)
                        .disabled(disabled)
                        .accessibilityLabel("Delete snapshot \(snapshot.name)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

/// Selene confirmation overlay used by `WindowsOptionsView` and `WindowsGamesConsoleView`
/// for snapshot deletion and Windows game uninstall.
struct GamePortConfirmOverlay: View {
    @Environment(\.seleneCanvas) private var canvas

    let title: String
    let message: String
    let confirmTitle: String
    let paths: [GamePortUninstallTarget]
    var preserveSaves: Binding<Bool>? = nil
    @Binding var focus: SeleneConfirmButton
    let onCancel: () -> Void
    let onConfirm: () -> Void

    static func uninstallMessage(
        title: String,
        plan: GamePortUninstallPlan,
        preserveSaves: Bool = true,
        permanentReason: String? = nil
    ) -> String {
        if let reason = permanentReason {
            if plan.includesProfile {
                if preserveSaves {
                    return L10n.format(
                        "Could not move these folders for %@ to the Trash (%@). Permanently delete them instead? Your Windows saves have been preserved, but the profile and all of its snapshots will be permanently deleted and cannot be recovered. Mac Steam, CrossOver, and Highball installs are not affected.",
                        [title, reason]
                    )
                }
                return L10n.format(
                    "Could not move these folders for %@ to the Trash (%@). Permanently delete them instead? Any game saves stored inside this Windows profile and all of its snapshots will be permanently deleted and cannot be recovered. Mac Steam, CrossOver, and Highball installs are not affected.",
                    [title, reason]
                )
            }
            return L10n.format(
                "Could not move these downloaded files for %@ to the Trash (%@). Permanently delete them instead? They cannot be recovered once deleted. Mac Steam, CrossOver, and Highball installs are not affected.",
                [title, reason]
            )
        }
        if plan.includesProfile {
            if preserveSaves {
                return L10n.format(
                    "Move GamePort's folders for %@ to the Trash? Windows saves inside this profile will be preserved in GamePort's preserved-saves folder before removal. All snapshots of this profile will be moved to the Trash. Mac Steam, CrossOver, and Highball installs are not affected.",
                    [title]
                )
            }
            return L10n.format(
                "Move GamePort's folders for %@ to the Trash? This includes any game saves stored inside this Windows profile and all of its snapshots. You can restore them from the Trash until you empty it. Mac Steam, CrossOver, and Highball installs are not affected.",
                [title]
            )
        }
        return L10n.format(
            "Move GamePort's downloaded files for %@ to the Trash? You can restore them from the Trash until you empty it. Mac Steam, CrossOver, and Highball installs are not affected.",
            [title]
        )
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)

            SeleneConfirmDialog(
                title: title,
                message: message,
                confirmTitle: confirmTitle,
                cancelTitle: "Cancel",
                focus: $focus,
                onCancel: onCancel,
                onConfirm: onConfirm
            ) {
                VStack(alignment: .leading, spacing: canvas.u(12)) {
                    if let preserveSaves {
                        Toggle(isOn: preserveSaves) {
                            VStack(alignment: .leading, spacing: canvas.u(2)) {
                                Text(L10n.text("Keep Windows saves"))
                                    .seleneFont(14, .semibold)
                                    .foregroundColor(SeleneTheme.ink)
                                Text(L10n.text("Copies drive_c/users saves to GamePort's preserved-saves folder before removing the profile."))
                                    .seleneFont(12)
                                    .foregroundColor(SeleneTheme.ink60)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.switch)
                        .padding(canvas.u(14))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                    }

                    if !paths.isEmpty {
                        VStack(alignment: .leading, spacing: canvas.u(8)) {
                            ForEach(Array(paths.enumerated()), id: \.offset) { _, target in
                                VStack(alignment: .leading, spacing: canvas.u(2)) {
                                    Text(target.label)
                                        .seleneFont(13, .semibold)
                                        .foregroundColor(SeleneTheme.ink75)
                                    Text(target.url.path)
                                        .seleneFont(12, .regular, design: .monospaced)
                                        .foregroundColor(SeleneTheme.ink60)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(canvas.u(14))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                    }
                }
                .padding(.top, (preserveSaves != nil || !paths.isEmpty) ? canvas.u(18) : 0)
            }
        }
        .onExitCommand(perform: onCancel)
    }
}
