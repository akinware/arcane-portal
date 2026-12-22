import SwiftUI
import NXLibraryCore

/// An inline recovery or navigation action displayed inside `SeleneAsyncStateView`.
struct SeleneAsyncStateAction {
    let title: String
    var icon: MaterialIcon? = nil
    var focused: Bool = false
    let action: () -> Void
}

/// Reusable inline state view for async discovery grids and search lists.
/// Renders loading placeholders (respecting Reduce Motion), idle/empty guidance,
/// and error recovery actions within the caller's existing reserved frame.
struct SeleneAsyncStateView: View {
    enum PlaceholderStyle {
        case grid(columns: Int, rows: Int)
        case list(rows: Int)
    }

    @Environment(\.seleneCanvas) private var canvas
    @Environment(\.seleneReduceMotion) private var reduceMotion
    @Environment(\.nxAppLocale) private var localization

    let phase: AsyncBrowsePhase
    var placeholderStyle: PlaceholderStyle = .list(rows: 4)
    var idleIcon: MaterialIcon = .search
    var idleTitle: String = ""
    var idleMessage: String = ""
    var loadingMessage: String? = nil
    var emptyIcon: MaterialIcon = .search
    var emptyTitle: String = ""
    var emptyMessage: String = ""
    var errorTitle: String = ""
    var primaryAction: SeleneAsyncStateAction? = nil
    var secondaryAction: SeleneAsyncStateAction? = nil
    var compact: Bool = false

    @State private var shimmerPhase = false

