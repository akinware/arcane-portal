import SwiftUI
import AppKit
import NXLibraryCore
import ArcanePorting

struct GameBananaFindPanel: View {
    @ObservedObject var model: GameBananaFindModel
    @ObservedObject var band: GameBananaBandModel
    let gameName: String

    @Environment(\.seleneCanvas) private var canvas
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack {
            SeleneTheme.scrim65
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
            VStack(alignment: .leading, spacing: canvas.u(14)) {
                Text(L10n.text("GAMEBANANA"))
                    .seleneFont(15, .semibold)
                    .foregroundColor(SeleneTheme.ink60)
                Text(L10n.format("Which game is %@?", [String(describing: gameName)]))
                    .seleneFont(32)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(2)
                HStack(spacing: canvas.u(10)) {
                    MaterialIconView(.search, size: 22).foregroundColor(SeleneTheme.ink60)
                    TextField("", text: $model.query, prompt: Text(L10n.text("Game name")).foregroundColor(SeleneTheme.ink60))
                        .textFieldStyle(.plain)
                        .seleneFont(18)
                        .foregroundColor(SeleneTheme.ink)
                        .focused($fieldFocused)
                        .onSubmit {
                            model.editing = true
                            model.confirm(using: band)
                        }
                        .onExitCommand { close() }
                }
                .padding(.horizontal, canvas.u(16))
                .padding(.vertical, canvas.u(10))
                .background(Capsule().fill(SeleneTheme.glassSolid))
                .overlay(Capsule().strokeBorder(SeleneTheme.focus, lineWidth: canvas.u(2.5)).opacity(model.editing ? 1 : 0))
                .onChange(of: model.editing) { if fieldFocused != $1 { fieldFocused = $1 } }
                .onChange(of: fieldFocused) { if model.editing != $1 { model.editing = $1 } }

                if model.searching {
                    Text(L10n.text("Searching GameBanana…")).seleneFont(16).foregroundColor(SeleneTheme.ink60)
                } else if let failure = model.failure {
                    HStack(spacing: canvas.u(8)) {
                        MaterialIconView(.info, size: 18)
                        Text(failure == .offline
                             ? L10n.text("No connection. Try again in a moment.")
                             : L10n.text("GameBanana didn't answer. Try again in a moment."))
                            .seleneFont(16, .medium)
                    }
                    .foregroundColor(SeleneTheme.danger)
                } else if model.searched && model.results.isEmpty {
                    Text(L10n.text("No games found. Try another name.")).seleneFont(16).foregroundColor(SeleneTheme.ink60)
                }
                if model.resultsAreStale {
                    Text(staleResultsLabel)
                        .seleneFont(14, .medium)
                        .foregroundColor(SeleneTheme.ink60)
                }
                VStack(alignment: .leading, spacing: canvas.u(8)) {
                    ForEach(Array(model.rows.enumerated()), id: \.offset) { index, item in
                        switch item {
                        case .retry:
                            row(index: index, title: L10n.text("Try again"), icon: nil, symbol: .sync,
                                detail: nil, showsConfirmBadge: true, enabled: true)
                        case .game(let game):
                            row(index: index, title: game.name, icon: game.iconURL, symbol: nil,
                                detail: model.resultsAreStale ? L10n.text("Previous result") : nil,
                                showsConfirmBadge: false, enabled: model.canSelectResult)
                        case .noneOfThese:
                            row(index: index, title: L10n.text("None of these"), icon: nil, symbol: .close,
                                detail: nil, showsConfirmBadge: false, enabled: model.canSelectNoneOfThese)
                        }
                    }
                }
                Text(L10n.text("Mod data provided by GameBanana"))
                    .seleneFont(14)
                    .foregroundColor(SeleneTheme.ink60)
            }
            .padding(canvas.u(36))
            .frame(width: canvas.u(820), alignment: .leading)
            .background(RoundedRectangle(cornerRadius: canvas.u(22), style: .continuous).fill(SeleneTheme.glassSolid))
        }
    }

    private var staleResultsLabel: String {
        if !model.resultsMatchSubmittedQuery, let previous = model.lastSuccessfulQuery, !previous.isEmpty {
            return L10n.format("Showing previous results for %@", [previous])
        }
        return L10n.text("Showing previous results")
    }

    private func row(index: Int, title: String, icon: URL?, symbol: MaterialIcon?, detail: String?,
                     showsConfirmBadge: Bool, enabled: Bool) -> some View {
        let focused = model.focus == index && !model.editing
        return HStack(spacing: canvas.u(14)) {
            if let icon {
                GameBananaImageView(url: icon, maxPixelSize: 128)
                    .frame(width: canvas.u(40), height: canvas.u(40))
                    .clipShape(RoundedRectangle(cornerRadius: canvas.u(8), style: .continuous))
            } else {
                MaterialIconView(symbol ?? .close, size: 22)
                    .foregroundColor(focused && enabled ? SeleneTheme.ink : SeleneTheme.ink60)
                    .frame(width: canvas.u(40), height: canvas.u(40))
            }
            Text(title)
                .seleneFont(18, .medium)
                .foregroundColor(SeleneTheme.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let detail {
                Text(detail)
                    .seleneFont(14, .medium)
                    .foregroundColor(SeleneTheme.ink60)
                    .lineLimit(1)
            }
            if showsConfirmBadge && focused {
                SelenePromptBadge(button: .a, height: 22)
            }
        }
        .padding(.horizontal, canvas.u(14))
        .padding(.vertical, canvas.u(8))
        .background(RoundedRectangle(cornerRadius: canvas.u(12), style: .continuous)
            .fill(focused ? SeleneTheme.glass : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
            .strokeBorder(SeleneTheme.focus, lineWidth: canvas.u(2.5))
            .padding(canvas.u(-3))
            .opacity(focused ? 1 : 0))
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onTapGesture {
            guard enabled else { return }
            SoundEffectService.shared.play(.click)
            model.activate(index, using: band)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
    }

    private func close() {
        SoundEffectService.shared.play(.focus)
        model.close()
    }
}
