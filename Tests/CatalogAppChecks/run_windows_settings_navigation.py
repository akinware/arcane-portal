#!/usr/bin/env python3
"""Windows settings navigation across Engines & tools, Storefronts & bridge, and Windows storage.

Verifies source parity between SettingsGamePortSection's rendered rows and published
SettingsRowAction lists, then compiles and runs the real SettingsView navigation methods and
SettingsGamePortSection action builders against NXLibraryCore without opening windows.
"""
import os
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
from products import BIN


def declaration(path, signature):
    source = (ROOT / path).read_text()
    start = source.index(signature)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]


def visible_row_ids(source):
    """Extract row IDs in screen order from Selene*Row declarations in a ViewBuilder."""
    ids = []
    for match in re.finditer(r'Selene(?:Button|Value|Toggle)Row\(', source):
        start = match.end()
        depth, end = 1, start
        while depth:
            ch = source[end]
            if ch == '(':
                depth += 1
            elif ch == ')':
                depth -= 1
            end += 1
        args = source[start:end - 1].strip()
        explicit = re.search(r'\bid:\s*"([^"]+)"', args)
        if explicit:
            ids.append(explicit.group(1))
        else:
            title = re.match(r'"([^"]+)"', args)
            assert title, f'Expected explicit id or string title in row: {args[:80]}'
            ids.append(title.group(1))
    return ids


def action_row_ids(source):
    """Extract rowID literals in publication order from an actions builder."""
    return re.findall(r'rowID:\s*"([^"]+)"', source)


# 1. Static parity: routing in SettingsSectionContent and row order in SettingsGamePortSection.
section_content = (ROOT / 'Sources/NXLibrary/Views/Settings/SettingsSectionContent.swift').read_text()
for section_case, page in (
    ('case .gamePort:', 'SettingsGamePortSection(page: .engines'),
    ('case .gamePortStorefronts:', 'SettingsGamePortSection(page: .storefronts'),
    ('case .gamePortStorage:', 'SettingsGamePortSection(page: .storage'),
):
    case_start = section_content.index(section_case)
    next_case = section_content.index('case .', case_start + len(section_case))
    assert page in section_content[case_start:next_case], (
        f'{section_case} must route to {page}'
    )

gp_path = 'Sources/NXLibrary/GamePort/SettingsGamePortSection.swift'
gp_body = declaration(gp_path, '    var body: some View')
for hook in ('.onAppear', '.onChange(of: page)', '.onChange(of: actionsSignature)'):
    assert hook in gp_body, f'SettingsGamePortSection.body missing {hook}'

engines_view = '\n'.join(declaration(gp_path, sig) for sig in (
    '    private var setupSection: some View',
    '    private var enginesSection: some View',
    '    private var performanceToolsSection: some View',
    '    private var telemetrySection: some View',
))
storefronts_view = '\n'.join(declaration(gp_path, sig) for sig in (
    '    private var storefrontsSection: some View',
    '    private var bridgeAndDownloadsSection: some View',
    '    private var externalLaunchersSection: some View',
))
storage_view = declaration(gp_path, '    private var storageSection: some View')

engines_actions_src = declaration(gp_path, '    private func enginesActions(idle: Bool)')
storefronts_actions_src = declaration(gp_path, '    private func storefrontsActions(idle: Bool)')
storage_actions_src = declaration(gp_path, '    private func storageActions(idle: Bool)')

assert visible_row_ids(engines_view) == action_row_ids(engines_actions_src), (
    'Engines & tools row order differs from published actions',
    visible_row_ids(engines_view),
    action_row_ids(engines_actions_src),
)
assert visible_row_ids(storefronts_view) == action_row_ids(storefronts_actions_src), (
    'Storefronts & bridge row order differs from published actions',
    visible_row_ids(storefronts_view),
    action_row_ids(storefronts_actions_src),
)
assert visible_row_ids(storage_view) == action_row_ids(storage_actions_src), (
    'Windows storage row order differs from published actions',
    visible_row_ids(storage_view),
    action_row_ids(storage_actions_src),
)
assert 'let rowID = "gp-engine-\\(entry.id)"' in declaration(gp_path, '    private func engineRow(')
assert 'let rowID = "gp-engine-\\(entry.id)"' in engines_actions_src


