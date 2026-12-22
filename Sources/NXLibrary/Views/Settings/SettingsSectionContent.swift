import SwiftUI
import NXLibraryCore

struct SettingsSectionContent: View {
    let section: SettingsSection
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var artwork: ArtworkStore
    let onViewControls: () -> Void
    let onChooseLanguage: () -> Void
    let onChooseRegion: () -> Void
    let onOpenConsole: () -> Void
    let onOpenGroup: (SettingsSection) -> Void
    let onSearchSubmit: () -> Void
    let searchFieldRequest: Int
    let onActions: ([SettingsRowAction]) -> Void

    var body: some View {
        switch section {
        case .search:
            SettingsSearchSection(settings: settings, onOpenGroup: onOpenGroup,
                                  onSubmit: onSearchSubmit, fieldRequest: searchFieldRequest, onActions: onActions)
        case .changed:
            SettingsChangedSection(settings: settings, viewModel: viewModel, setup: viewModel.setup,
                                   onOpenGroup: onOpenGroup, onActions: onActions)
        case .startUp:
            SettingsStartUpSection(settings: settings, onActions: onActions, onChooseLanguage: onChooseLanguage, onChooseRegion: onChooseRegion)
        case .navigation:
            SettingsNavigationSection(settings: settings, onActions: onActions)
        case .spotlight:
            SettingsSpotlightSection(settings: settings, onActions: onActions)
        case .soundMusic:
            SettingsSoundSection(settings: settings, onActions: onActions)
        case .look:
            SettingsLookSection(viewModel: viewModel, settings: settings, onActions: onActions)
        case .apiServices:
            SettingsAPISection(viewModel: viewModel, onActions: onActions)
        case .libraryGames:
            SettingsLibraryGamesSection(viewModel: viewModel, settings: settings, onActions: onActions)
        case .games:
            SettingsGamesSection(viewModel: viewModel, settings: settings, onActions: onActions)
        case .cloudSaves:
            SettingsCloudSavesSection(viewModel: viewModel, settings: settings, onActions: onActions)
        case .controllers:
            SettingsControllersSection(settings: settings, onActions: onActions,
                                       onViewControls: onViewControls)
        case .library:
            SettingsLibrarySection(viewModel: viewModel, porting: viewModel.porting, settings: settings, onActions: onActions)
        case .sources:
            SettingsSourcesSection(viewModel: viewModel, settings: settings, onActions: onActions)
        case .storage:
            SettingsStorageSection(viewModel: viewModel, artwork: artwork, onActions: onActions)
        case .gamePort:
            SettingsGamePortSection(page: .engines, viewModel: viewModel, onActions: onActions)
        case .gamePortStorefronts:
            SettingsGamePortSection(page: .storefronts, viewModel: viewModel, onActions: onActions)
        case .gamePortStorage:
            SettingsGamePortSection(page: .storage, viewModel: viewModel, onActions: onActions)
        case .portingStorage:
            SettingsPortingStorageSection(viewModel: viewModel, onActions: onActions)
        case .engine:
            SettingsEngineSection(viewModel: viewModel, setup: viewModel.setup, settings: settings, onActions: onActions)
        case .keys:
            SettingsKeysSection(viewModel: viewModel, setup: viewModel.setup, onActions: onActions)
        case .console:
            SettingsConsoleSection(onActions: onActions, onOpenConsole: onOpenConsole)
        case .about:
            SettingsAboutSection(viewModel: viewModel, setup: viewModel.setup, onActions: onActions)
        }
    }
}

/// Selene's in-group heading: 17 SemiBold in the accent colour.
struct SettingsSubheading: View {
    @Environment(\.seleneCanvas) private var canvas
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(L10n.text(title))
            .seleneFont(17, .semibold)
            .foregroundColor(SeleneTheme.glyph)
            .padding(.top, canvas.u(18))
            .padding(.bottom, canvas.u(4))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

func seleneBytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file).locale(L10n.context.formatLocale))
}

func seleneShort(_ commit: String?) -> String {
    guard let commit, !commit.isEmpty else { return "unknown" }
    return String(commit.prefix(7))
}
