import ArcanePorting
import NXLibraryCore
import SwiftUI

/// "Let's get Arcane Portal ready" (Selene's SetupScreen): a card per thing Arcane
/// needs, rising in one after another; the focused card's story in a fixed panel
/// below; Install all and Continue. It checks again every few seconds, so a step
/// finished elsewhere ticks over by itself.
struct SetupCheckView: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var model: SetupCheckModel
    let isFirstRun: Bool

    @State var focus: SetupFocus = .carryOn
    @State var focusPlaced = false
    @State var shakes = 0
    @State private var risen = false
    @State private var popping: Set<SetupItemID> = []

    static let cardSize = CGSize(width: 240, height: 140)
    static let gap: CGFloat = 18

    init(viewModel: AppViewModel, isFirstRun: Bool) {
        self.viewModel = viewModel
        self.isFirstRun = isFirstRun
        self.model = viewModel.setupCheck
    }

    var items: [SetupItem] { SetupCheck.requirements(model.items) }
    var rows: [Int] { SetupGrid.rowCounts(items.count, maxPerRow: 3) }
    var setup: SetupCheckModel { model }

    var body: some View {
        ZStack {
            SeleneBackdrop()
            VStack(spacing: 0) {
                SetupStepIndicator(page: .requirements).padding(.bottom, canvas.u(18))
                Text(L10n.text("Let's get Arcane Portal ready"))
                    .seleneFont(46, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.text("Check what you need to build. Your games come next."))
                    .seleneFont(19)
                    .foregroundColor(SeleneTheme.ink75)
                    .padding(.top, canvas.u(10))
                grid.padding(.top, canvas.u(30))
                panel.padding(.top, canvas.u(22))
                buttons.padding(.top, canvas.u(20))
            }
            .modifier(Shake(amount: CGFloat(shakes)))
            .offset(y: canvas.u(-20))
            VStack {
                Spacer(minLength: 0)
                SeleneHintsBar(right: [HintItem(.a, L10n.text("Select")), HintItem(.b, L10n.text("Back"))],
                               bottom: SeleneBottomScrim.hintsBottom, leftInset: 18)
            }
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
        .onAppear {
            model.startRechecking()
            withAnimation(nil) { risen = false }
            DispatchQueue.main.async { risen = true }
        }
        .onDisappear {
            model.stopRechecking()
            model.rememberStates()
        }
        .onChange(of: items.map(\.state)) { placeInitialFocus() }
        .onChange(of: model.justReady) { _, ready in pop(ready) }
        .onReceive(NotificationCenter.default.publisher(for: .nxSetupCheckGamepadAction)) { note in
            if let action = note.object as? GamepadAction { handle(action) }
        }
    }

    // MARK: - Cards

    private var grid: some View {
        VStack(spacing: canvas.u(Self.gap)) {
            ForEach(Array(rows.enumerated()), id: \.offset) { row, count in
                HStack(spacing: canvas.u(Self.gap)) {
                    let start = rows.prefix(row).reduce(0, +)
                    ForEach(start ..< (start + count), id: \.self) { index in
                        card(items[index], index: index)
                    }
                }
            }
        }
    }

    private func card(_ item: SetupItem, index: Int) -> some View {
        let focused = focus == .card(index)
        return SeleneActionButton(action: { move(to: .card(index)); activate() }) {
            VStack(spacing: 0) {
                MaterialIconView(Self.icon(item.id), size: 26)
                    .foregroundColor(SeleneTheme.glyph)
                    .frame(height: canvas.u(30))
                Text(L10n.text(item.title))
                    .seleneFont(18, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                    .padding(.top, canvas.u(8))
                StatusChip(item: item, popping: popping.contains(item.id))
                    .padding(.top, canvas.u(10))
                if item.state == .working {
                    SetupProgressBar(progress: item.progress)
                        .frame(width: canvas.u(176), height: canvas.u(5))
                        .padding(.top, canvas.u(12))
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, canvas.u(20))
            .padding(.horizontal, canvas.u(16))
            .frame(width: canvas.u(Self.cardSize.width), height: canvas.u(Self.cardSize.height))
            .background(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .fill(SeleneTheme.glassCard))
            .overlay(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .strokeBorder(focused ? SeleneTheme.focus : SeleneTheme.ink15,
                              lineWidth: canvas.u(focused ? 3 : 1)))
            .shadow(color: focused ? SeleneTheme.focusGlow : .clear, radius: canvas.u(18))
            .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
            .animation(reduceMotion ? nil : SeleneTheme.focusIn, value: focused)
        }
        .opacity(risen ? 1 : 0)
        .offset(y: risen || reduceMotion ? 0 : canvas.u(24))
        .animation(reduceMotion ? nil : SeleneTheme.standard.delay(0.14 + Double(index) * 0.045), value: risen)
        .onHover { if $0 { move(to: .card(index)) } }
        .accessibilityAddTraits(focused ? .isSelected : [])
    }

    static func icon(_ id: SetupItemID) -> MaterialIcon {
        switch id {
        case .xcode: return .build
        case .metal: return .monitor
        case .engine: return .rocket
        case .runtime: return .storage
        case .keys: return .key
        case .library, .sources: return .folder
        }
    }

    private func pop(_ ready: Set<SetupItemID>) {
        guard !ready.isEmpty, !reduceMotion else { return }
        popping.formUnion(ready)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { popping.subtract(ready) }
    }

    // MARK: - Panel

    private var panel: some View {
        let story = panelStory
        return HStack(alignment: .top, spacing: canvas.u(22)) {
            MaterialIconView(story.icon, size: 34)
                .foregroundColor(story.tone)
                .frame(width: canvas.u(40))
            VStack(alignment: .leading, spacing: canvas.u(6)) {
                HStack(spacing: canvas.u(12)) {
                    Text(L10n.text(story.title)).seleneFont(24, .semibold).foregroundColor(SeleneTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(story.state.uppercased())
                        .seleneFont(13, .bold)
                        .foregroundColor(story.tone)
                }
                Text(story.about)
                    .seleneFont(17)
                    .foregroundColor(SeleneTheme.ink90)
                    .fixedSize(horizontal: false, vertical: true)
                Text(story.detail)
                    .seleneFont(15)
                    .foregroundColor(SeleneTheme.ink75)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(story.detail)
            }
            Spacer(minLength: 0)
            if let action = story.action {
                HStack(spacing: canvas.u(8)) {
                    SelenePromptBadge(button: .a, height: 26)
                    Text(action).seleneFont(17, .semibold).foregroundColor(SeleneTheme.ink)
                }
            }
        }
        .padding(canvas.u(22))
        .frame(width: canvas.u(960), height: canvas.u(156), alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.cardRadius), style: .continuous)
            .fill(SeleneTheme.glass))
        .clipped()
    }

    private struct Story {
        var icon: MaterialIcon, tone: Color, title: String, state: String
        var about: String, detail: String, action: String?
    }

    private var panelStory: Story {
        switch focus {
        case .card(let index) where items.indices.contains(index):
            let item = items[index]
            return Story(icon: Self.icon(item.id), tone: StatusChip.tone(item), title: item.title,
                         state: StatusChip.stateName(item), about: item.about, detail: item.detail,
                         action: item.actionTitle)
        case .installAll:
            let names = missingNames
            if model.installAllRunning, let progress = model.installAllProgress {
                return Story(icon: .sync, tone: SeleneTheme.glyph, title: L10n.text("Install all"), state: progress,
                             about: names.isEmpty ? L10n.text("Finishing…") : names.joined(separator: " · "),
                             detail: L10n.text("Each card shows how it is going."), action: nil)
            }
            if names.isEmpty {
                return Story(icon: .check, tone: SeleneTheme.success, title: L10n.text("Install all"), state: "Done",
                             about: L10n.text("Everything Arcane Portal can install by itself is installed."),
                             detail: L10n.text("Import your keys on their card if needed."), action: nil)
            }
            return Story(icon: .sync, tone: SeleneTheme.glyph, title: L10n.text("Install all"), state: L10n.format("%@ to go", [String(describing: names.count)]),
                         about: names.joined(separator: " · "),
                         detail: L10n.text("Import your keys on their card if needed."), action: "Install all")
        default:
            let required = items.filter(\.isRequired)
            let ready = required.filter { $0.state == .ready }.count
            let left = required.filter { $0.state != .ready }.map(\.title)
            if left.isEmpty {
                return Story(icon: .check, tone: SeleneTheme.success, title: L10n.text("All set"), state: L10n.text("Ready"),
                             about: L10n.text("Everything Arcane Portal needs is here."), detail: "", action: "Continue")
            }
            return Story(icon: .checklist, tone: SeleneTheme.glyph, title: L10n.format("%@ of %@ ready", [String(describing: ready), String(describing: required.count)]),
                         state: L10n.format("%@ left", [String(describing: left.count)]), about: L10n.format("Still to do: %@.", [String(describing: left.joined(separator: ", "))]),
                         detail: L10n.text("Build setup can wait. Existing game apps still play."),
                         action: "Continue")
        }
    }

    var missingNames: [String] {
        model.missingAutomatic.compactMap { id in items.first { $0.id == id }?.title }
    }

    // MARK: - Buttons

    private var buttons: some View {
        let count = model.missingAutomatic.count
        let title = model.installAllProgress ?? (count > 0 ? L10n.format("Install all (%@)", [String(describing: count)]) : L10n.text("All installed"))
        return HStack(spacing: canvas.u(22)) {
            SelenePillButton(title: title, minWidth: 240, focused: focus == .installAll,
                             enabled: count > 0 && !model.installAllRunning) {
                move(to: .installAll); activate()
            }
            .onHover { if $0 { move(to: .installAll) } }
            .opacity(model.installAllRunning ? 0.75 : 1)
            SelenePillButton(title: L10n.text("Continue"), minWidth: 200, focused: focus == .carryOn) {
                move(to: .carryOn); activate()
            }
            .onHover { if $0 { move(to: .carryOn) } }
        }
    }
}

enum SetupFocus: Equatable {
    case card(Int), installAll, carryOn
}

/// The card's state in a word or two, coloured by state; a running action breathes.
private struct StatusChip: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    let item: SetupItem
    let popping: Bool
    @State private var dim = false

    static func tone(_ state: SetupState) -> Color {
        switch state {
        case .ready: return SeleneTheme.success
        case .missing, .needsYou: return SeleneTheme.glyph
        case .working: return SeleneTheme.ink82
        case .warning: return SeleneTheme.untested
        case .failed: return SeleneTheme.danger
        }
    }

    /// Ready but untested by Arcane (the newest engine) reads orange, without an alarm.
    static func tone(_ item: SetupItem) -> Color {
        item.isUntested && item.state == .ready ? SeleneTheme.untested : tone(item.state)
    }

    static func stateName(_ item: SetupItem) -> String {
        item.chip.replacingOccurrences(of: "✓ ", with: "").capitalized
    }

    var body: some View {
        let tone = Self.tone(item)
        Text(item.chip)
            .seleneFont(12, .bold)
            .foregroundColor(tone)
            .lineLimit(1)
            .padding(.horizontal, canvas.u(10))
            .padding(.vertical, canvas.u(3))
            .background(Capsule().fill(tone.opacity(0.14)))
            .frame(maxWidth: canvas.u(200))
            .scaleEffect(popping && !reduceMotion ? 1.18 : 1)
            .animation(reduceMotion ? nil : SeleneTheme.quick, value: popping)
            .opacity(item.state == .working && dim ? 0.45 : 1)
            .onAppear(perform: breathe)
            .onChange(of: item.state) { breathe() }
    }

    private func breathe() {
        guard item.state == .working, !reduceMotion else { dim = false; return }
        withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) { dim = true }
    }
}

/// A working card's bar: it fills with the progress the install reports, and
/// sweeps when there is no number yet (or holds still with Reduce Motion).
private struct SetupProgressBar: View {
    @Environment(\.seleneReduceMotion) private var reduceMotion
    let progress: Double?
    @State private var sweep = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(SeleneTheme.ink15)
                if let progress {
                    Capsule()
                        .fill(SeleneTheme.glyph)
                        .frame(width: max(geo.size.height, geo.size.width * min(1, max(0, progress))))
                        .animation(SeleneTheme.standard, value: progress)
                } else {
                    Capsule()
                        .fill(SeleneTheme.glyph.opacity(reduceMotion ? 0.6 : 1))
                        .frame(width: geo.size.width * 0.32)
                        .offset(x: reduceMotion ? geo.size.width * 0.34 : (sweep ? geo.size.width * 0.68 : 0))
                        .onAppear {
                            guard !reduceMotion else { return }
                            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { sweep = true }
                        }
                }
            }
            .clipShape(Capsule())
        }
    }
}

/// Selene's Ui.Shake: a short side-to-side when B or A has nothing to do.
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(amount * .pi * 4), y: 0))
    }
}