# 2. Behavioral navigation check: real SettingsView navigation + real SettingsGamePortSection action builders.
host = r'''
import AppKit
import Foundation
import NXLibraryCore
import ArcanePorting

@MainActor final class SoundEffectService {
    enum Cue { case focus, key, click, error }
    static let shared = SoundEffectService()
    func play(_ cue: Cue) {}
}

typealias GamePortSettingsErrorHandler = (String, String, (() -> Void)?) -> Void

enum EpicStorefront { static let loginURL = URL(string: "https://example.invalid/epic")! }
enum GOGStorefront { static let loginURL = URL(string: "https://example.invalid/gog")! }

struct StubEngineManifest {
    let id: String
    let displayName: String
}

struct StubEngineCatalogEntry {
    let id: String
    let isInstalled: Bool
    let isDefault: Bool
    let isBundled: Bool
    let manifest: StubEngineManifest
}

struct StubInstalledEngine {
    let id: String
}

struct StubBridgeStatus {
    var overlayInstalled = false
    var isReadyToLaunch = false
}

struct StubExternalEnv {
    var hasObelisk = false
    var hasSiliconium = false
}

struct StubStorageInfo {
    var root = URL(fileURLWithPath: "/tmp/GamePort")
    var isCustom = false
}

final class StubSteamQRTool {
    var accounts: [String] = []
    func rememberedAccounts() -> [String] { accounts }
}

final class StubSteamQRDownloader {
    let tool = StubSteamQRTool()
}

final class StubGOGService {
    var onSignOut: () -> Void = {}
    func signOut() { onSignOut() }
}

struct StubGamePortPaths {
    var root = URL(fileURLWithPath: "/tmp/GamePort")
}

final class StubGamePortCore {
    let paths = StubGamePortPaths()
    let steamQRDownloader = StubSteamQRDownloader()
    let gog = StubGOGService()
}

enum StubAuthPrompt { case epic, gog }

@MainActor final class StubGamePortModel {
    let gameport = StubGamePortCore()
    var busy: String? = nil
    var engineCatalog: [StubEngineCatalogEntry] = []
    var installedEngines: [StubInstalledEngine] = []
    var gptkAccepted = false
    var x87Installed = false
    var aarchxInstalled = false
    var telemetryEnabled = true
    var epicInstalled = false
    var epicSignedIn = false
    var gogInstalled = false
    var gogSignedIn = false
    var bridgeStatus = StubBridgeStatus()
    var externalEnv = StubExternalEnv()
    var crossOverInstallation: String? = nil
    var storageInfo: StubStorageInfo? = StubStorageInfo()
    var storageOffline: URL? = nil
    var isMovingStorage = false
    var storageMoveCancelRequested = false
    var authPrompt: StubAuthPrompt? = nil
    var events: [String] = []

    func refresh() { events.append("refresh") }
    func stopAllWindowsApps() { events.append("stopAll") }
    func chooseStorageMoveDestination(onError: GamePortSettingsErrorHandler) { events.append("chooseMove") }
    func cancelStorageMove() { events.append("cancelMove") }
    func planMoveToInternalStorage(onError: GamePortSettingsErrorHandler) { events.append("moveInternal") }
    func chooseUseAnotherStorageFolder(onError: GamePortSettingsErrorHandler) { events.append("useAnother") }
    func storageMayHaveChanged() { events.append("checkAgain") }
    func useInternalStorageWithoutMoving(onError: GamePortSettingsErrorHandler) { events.append("useInternal") }
}

// ACTUAL_PAGE_ENUM
// ACTUAL_FOCUS_AREA
// ACTUAL_ARRAY_STEPPED

@MainActor final class EventLog {
    var events: [String] = []
}

@MainActor struct GamePortSectionHost {
    var page: GamePortSettingsPage
    let gp: StubGamePortModel
    let log = EventLog()
    var onActions: ([SettingsRowAction]) -> Void
    var events: [String] { log.events }

    init(page: GamePortSettingsPage, gp: StubGamePortModel, onActions: @escaping ([SettingsRowAction]) -> Void) {
        self.page = page
        self.gp = gp
        self.onActions = onActions
    }

    private var settingsErrorHandler: GamePortSettingsErrorHandler { { _, _, _ in } }
    private func runGuidedSetup() { log.events.append("setup") }
    private func setDefaultEngine(_ entry: StubEngineCatalogEntry) { log.events.append("default:\(entry.id)") }
    private func installEngine(_ manifest: StubEngineManifest) { log.events.append("install:\(manifest.id)") }
    private func importEngineManifest() { log.events.append("import") }
    private func setD3DMetalLicense(accepted: Bool) { gp.gptkAccepted = accepted; log.events.append("d3d:\(accepted)") }
    private func removeX87Sidecar() { gp.x87Installed = false; log.events.append("removeX87") }
    private func installX87Sidecar() { gp.x87Installed = true; log.events.append("installX87") }
    private func removeAArchX() { gp.aarchxInstalled = false; log.events.append("removeAArchX") }
    private func installAArchX() { gp.aarchxInstalled = true; log.events.append("installAArchX") }
    private func setTelemetryEnabled(_ enabled: Bool) { gp.telemetryEnabled = enabled; log.events.append("telemetry:\(enabled)") }
    private func installEpicLegendary() { log.events.append("installEpic") }
    private func signOutEpic() { log.events.append("signOutEpic") }
    private func installGOGTool() { log.events.append("installGOG") }
    private func probeSteamBridge(engine: StubInstalledEngine) { log.events.append("probeBridge:\(engine.id)") }
    private func handleSteamDownloadsAction() { log.events.append("steamDownloads") }
    private func openObelisk() { log.events.append("obelisk") }
    private func openSiliconium() { log.events.append("siliconium") }

    // ACTUAL_ACTIONS_SIGNATURE
    // ACTUAL_PUBLISH_ACTIONS
    // ACTUAL_ENGINES_ACTIONS
    // ACTUAL_STOREFRONTS_ACTIONS
    // ACTUAL_STORAGE_ACTIONS

    var currentSignature: String { actionsSignature }
    func publish() { publishActions() }
}

@MainActor final class SettingsNavigationHost {
    var section: SettingsSection {
        didSet {
            guard section != oldValue else { return }
            rowActions = []
            rowFocus = FocusIndex()
            rowButton = 0
            syncWindowsPage()
        }
    }
    var focusArea: SettingsFocusArea = .sidebar
    var rowFocus = FocusIndex()
    var rowButton = 0
    var rowActions: [SettingsRowAction] = []
    var searchFieldRequest = 0
    var gpSection: GamePortSectionHost

    init(initialSection: SettingsSection, gp: StubGamePortModel) {
        self.section = initialSection
        self.gpSection = GamePortSectionHost(page: .engines, gp: gp) { _ in }
        self.gpSection.onActions = { [weak self] actions in
            self?.updateActions(actions)
        }
        syncWindowsPage()
    }

    func syncWindowsPage() {
        switch section {
        case .gamePort:
            gpSection.page = .engines
            gpSection.publish()
        case .gamePortStorefronts:
            gpSection.page = .storefronts
            gpSection.publish()
        case .gamePortStorage:
            gpSection.page = .storage
            gpSection.publish()
        default:
            break
        }
    }

    func pressFocused() {
        guard focusArea == .rows, let row = focusedRow, row.isEnabled else { return }
        row.press(button: rowButton)
    }

    // ACTUAL_FOCUSED_ROW
    // ACTUAL_UPDATE_ACTIONS
    // ACTUAL_OPEN_GROUP
    // ACTUAL_ENTER_SECTION
    // ACTUAL_ENTER_ROWS
    // ACTUAL_LEAVE_ROWS
    // ACTUAL_CAN_RESET
    // ACTUAL_MOVE_FOCUS
    // ACTUAL_MOVE_SIDEWAYS

    func step(_ delta: Int) { moveFocus(by: delta) }
    func sideways(_ delta: Int) { moveSideways(delta) }
    func open(_ group: SettingsSection) { openGroup(group) }
    func enter() { enterSection() }
    func leave() { leaveRows() }
    var currentRow: SettingsRowAction? { focusedRow }
    var resettable: Bool { canResetSection }
}

@main struct Check {
    @MainActor static func main() {
        let gp = StubGamePortModel()
        gp.engineCatalog = [
            .init(
                id: "powerkit-26",
                isInstalled: true,
                isDefault: true,
                isBundled: true,
                manifest: .init(id: "powerkit-26", displayName: "PowerKit 26")
            ),
            .init(
                id: "wine-crossover",
                isInstalled: true,
                isDefault: false,
                isBundled: true,
                manifest: .init(id: "wine-crossover", displayName: "CrossOver Wine")
            ),
        ]
        gp.installedEngines = [.init(id: "powerkit-26"), .init(id: "wine-crossover")]

        // 1. Sidebar stepping crosses all three Windows sections in exact order, forward and back.
        let nav = SettingsNavigationHost(initialSection: .storage, gp: gp)
        nav.step(1)
        precondition(nav.section == .gamePort && nav.gpSection.page == .engines && !nav.resettable)
        precondition(nav.rowActions.map(\.id) == [
            "gp-setup", "gp-engine-powerkit-26", "gp-engine-wine-crossover",
            "gp-import-engine", "gp-d3dmetal", "gp-x87", "gp-aarchx", "gp-telemetry"
        ])

        nav.step(1)
        precondition(nav.section == .gamePortStorefronts && nav.gpSection.page == .storefronts && !nav.resettable)
        precondition(nav.rowActions.map(\.id) == [
            "gp-epic", "gp-gog", "gp-bridge", "gp-stop-all",
            "gp-steam-downloads", "gp-obelisk", "gp-siliconium", "gp-crossover"
        ])

        nav.step(1)
        precondition(nav.section == .gamePortStorage && nav.gpSection.page == .storage && !nav.resettable)
        precondition(nav.rowActions.map(\.id) == ["gp-storage-move", "gp-storage"])

        nav.step(1)
        precondition(nav.section == .engine && nav.rowActions.isEmpty)
        nav.step(-1)
        precondition(nav.section == .gamePortStorage && nav.rowActions.count == 2)
        nav.step(-1)
        precondition(nav.section == .gamePortStorefronts && nav.rowActions.count == 8)
        nav.step(-1)
        precondition(nav.section == .gamePort && nav.rowActions.count == 8)

        // 2. Engines & tools: enter rows, use two-button engine row, cycle D3DMetal & Telemetry, leave to sidebar.
        nav.sideways(1)
        precondition(nav.focusArea == .rows && nav.currentRow?.id == "gp-setup")
        nav.step(2)
        precondition(nav.currentRow?.id == "gp-engine-wine-crossover" && nav.currentRow?.buttonCount == 2)
        nav.sideways(1)
        precondition(nav.rowButton == 1)
        nav.pressFocused()
        precondition(nav.gpSection.events.last == "default:wine-crossover")
        nav.sideways(-1)
        precondition(nav.rowButton == 0 && nav.focusArea == .rows)
        nav.pressFocused()
        precondition(nav.gpSection.events.last == "install:wine-crossover")
        nav.sideways(-1)
        precondition(nav.focusArea == .sidebar, "Left from button 0 returns focus to the sidebar")

        nav.enter()
        nav.step(2) // gp-d3dmetal (index 4 from index 2)
        precondition(nav.currentRow?.id == "gp-d3dmetal")
        nav.sideways(1)
        precondition(gp.gptkAccepted && nav.focusArea == .rows, "Right cycles D3DMetal on")
        nav.sideways(-1)
        precondition(!gp.gptkAccepted && nav.focusArea == .rows, "Left cycles D3DMetal off without leaving rows")

        nav.step(3) // gp-telemetry (index 7)
        precondition(nav.currentRow?.id == "gp-telemetry")
        nav.sideways(-1)
        precondition(!gp.telemetryEnabled && nav.focusArea == .rows, "Left cycles Telemetry off")
        nav.sideways(1)
        precondition(gp.telemetryEnabled && nav.focusArea == .rows, "Right cycles Telemetry on")
        nav.leave()
        precondition(nav.focusArea == .sidebar)

        // 3. Storefronts & bridge: step across all 8 controls and verify row focus & actions.
        nav.step(1)
        precondition(nav.section == .gamePortStorefronts && nav.rowFocus.index == 0)
        nav.enter()
        for expected in [
            "gp-epic", "gp-gog", "gp-bridge", "gp-stop-all",
            "gp-steam-downloads", "gp-obelisk", "gp-siliconium", "gp-crossover"
        ] {
            precondition(nav.currentRow?.id == expected, "Expected storefront row \(expected)")
            if expected == "gp-stop-all" {
                nav.pressFocused()
                precondition(gp.events.last == "stopAll")
            }
            if expected != "gp-crossover" { nav.step(1) }
        }
        nav.sideways(-1)
        precondition(nav.focusArea == .sidebar)

        // 4. Windows storage: dynamic rows update actionsSignature and keep focus valid when states change.
        nav.step(1)
        precondition(nav.section == .gamePortStorage)
        let defaultSig = nav.gpSection.currentSignature
        nav.enter()
        nav.step(1)
        precondition(nav.currentRow?.id == "gp-storage")

        gp.storageInfo?.isCustom = true
        gp.isMovingStorage = true
        precondition(nav.gpSection.currentSignature != defaultSig)
        nav.gpSection.publish()
        precondition(nav.rowActions.map(\.id) == [
            "gp-storage-move", "gp-storage-move-progress", "gp-storage-move-internal",
            "gp-storage", "gp-storage-internal"
        ])
        precondition(nav.currentRow?.id == "gp-storage", "Focus stays on gp-storage when conditional rows appear above it")

        gp.isMovingStorage = false
        gp.storageOffline = URL(fileURLWithPath: "/Volumes/OfflineSSD/GamePort")
        nav.gpSection.publish()
        precondition(nav.rowActions.map(\.id) == [
            "gp-storage-move", "gp-storage", "gp-storage-offline", "gp-storage-internal"
        ])
        precondition(nav.currentRow?.id == "gp-storage")

        gp.storageInfo = nil
        gp.storageOffline = nil
        nav.gpSection.publish()
        precondition(nav.rowActions.map(\.id) == ["gp-storage-move", "gp-storage"])
        precondition(nav.currentRow?.id == "gp-storage")
        gp.storageInfo = StubStorageInfo()
        nav.leave()

        // 5. Settings Search and Settings Changed jump directly to each Windows section with matching rows.
        for (query, id, expectedSection) in [
            ("D3DMetal", "gp-d3dmetal", SettingsSection.gamePort),
            ("CrossOver", "gp-crossover", SettingsSection.gamePortStorefronts),
            ("APFS", "gp-storage-move", SettingsSection.gamePortStorage),
        ] {
            guard let hit = SettingsCatalog.search(query).first(where: { $0.id == id }) else {
                fatalError("Missing catalog search hit for \(query)")
            }
            precondition(hit.group == expectedSection)
            nav.open(hit.group)
            precondition(nav.section == expectedSection && nav.focusArea == .sidebar)
            precondition(nav.rowActions.contains { $0.id == id }, "Opened section must expose \(id)")
        }

        let external = SettingsCatalog.windowsExternalChanges(
            hasCustomStorage: true, gptkAccepted: true, telemetryEnabled: false
        )
        let changed = SettingsCatalog.changed(in: AppSettings(), externalChanges: external)
        precondition(Set(changed.map(\.id)) == ["gp-storage-move", "gp-d3dmetal", "gp-telemetry"])
        for row in changed {
            nav.open(row.group)
            precondition(nav.rowActions.contains { $0.id == row.id }, "Changed jump must expose \(row.id)")
        }

        print("Windows settings navigation across Engines & tools, Storefronts & bridge, and Windows storage: PASS")
    }
}
'''

