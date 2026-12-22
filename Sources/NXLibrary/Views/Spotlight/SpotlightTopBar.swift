import SwiftUI
import NXLibraryCore

/// Selene's top bar (Main.xaml HubTopBarBackground + HomeNav.RenderFilterTabs):
/// 110 high, 64 side margins, platform/sort controls on the left, LB · filter tabs · RB centered,
/// clock on the right. Shared by Spotlight and Collection.
struct SpotlightTopBar: View {
    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion

    let filter: LibraryFilter
    var platform: LibraryPlatformFilter = .all
    var sort: LibrarySortOrder = .recentlyPlayed
    var showClock: Bool = true
    var onSelect: (LibraryFilter) -> Void = { _ in }
    var onPlatform: (LibraryPlatformFilter) -> Void = { _ in }
    var onSort: (LibrarySortOrder) -> Void = { _ in }

    @State private var popScale: CGFloat = 1
    @State private var popOpacity: Double = 1

    var body: some View {
        ZStack {
            HStack(spacing: canvas.u(8)) {
                compactControl(
                    symbol: "square.stack.3d.up",
                    label: L10n.text("Platform"),
                    value: L10n.text(platform.rawValue),
                    active: platform != .all,
                    action: { onPlatform(platform.cycled()) }
                )
                compactControl(
                    symbol: "arrow.up.arrow.down",
                    label: L10n.text("Sort"),
                    value: L10n.text(sort.rawValue),
                    active: sort != .recentlyPlayed,
                    action: { onSort(sort.cycled()) }
                )
                Spacer()
            }
            HStack(spacing: 0) {
                badge(.lb)
                ForEach(LibraryFilter.allCases) { tab($0) }
                badge(.rb)
            }
            HStack {
                Spacer()
                if showClock {
                    TimelineView(.everyMinute) { context in
                        Text(context.date, format: .dateTime.hour().minute())
                            .seleneFont(30)
                            .foregroundColor(SeleneTheme.ink)
                            .monospacedDigit()
                    }
                }
            }
        }
        .padding(.horizontal, canvas.u(64))
        .frame(height: canvas.u(110))
        .onChange(of: filter) { pop() }
    }

    private func compactControl(symbol: String, label: String, value: String,
                                active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: canvas.u(6)) {
                Image(systemName: symbol)
                    .font(.system(size: canvas.u(13), weight: .semibold))
                Text(value)
                    .seleneFont(15, active ? .semibold : .medium)
                    .lineLimit(1)
            }
            .foregroundColor(active ? SeleneTheme.onFocus : SeleneTheme.ink.opacity(0.85))
            .padding(EdgeInsets(top: canvas.u(6), leading: canvas.u(12),
                                bottom: canvas.u(6), trailing: canvas.u(14)))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(15), style: .continuous)
                    .fill(active ? SeleneTheme.focus.opacity(0.95) : SeleneTheme.glassLight)
            )
            .overlay(
                RoundedRectangle(cornerRadius: canvas.u(15), style: .continuous)
                    .strokeBorder(active ? .clear : SeleneTheme.ink25, lineWidth: max(1, canvas.u(1)))
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }

    private func tab(_ item: LibraryFilter) -> some View {
        let on = item == filter
        return Text(L10n.text(item.rawValue))
            .seleneFont(19, on ? .semibold : .regular)
            .foregroundColor(on ? SeleneTheme.onFocus : SeleneTheme.ink.opacity(0.7))
            .padding(EdgeInsets(top: canvas.u(5), leading: canvas.u(18),
                                bottom: canvas.u(7), trailing: canvas.u(20)))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(18), style: .continuous)
                    .fill(on ? SeleneTheme.focus.opacity(0.95) : .clear)
            )
            .scaleEffect(on ? popScale : 1)
            .opacity(on ? popOpacity : 1)
            .padding(.horizontal, canvas.u(2))
            .contentShape(Rectangle())
            .onTapGesture { onSelect(item) }
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func badge(_ button: PromptButton) -> some View {
        SelenePromptBadge(button: button, height: 26)
            .padding(.horizontal, canvas.u(8))
            .accessibilityHidden(true)
    }

    /// The new tab pops 0.86 → 1 over 200 ms (cubic out) and fades 0.4 → 1 over
    /// 160 ms. Reduce motion drops the pop and keeps the fade.
    private func pop() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            popScale = reduceMotion ? 1 : 0.86
            popOpacity = 0.4
        }
        DispatchQueue.main.async {
            if !reduceMotion { withAnimation(SeleneTheme.cubicOut(0.2)) { popScale = 1 } }
            withAnimation(.linear(duration: 0.16)) { popOpacity = 1 }
        }
    }
}

/// Controller- and keyboard-navigable Filter & Sort quick-picker overlay, shared by Spotlight and Collection.
struct LibraryFilterSortOverlay: View {
    @Environment(\.seleneCanvas) private var canvas

    let platform: LibraryPlatformFilter
    let sort: LibrarySortOrder
    let focusedRow: LibraryFilterMenuState.Row
    let onFocus: (LibraryFilterMenuState.Row) -> Void
    let onPlatform: (LibraryPlatformFilter) -> Void
    let onSort: (LibrarySortOrder) -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .contentShape(Rectangle())
                .onTapGesture { onClose() }
            VStack(alignment: .leading, spacing: canvas.u(16)) {
                Text(L10n.text("Filter & Sort"))
                    .seleneFont(24, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: canvas.u(10)) {
                    pickerRow(
                        row: .platform,
                        title: L10n.text("Platform"),
                        value: L10n.text(platform.rawValue),
                        onStep: { onPlatform(platform.shifted(by: $0)) }
                    )
                    pickerRow(
                        row: .sort,
                        title: L10n.text("Sort"),
                        value: L10n.text(sort.rawValue),
                        onStep: { onSort(sort.shifted(by: $0)) }
                    )
                }
            }
            .padding(canvas.u(26))
            .frame(width: canvas.u(600))
            .background(RoundedRectangle(cornerRadius: canvas.u(20), style: .continuous).fill(SeleneTheme.glassSolid))
            .overlay(RoundedRectangle(cornerRadius: canvas.u(20), style: .continuous)
                .strokeBorder(SeleneTheme.ink25, lineWidth: max(1, canvas.u(1))))
            .accessibilityElement(children: .contain)
        }
        .frame(width: canvas.stageSize.width, height: canvas.size.height)
    }

    private func pickerRow(row: LibraryFilterMenuState.Row, title: String, value: String,
                           onStep: @escaping (Int) -> Void) -> some View {
        let focused = focusedRow == row
        return HStack(spacing: canvas.u(12)) {
            Text(title)
                .seleneFont(19, .semibold)
                .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink)
            Spacer()
            HStack(spacing: canvas.u(10)) {
                Text("◂")
                    .seleneFont(17)
                    .foregroundColor(focused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.ink60)
                Text(value)
                    .seleneFont(19, .medium)
                    .foregroundColor(focused ? SeleneTheme.onFocus : SeleneTheme.ink90)
                Text("▸")
                    .seleneFont(17)
                    .foregroundColor(focused ? SeleneTheme.onFocus.opacity(0.8) : SeleneTheme.ink60)
            }
        }
        .padding(.horizontal, canvas.u(18))
        .padding(.vertical, canvas.u(14))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(14), style: .continuous)
                .fill(focused ? SeleneTheme.focus : SeleneTheme.ink15.opacity(0.6))
        )
        .contentShape(Rectangle())
        .onHover { if $0 { onFocus(row) } }
        .onTapGesture {
            onFocus(row)
            onStep(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
    }
}
