import SwiftUI
import NXLibraryCore

/// Search: a Selene pill field over `SettingsCatalog.search`; picking a result opens its group.
struct SettingsSearchSection: View {
    @ObservedObject var settings: AppSettingsStore
    let onOpenGroup: (SettingsSection) -> Void
    let onSubmit: () -> Void
    /// Bumped when the player opens the field (A or Right from the sidebar). Selecting Search never
    /// takes the keys by itself: Up/Down keep moving through the sidebar.
    let fieldRequest: Int
    let onActions: ([SettingsRowAction]) -> Void
    @Environment(\.seleneCanvas) private var canvas

    @State private var query = ""
    @FocusState private var fieldFocused: Bool

    private var results: [SettingDescriptor] { SettingsCatalog.search(query) }

    var body: some View {
        VStack(alignment: .leading, spacing: canvas.u(8)) {
            TextField(L10n.text("Search settings"), text: $query)
                .textFieldStyle(.plain)
                .seleneFont(19)
                .foregroundColor(SeleneTheme.ink)
                .focused($fieldFocused)
                .onSubmit {
                    fieldFocused = false
                    onSubmit()
                }
                .padding(.leading, canvas.u(26))
                .padding(.top, canvas.u(11))
                .padding(.trailing, canvas.u(26))
                .padding(.bottom, canvas.u(13))
                .background(RoundedRectangle(cornerRadius: canvas.u(22), style: .continuous)
                    .fill(SeleneTheme.glass))
                .overlay(RoundedRectangle(cornerRadius: canvas.u(22), style: .continuous)
                    .strokeBorder(fieldFocused ? SeleneTheme.focus : SeleneTheme.ink15,
                                  lineWidth: max(1, canvas.u(2))))
                .padding(.bottom, canvas.u(8))

            if !query.isEmpty && results.isEmpty {
                Text(L10n.text("No settings match."))
                    .seleneFont(19)
                    .foregroundColor(SeleneTheme.ink60)
            }
            SettingsDescriptorList(rows: results, onOpenGroup: onOpenGroup)
        }
        .onAppear(perform: publishActions)
        .onDisappear {
            SeleneAnnouncer.shared.cancel(key: "search.settings")
            SeleneAnnouncer.shared.reset(key: "search.settings")
        }
        .onChange(of: fieldRequest) { fieldFocused = true }
        .onChange(of: query) {
            publishActions()
            announceSearchResults()
        }
    }

    private func publishActions() {
        onActions(SettingsDescriptorList.actions(results, onOpenGroup: onOpenGroup))
    }

    private func announceSearchResults() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            SeleneAnnouncer.shared.cancel(key: "search.settings")
            SeleneAnnouncer.shared.reset(key: "search.settings")
            return
        }
        let count = results.count
        let message = count == 0 ? L10n.text("No settings match.") : L10n.count("%lld settings found.", count)
        SeleneAnnouncer.shared.announce(
            message,
            priority: .low,
            key: "search.settings",
            debounce: SeleneAnnouncer.searchDebounce
        )
    }
}

/// Changed: every row whose value differs from the default.
struct SettingsChangedSection: View {
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var viewModel: AppViewModel
    /// The engine folder (`SetupModel`), so the Changed list follows it.
    @ObservedObject var setup: SetupModel
    @ObservedObject private var controller = GameControllerService.shared
    @ObservedObject private var gp = GamePortConsoleModel.shared
    let onOpenGroup: (SettingsSection) -> Void
    let onActions: ([SettingsRowAction]) -> Void
    @Environment(\.seleneCanvas) private var canvas

    private var rows: [SettingDescriptor] {
        var external = Set<String>()
        if viewModel.iconAppearanceMode != .auto { external.insert("iconAppearance") }
        if abs(controller.deadzone - 0.35) > 0.001 { external.insert("controllerDeadzone") }
        if viewModel.porting.gameFilesFolder != nil { external.insert("gameFolder") }
        let root = URL(fileURLWithPath: viewModel.defaultInstallPath)
        if viewModel.libraryFolder?.standardizedFileURL != root.appendingPathComponent("Applications").standardizedFileURL {
            external.insert("libraryFolder")
        }
        if URL(fileURLWithPath: setup.nxnativePath).standardizedFileURL != root.appendingPathComponent("nxnative").standardizedFileURL {
            external.insert("engineFolder")
        }
        external.formUnion(SettingsCatalog.windowsExternalChanges(
            hasCustomStorage: gp.storageInfo.isCustom || gp.storageOffline != nil,
            gptkAccepted: gp.gptkAccepted,
            telemetryEnabled: gp.telemetryEnabled
        ))
        return SettingsCatalog.changed(in: settings.settings, externalChanges: external)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: canvas.u(8)) {
            if rows.isEmpty {
                Text(L10n.text("Nothing changed yet."))
                    .seleneFont(19)
                    .foregroundColor(SeleneTheme.ink60)
            }
            SettingsDescriptorList(rows: rows, onOpenGroup: onOpenGroup)
        }
        .onAppear(perform: publishActions)
        .onChange(of: rows.map(\.id)) { publishActions() }
    }

    private func publishActions() {
        onActions(SettingsDescriptorList.actions(rows, onOpenGroup: onOpenGroup))
    }
}

/// Catalog rows with their group as a chip; A or a click opens the group.
struct SettingsDescriptorList: View {
    let rows: [SettingDescriptor]
    let onOpenGroup: (SettingsSection) -> Void
    @Environment(\.seleneCanvas) private var canvas

    static func title(_ row: SettingDescriptor) -> String { "\(row.group.place) · \(L10n.text(row.title))" }

    static func actions(_ rows: [SettingDescriptor],
                        onOpenGroup: @escaping (SettingsSection) -> Void) -> [SettingsRowAction] {
        rows.map { row in
            SettingsRowAction(id: row.id, title: title(row), rowID: row.id) { onOpenGroup(row.group) }
        }
    }

    var body: some View {
        VStack(spacing: canvas.u(8)) {
            ForEach(rows) { row in
                SeleneActionButton(
                    accessibilityLabel: [Self.title(row), L10n.text(row.about)].filter { !$0.isEmpty }.joined(separator: ". "),
                    action: { onOpenGroup(row.group) }
                ) {
                    SeleneRow(Self.title(row), id: row.id, subtitle: row.about) {
                        MaterialIconView(.chevron, size: 24)
                            .foregroundColor(SeleneTheme.ink60)
                    }
                }
            }
        }
    }
}