settings_view = 'Sources/NXLibrary/Views/Settings/SettingsView.swift'
host = host.replace('// ACTUAL_PAGE_ENUM', declaration(gp_path, 'enum GamePortSettingsPage: Equatable'))
host = host.replace('// ACTUAL_FOCUS_AREA', declaration(settings_view, 'enum SettingsFocusArea'))
host = host.replace('// ACTUAL_ARRAY_STEPPED', declaration(
    'Sources/NXLibrary/Views/Components/SeleneSettingsRow.swift', 'extension Array where Element: Equatable'))
host = host.replace('// ACTUAL_ACTIONS_SIGNATURE', declaration(gp_path, '    private var actionsSignature: String'))
host = host.replace('// ACTUAL_PUBLISH_ACTIONS', declaration(gp_path, '    private func publishActions()'))
host = host.replace('// ACTUAL_ENGINES_ACTIONS', engines_actions_src)
host = host.replace('// ACTUAL_STOREFRONTS_ACTIONS', storefronts_actions_src)
host = host.replace('// ACTUAL_STORAGE_ACTIONS', storage_actions_src)
host = host.replace('// ACTUAL_FOCUSED_ROW', declaration(settings_view, '    private var focusedRow: SettingsRowAction?'))
host = host.replace('// ACTUAL_UPDATE_ACTIONS', declaration(settings_view, '    private func updateActions('))
host = host.replace('// ACTUAL_OPEN_GROUP', declaration(settings_view, '    private func openGroup('))
host = host.replace('// ACTUAL_ENTER_SECTION', declaration(settings_view, '    private func enterSection()'))
host = host.replace('// ACTUAL_ENTER_ROWS', declaration(settings_view, '    private func enterRows()'))
host = host.replace('// ACTUAL_LEAVE_ROWS', declaration(settings_view, '    private func leaveRows()'))
host = host.replace('// ACTUAL_CAN_RESET', declaration(settings_view, '    private var canResetSection: Bool'))
host = host.replace('// ACTUAL_MOVE_FOCUS', declaration(settings_view, '    private func moveFocus('))
host = host.replace('// ACTUAL_MOVE_SIDEWAYS', declaration(settings_view, '    private func moveSideways('))

with tempfile.TemporaryDirectory(prefix='arcane-windows-settings-nav-') as folder:
    scratch = Path(folder)
    swift = scratch / 'check.swift'
    swift.write_text(host)
    executable = scratch / 'check'
    subprocess.run(
        ['xcrun', 'swiftc', '-parse-as-library', '-I', str(BIN), str(swift),
         str(BIN / 'NXLibraryCore.o'), str(BIN / 'ArcanePorting.o'), '-o', str(executable)],
        cwd=ROOT,
        check=True,
    )
    subprocess.run(
        [str(executable)],
        cwd=ROOT,
        check=True,
        env=dict(os.environ, PACKAGE_RESOURCE_BUNDLE_PATH=str(BIN)),
    )