    var body: some View {
        Group {
            switch phase {
            case .loaded:
                EmptyView()
            case .loading:
                loadingContent
            case .idle:
                messageCard(
                    icon: idleIcon,
                    iconColor: SeleneTheme.ink60,
                    title: idleTitle,
                    message: idleMessage,
                    isError: false
                )
            case .empty:
                messageCard(
                    icon: emptyIcon,
                    iconColor: SeleneTheme.ink60,
                    title: emptyTitle,
                    message: emptyMessage,
                    isError: false
                )
            case .failed(let reason):
                messageCard(
                    icon: .info,
                    iconColor: SeleneTheme.danger,
                    title: errorTitle,
                    message: reason,
                    isError: true
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { shimmerPhase = !reduceMotion }
        .onChange(of: reduceMotion) { _, reduced in
            shimmerPhase = !reduced
        }
    }

    private var placeholderOpacity: Double {
        reduceMotion ? 0.55 : (shimmerPhase ? 0.78 : 0.38)
    }

    @ViewBuilder
    private var loadingContent: some View {
        switch placeholderStyle {
        case .grid(let columns, let rows):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<rows, id: \.self) { _ in
                    HStack(spacing: 0) {
                        ForEach(0..<columns, id: \.self) { _ in
                            let shape = RoundedRectangle(cornerRadius: canvas.u(12), style: .continuous)
                            shape
                                .fill(SeleneTheme.glassSolid)
                                .overlay(shape.strokeBorder(SeleneTheme.ink15, lineWidth: 1))
                                .opacity(placeholderOpacity)
                                .frame(width: canvas.u(204), height: canvas.u(115))
                                .padding(.horizontal, canvas.u(11))
                                .padding(.top, canvas.u(13))
                                .padding(.bottom, canvas.u(14))
                        }
                    }
                }
            }
            .padding(.vertical, canvas.u(10))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: shimmerPhase)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loadingMessage ?? L10n.text("Loading…"))
        case .list(let rows):
            VStack(alignment: .leading, spacing: canvas.u(10)) {
                if let loadingMessage, !loadingMessage.isEmpty {
                    HStack(spacing: canvas.u(10)) {
                        if !reduceMotion {
                            ProgressView().controlSize(.small)
                        }
                        Text(loadingMessage)
                            .seleneFont(14, .medium)
                            .foregroundColor(SeleneTheme.ink75)
                    }
                }
                VStack(spacing: canvas.u(8)) {
                    ForEach(0..<rows, id: \.self) { _ in
                        HStack(spacing: canvas.u(12)) {
                            VStack(alignment: .leading, spacing: canvas.u(6)) {
                                RoundedRectangle(cornerRadius: canvas.u(4), style: .continuous)
                                    .fill(SeleneTheme.ink25)
                                    .frame(width: canvas.u(200), height: canvas.u(14))
                                RoundedRectangle(cornerRadius: canvas.u(4), style: .continuous)
                                    .fill(SeleneTheme.ink15)
                                    .frame(width: canvas.u(120), height: canvas.u(10))
                            }
                            Spacer()
                            Capsule()
                                .fill(SeleneTheme.ink15)
                                .frame(width: canvas.u(84), height: canvas.u(32))
                        }
                        .padding(.horizontal, canvas.u(14))
                        .padding(.vertical, canvas.u(12))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .strokeBorder(SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                        )
                        .opacity(placeholderOpacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: shimmerPhase)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loadingMessage ?? L10n.text("Loading…"))
        }
    }

    private func messageCard(
        icon: MaterialIcon,
        iconColor: Color,
        title: String,
        message: String,
        isError: Bool
    ) -> some View {
        VStack(spacing: compact ? 10 : canvas.u(14)) {
            MaterialIconView(icon, size: compact ? 24 : 34)
                .foregroundColor(iconColor)
                .accessibilityHidden(true)

            if !title.isEmpty {
                Text(title)
                    .font(compact ? .callout.weight(.semibold) : nil)
                    .modifier(SeleneOptionalFont(size: 20, weight: .semibold, active: !compact))
                    .foregroundColor(SeleneTheme.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !message.isEmpty {
                Text(message)
                    .font(compact ? .caption : nil)
                    .modifier(SeleneOptionalFont(size: 15, weight: .regular, active: !compact))
                    .foregroundColor(SeleneTheme.ink75)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: compact ? .infinity : canvas.u(460))
            }

            if primaryAction != nil || secondaryAction != nil {
                actionButtons
                    .padding(.top, compact ? 4 : canvas.u(6))
            }
        }
        .padding(.horizontal, compact ? 14 : canvas.u(28))
        .padding(.vertical, compact ? 16 : canvas.u(24))
        .frame(maxWidth: compact ? .infinity : canvas.u(540))
        .background(
            RoundedRectangle(cornerRadius: compact ? 12 : canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .fill(SeleneTheme.glassLight)
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 12 : canvas.u(SeleneTheme.cardRadius), style: .continuous)
                .strokeBorder(
                    isError ? SeleneTheme.danger.opacity(0.45) : SeleneTheme.ink15,
                    lineWidth: max(1, compact ? 1 : canvas.u(1))
                )
        )
        .padding(.horizontal, compact ? 2 : canvas.u(12))
    }

    @ViewBuilder
    private var actionButtons: some View {
        if compact {
            VStack(spacing: 8) {
                if let primaryAction {
                    compactButton(primaryAction, prominent: true)
                }
                if let secondaryAction {
                    compactButton(secondaryAction, prominent: false)
                }
            }
        } else {
            HStack(spacing: canvas.u(12)) {
                if let primaryAction {
                    SelenePillButton(
                        title: primaryAction.title,
                        icon: primaryAction.icon,
                        iconSize: 18,
                        minWidth: 136,
                        height: 44,
                        horizontalPadding: 22,
                        focused: primaryAction.focused,
                        action: primaryAction.action
                    )
                }
                if let secondaryAction {
                    SelenePillButton(
                        title: secondaryAction.title,
                        icon: secondaryAction.icon,
                        iconSize: 18,
                        minWidth: 136,
                        height: 44,
                        horizontalPadding: 22,
                        focused: secondaryAction.focused,
                        action: secondaryAction.action
                    )
                }
            }
        }
    }

    private func compactButton(_ item: SeleneAsyncStateAction, prominent: Bool) -> some View {
        Button(action: item.action) {
            HStack(spacing: 6) {
                if let icon = item.icon {
                    MaterialIconView(icon, size: 15)
                }
                Text(L10n.text(item.title, context: localization))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(prominent ? SeleneTheme.onFocus : SeleneTheme.ink)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? SeleneTheme.focus : Color.white.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : SeleneTheme.ink15, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct SeleneOptionalFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.seleneFont(size, weight)
        } else {
            content
        }
    }
}
