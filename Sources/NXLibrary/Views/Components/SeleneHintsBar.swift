import NXLibraryCore
import SwiftUI

struct HintItem: Identifiable {
    /// Stable across renders: the button (or glyph) and the label.
    var id: String { "\(button?.rawValue ?? glyph?.rawValue ?? "-")|\(label)" }
    var button: PromptButton?
    var glyph: MaterialIcon?
    var label: String
    var hold: String?
    /// Optional accessible name when the visible label is a symbol or glyph (e.g. "‹" / "›").
    var accessibilityLabel: String?
    /// A mouse click on the hint, when the screen has one for it.
    var action: (() -> Void)?

    init(_ button: PromptButton?, _ label: String, glyph: MaterialIcon? = nil, hold: String? = nil,
         accessibilityLabel: String? = nil, action: (() -> Void)? = nil) {
        self.button = button
        self.glyph = glyph
        self.label = label
        self.hold = hold
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }
}

extension ConnectedPad {
    init(connected: Bool, brand: GamepadBrand) {
        guard connected else { self = .none; return }
        switch brand {
        case .nintendoSwitch: self = .nintendo
        case .xbox: self = .xbox
        case .playstation: self = .playstation
        case .generic: self = .other
        }
    }
}

struct SeleneHintsBar: View {
    @Environment(\.nxAppLocale) private var localization
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneShowButtonHints) private var showHints

    var left: [HintItem] = []
    var right: [HintItem] = []
    /// Every screen uses the same bottom inset.
    var bottom: CGFloat = SeleneBottomScrim.hintsBottom
    /// Extra inset before the left group (Spotlight's prompts carry Selene's 18 margin).
    var leftInset: CGFloat = 18
    /// Labels each right slot can show on this screen, left to right. A slot is
    /// as wide as its longest label, and a missing item keeps its slot, so the
    /// prompts never shift as the focus moves.
    var rightReserve: [[String]] = []

    var body: some View {
        if showHints {
            HStack(alignment: .bottom, spacing: canvas.u(22)) {
                HStack(spacing: canvas.u(22)) { ForEach(left) { item($0) } }
                    .padding(.leading, canvas.u(leftInset))
                Spacer(minLength: canvas.u(22))
                HStack(spacing: canvas.u(22)) {
                    ForEach(Array(rightSlots.enumerated()), id: \.offset) { slot in
                        if let hint = slot.element {
                            item(hint, reserve: reserve(slot.offset))
                        } else {
                            content(HintItem(.a, ""), reserve: reserve(slot.offset)).hidden()
                        }
                    }
                }
            }
            .padding(.horizontal, canvas.u(64))
            .padding(.bottom, canvas.u(bottom))
            .frame(maxWidth: .infinity)
            // A soft shadow lifts the prompts off whatever art is behind them.
            .shadow(color: .black.opacity(0.5), radius: canvas.u(6), y: canvas.u(1))
        }
    }

    private var rightSlots: [HintItem?] {
        (0 ..< max(right.count, rightReserve.count)).map { $0 < right.count ? right[$0] : nil }
    }

    private func reserve(_ slot: Int) -> [String] {
        slot < rightReserve.count ? rightReserve[slot] : []
    }

    @ViewBuilder
    private func item(_ item: HintItem, reserve: [String] = []) -> some View {
        if let action = item.action {
            let label = item.accessibilityLabel.map { L10n.text($0, context: localization) }
                ?? L10n.text(item.label, context: localization)
            SeleneActionButton(accessibilityLabel: label, action: action) {
                content(item, reserve: reserve)
            }
        } else {
            content(item, reserve: reserve)
        }
    }

    private func content(_ item: HintItem, reserve: [String] = []) -> some View {
        HStack(spacing: canvas.u(8)) {
            if let button = item.button {
                SelenePromptBadge(button: button)
            } else if let glyph = item.glyph {
                badge { MaterialIconView(glyph, size: 18) }
            }
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .leading) {
                    ForEach(reserve, id: \.self) { Text(L10n.text($0, context: localization)).seleneFont(19).hidden() }
                    Text(L10n.text(item.label, context: localization))
                        .seleneFont(19)
                        .foregroundColor(SeleneTheme.ink90)
                }
                if let hold = item.hold {
                    Text(hold).seleneFont(13).foregroundColor(SeleneTheme.ink60)
                }
            }
        }
        .shadow(color: .black.opacity(0.55), radius: canvas.u(4), y: canvas.u(1))
    }

    private func badge<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .foregroundColor(SeleneTheme.scrim)
            .padding(.horizontal, canvas.u(8))
            .frame(minWidth: canvas.u(30), minHeight: canvas.u(30))
            .background(RoundedRectangle(cornerRadius: canvas.u(15), style: .continuous).fill(SeleneTheme.ink))
    }
}
