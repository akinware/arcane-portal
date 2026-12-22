import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI
import UniformTypeIdentifiers

/// Which focused page inside the `Windows (GamePort)` Settings group to render.
enum GamePortSettingsPage: Equatable {
    case engines
    case storefronts
    case storage
}

/// Native Selene Settings sections for `Windows (GamePort)` inside Arcane's Settings sidebar.
@MainActor
struct SettingsGamePortSection: View {
    let page: GamePortSettingsPage
    @ObservedObject var viewModel: AppViewModel
    var gp = GamePortConsoleModel.shared
    let onActions: ([SettingsRowAction]) -> Void
    @Environment(\.seleneFocusedRowID) private var focusedRowID
    @Environment(\.seleneFocusedButton) private var focusedButton

    private var steamDownloadAccountSummary: String {
        let tool = gp.gameport.steamQRDownloader.tool
        if let account = tool.rememberedAccounts().first {
            return L10n.format("Signed in as %@", [account])
        }
        return tool.isInstalled
            ? L10n.text("Ready (QR sign-in on first download)")
            : L10n.text("Installs on first download")
    }

    var body: some View {
        VStack(spacing: 9) {
            switch page {
            case .engines:
                setupSection
                enginesSection
                performanceToolsSection
                telemetrySection
            case .storefronts:
                storefrontsSection
                bridgeAndDownloadsSection
                externalLaunchersSection
            case .storage:
                storageSection
            }
        }
        .onAppear {
            gp.refresh()
            publishActions()
        }
        .onChange(of: page) { _, _ in publishActions() }
        .onChange(of: actionsSignature) { _, _ in publishActions() }
    }

    @ViewBuilder
    private var setupSection: some View {
        SeleneButtonRow(
            "1-Click Guided Setup",
            id: "gp-setup",
            subtitle: gp.installedEngines.isEmpty || gp.steamBase == nil
                ? L10n.text("Installs the default Windows engine and prepares the shared Steam base.")
                : L10n.format("Ready · %lld engine(s) installed, Steam base ready.", [Int64(gp.installedEngines.count)]),
            buttonTitle: gp.busy != nil ? "Working…" : "Run Setup"
        ) {
            runGuidedSetup()
        }.disabled(gp.busy != nil)
    }

    @ViewBuilder
    private var storageSection: some View {
        SettingsSubheading("Storage & External APFS SSD")
        SeleneValueRow(
            "GamePort data folder",
            id: "gp-storage-move",
            subtitle: storageSubtitle,
            value: gp.storageInfo?.root.path ?? gp.gameport.paths.root.path,
            actionTitle: "Move to Another Drive…"
        ) {
            gp.chooseStorageMoveDestination(onError: settingsErrorHandler)
        }.disabled(gp.busy != nil)

        if gp.isMovingStorage {
            SeleneButtonRow(
                gp.storageMoveProgressTitle,
                id: "gp-storage-move-progress",
                subtitle: gp.storageMoveProgressSubtitle,
                verbatimTitle: true,
                buttonTitle: gp.storageMoveCancelRequested ? "Cancelling…" : "Cancel"
            ) {
                gp.cancelStorageMove()
            }.disabled(gp.storageMoveCancelRequested)
        }

        if (gp.storageInfo?.isCustom ?? false) && gp.storageOffline == nil {
            SeleneButtonRow(
                "Move Back to Internal SSD",
                id: "gp-storage-move-internal",
                subtitle: L10n.text("Moves your games, engines and Windows copies back to ~/Library/Application Support/GamePort."),
                buttonTitle: "Move Back to Internal SSD"
            ) {
                gp.planMoveToInternalStorage(onError: settingsErrorHandler)
            }.disabled(gp.busy != nil)
        }

        SeleneButtonRow(
            "Use Another Folder…",
            id: "gp-storage",
            subtitle: L10n.text("Switches to another GamePort folder without moving anything."),
            buttonTitle: "Use Another Folder…"
        ) {
            gp.chooseUseAnotherStorageFolder(onError: settingsErrorHandler)
        }.disabled(gp.busy != nil)

        if let offline = gp.storageOffline {
            SeleneButtonRow(
                "Drive not connected",
                id: "gp-storage-offline",
                subtitle: L10n.format("Your chosen folder %@ is on a drive that is not connected. GamePort uses the internal folder until you connect it, then switches back by itself.", [offline.path]),
                buttonTitle: "Check Again"
            ) {
                gp.storageMayHaveChanged()
            }.disabled(gp.busy != nil)
        }

        if (gp.storageInfo?.isCustom ?? false) || gp.storageOffline != nil {
            SeleneButtonRow(
                "Use the internal SSD again",
                id: "gp-storage-internal",
                subtitle: L10n.text("GamePort goes back to ~/Library/Application Support/GamePort. Nothing is moved or deleted: games on the drive stay there and come back if you choose the drive again."),
                buttonTitle: "Use Internal"
            ) {
                gp.useInternalStorageWithoutMoving(onError: settingsErrorHandler)
            }.disabled(gp.busy != nil)
        }
    }

    @ViewBuilder
    private var enginesSection: some View {
        SettingsSubheading("Windows Engines (SHA-256 Verified)")
        ForEach(gp.engineCatalog) { entry in
            engineRow(for: entry)
        }

        SeleneButtonRow(
            "Import engine manifest…",
            id: "gp-import-engine",
            subtitle: L10n.text("Install a custom CrossOver, WineHQ, or ARM64/FEX JSON manifest."),
            buttonTitle: "Import"
        ) {
            importEngineManifest()
        }.disabled(gp.busy != nil)
    }

    private func engineRow(for entry: EngineCatalogEntry) -> some View {
        let rowID = "gp-engine-\(entry.id)"
        let rowFocused = focusedRowID == rowID
        let status = [
            entry.isInstalled ? L10n.text("Installed") : L10n.text("Available"),
            entry.isDefault ? L10n.text("Default") : nil,
            entry.manifest.arch.label,
            "~\(entry.manifest.downloadSizeLabel)",
        ].compactMap { $0 }.joined(separator: " · ")

        let canInstall = entry.isBundled
        let canSetDefault = entry.isInstalled && !entry.isDefault
        let hasBoth = canInstall && canSetDefault

        return SeleneRow(entry.manifest.displayName, id: rowID, subtitle: status, verbatimTitle: true) {
            HStack(spacing: 10) {
                if canInstall {
                    let focused = hasBoth && gp.busy == nil && rowFocused && focusedButton == 0
                    Button(entry.isInstalled ? L10n.text("Reinstall") : L10n.text("Install")) {
                        installEngine(entry.manifest)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(15, .semibold)
                    .foregroundColor(gp.busy == nil ? SeleneTheme.glyph : SeleneTheme.ink60)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .overlay {
                        Capsule()
                            .strokeBorder(SeleneTheme.focus, lineWidth: 2)
                            .opacity(focused ? 1 : 0)
                    }
                    .animation(SeleneTheme.focusIn, value: focused)
                    .disabled(gp.busy != nil)
                }
                if canSetDefault {
                    let focused = hasBoth && gp.busy == nil && rowFocused && focusedButton == 1
                    Button(L10n.text("Set Default")) {
                        setDefaultEngine(entry)
                    }
                    .buttonStyle(.plain)
                    .seleneFont(15, .semibold)
                    .foregroundColor(gp.busy == nil ? SeleneTheme.glyph : SeleneTheme.ink60)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .overlay {
                        Capsule()
                            .strokeBorder(SeleneTheme.focus, lineWidth: 2)
                            .opacity(focused ? 1 : 0)
                    }
                    .animation(SeleneTheme.focusIn, value: focused)
                    .disabled(gp.busy != nil)
                }
            }
        }
    }

    @ViewBuilder
    private var performanceToolsSection: some View {
        SettingsSubheading("Apple D3DMetal & Performance Tools")
        SeleneToggleRow(
            "Apple D3DMetal Licence (DirectX 12)",
            subtitle: "Required to use Apple's Game Porting Toolkit D3DMetal renderer for DirectX 12 games.",
            info: "D3DMetal belongs to Apple and allows non-commercial evaluation on Apple hardware.",
            isOn: Binding(
                get: { gp.gptkAccepted },
                set: { setD3DMetalLicense(accepted: $0) }
            )
        )

        SeleneButtonRow(
            "x87sidecar (Rosetta x87 JIT · 182 KB, MIT)",
            id: "gp-x87",
            subtitle: gp.x87Installed
                ? L10n.format("Installed (%@) — accelerates 32-bit/DX9 games under Rosetta.", [gp.x87Version ?? L10n.text("ready")])
                : L10n.text("Not installed."),
            buttonTitle: gp.x87Installed ? "Remove" : "Install"
        ) {
            if gp.x87Installed {
                removeX87Sidecar()
            } else {
                installX87Sidecar()
            }
        }.disabled(gp.busy != nil)

        SeleneButtonRow(
            "AArchX (No-Rosetta Runner · 7.7 MB, LGPL-2.1)",
            id: "gp-aarchx",
            subtitle: gp.aarchxInstalled
                ? L10n.format("Installed (%@) — experimental macOS 26+ runner.", [gp.aarchxVersion ?? L10n.text("ready")])
                : L10n.text("Not installed."),
            buttonTitle: gp.aarchxInstalled ? "Remove" : "Install"
        ) {
            if gp.aarchxInstalled {
                removeAArchX()
            } else {
                installAArchX()
            }
        }.disabled(gp.busy != nil)
    }

    @ViewBuilder
    private var externalLaunchersSection: some View {
        SettingsSubheading("External Launchers Detected")
        SeleneValueRow(
            "Obelisk",
            id: "gp-obelisk",
            subtitle: "Optional Linux anti-cheat runner (Rocket League, Elden Ring online).",
            value: gp.externalEnv.hasObelisk ? L10n.text("Installed") : L10n.text("Not installed"),
            actionTitle: gp.externalEnv.hasObelisk ? "Open" : "Website"
        ) {
            openObelisk()
        }

        SeleneValueRow(
            "Siliconium",
            id: "gp-siliconium",
            subtitle: "Optional dedicated classic Call of Duty / Plutonium / IW4X app.",
            value: gp.externalEnv.hasSiliconium ? L10n.text("Installed") : L10n.text("Not installed"),
            actionTitle: gp.externalEnv.hasSiliconium ? "Open" : "Website"
        ) {
            openSiliconium()
        }

        SeleneValueRow(
            "CrossOver (0 MB System Engine)",
            id: "gp-crossover",
            subtitle: gp.crossOverInstallation != nil
                ? L10n.format("Detected CrossOver %@ · %lld 1-click bottle game(s).", [gp.crossOverInstallation?.version ?? "", Int64(gp.crossOverGames.count)])
                : L10n.text("Optional: if installed in /Applications, GamePort uses CrossOver directly with 0 MB engine download."),
            value: gp.crossOverInstallation != nil
                ? L10n.format("Connected (%lld)", [Int64(gp.crossOverGames.count)])
                : L10n.text("Not installed"),
            actionTitle: "Refresh"
        ) {
            gp.refresh()
        }
    }

    @ViewBuilder
    private var storefrontsSection: some View {
        SettingsSubheading("Epic Games, GOG & Heroic (Zero Store Launcher)")
        SeleneValueRow(
            L10n.format("Epic Games (legendary %@)", [EpicStorefront.version]),
            id: "gp-epic",
            subtitle: gp.epicSignedIn
                ? (gp.epicAccount.map { L10n.format("Connected as %@ · %lld Windows titles available.", [$0, Int64(gp.epicLibrary.count)]) }
                   ?? L10n.format("Connected · %lld Windows titles available.", [Int64(gp.epicLibrary.count)]))
                : L10n.text("Native arm64 downloader & launcher — runs straight on CrossOver.app or PowerKit with zero Epic Launcher in RAM."),
            verbatimTitle: true,
            value: gp.epicInstalled ? (gp.epicSignedIn ? L10n.text("Connected") : L10n.text("Installed")) : L10n.text("Not Installed"),
            actionTitle: gp.epicInstalled ? (gp.epicSignedIn ? "Sign Out" : "Sign In") : "Install"
        ) {
            if !gp.epicInstalled {
                installEpicLegendary()
            } else if !gp.epicSignedIn {
                NSWorkspace.shared.open(EpicStorefront.loginURL)
                gp.authPrompt = .epic
            } else {
                signOutEpic()
            }
        }

        SeleneValueRow(
            L10n.format("GOG (gogdl %@ · DRM-Free)", [GOGStorefront.version]),
            id: "gp-gog",
            subtitle: L10n.text("Native arm64 DRM-free GOG downloader — launches directly with zero GOG Galaxy."),
            verbatimTitle: true,
            value: gp.gogInstalled ? (gp.gogSignedIn ? L10n.text("Connected") : L10n.text("Installed")) : L10n.text("Not Installed"),
            actionTitle: gp.gogInstalled ? (gp.gogSignedIn ? "Sign Out" : "Sign In") : "Install"
        ) {
            if !gp.gogInstalled {
                installGOGTool()
            } else if !gp.gogSignedIn {
                NSWorkspace.shared.open(GOGStorefront.loginURL)
                gp.authPrompt = .gog
            } else {
                gp.gameport.gog.signOut()
                gp.refresh()
            }
        }
    }

    @ViewBuilder
    private var bridgeAndDownloadsSection: some View {
        SettingsSubheading("GamePort Steam Bridge (Zero Windows Steam)")
        SeleneValueRow(
            "Clean-Room Mac Steam Bridge",
            id: "gp-bridge",
            subtitle: gp.bridgeStatus.readinessSummary,
            value: gp.bridgeStatus.isReadyToLaunch
                ? L10n.text("Ready")
                : (gp.bridgeStatus.overlayInstalled ? L10n.text("Needs Mac Steam") : L10n.text("Not Built")),
            actionTitle: gp.bridgeStatus.overlayInstalled && !gp.installedEngines.isEmpty ? "Self-Test" : "Refresh"
        ) {
            if gp.bridgeStatus.overlayInstalled, let engine = gp.installedEngines.first {
                probeSteamBridge(engine: engine)
            } else {
                gp.refresh()
            }
        }

        SeleneValueRow(
            "Stop All Windows Apps",
            id: "gp-stop-all",
            subtitle: "Quits Windows Steam, games and any Wine processes still running in the background, in every profile and CrossOver bottle.",
            value: "",
            actionTitle: "Stop All"
        ) {
            gp.stopAllWindowsApps()
        }

        SeleneValueRow(
            L10n.format("In-App Steam Downloads (DepotDownloader %@)", [DepotDownloaderTool.version]),
            id: "gp-steam-downloads",
            subtitle: L10n.text("Downloads Windows Steam games inside Arcane Portal. Sign in once with the Steam Mobile App QR code — no password, no Windows Steam."),
            verbatimTitle: true,
            value: steamDownloadAccountSummary,
            actionTitle: gp.gameport.steamQRDownloader.tool.rememberedAccounts().isEmpty ? "Refresh" : "Sign Out"
        ) {
            handleSteamDownloadsAction()
        }
    }

    @ViewBuilder
    private var telemetrySection: some View {
        SettingsSubheading("Community Compatibility Sharing")
        SeleneToggleRow(
            "Share anonymous RAM-tier FPS results",
            subtitle: "Sends anonymous chip, RAM tier, renderer, and FPS verdicts — never Steam ID, username, or paths.",
            info: "Helps GamePort recommend the fastest renderer for M1–M5 Macs.",
            isOn: Binding(
                get: { gp.telemetryEnabled },
                set: { setTelemetryEnabled($0) }
            )
        )
    }

    private func openObelisk() {
        if let app = gp.externalEnv.obeliskApp {
            NSWorkspace.shared.open(app)
        } else if let url = URL(string: ExternalEnvironment.obeliskWebsite) {
            NSWorkspace.shared.open(url)
        }
    }

    private func openSiliconium() {
        if let app = gp.externalEnv.siliconiumApp {
            NSWorkspace.shared.open(app)
        } else if let url = URL(string: ExternalEnvironment.siliconiumWebsite) {
            NSWorkspace.shared.open(url)
        }
    }

    private func handleSteamDownloadsAction() {
        if gp.gameport.steamQRDownloader.tool.rememberedAccounts().isEmpty {
            gp.refresh()
        } else {
            gp.signOutSteamDownloads()
        }
    }

    /// "Samsung T7 · APFS · 812 GB free", and why a drive that is not APFS works less well.
    private var storageSubtitle: String {
        guard let info = gp.storageInfo else { return "Checking storage…" }
        let line = "\(info.volumeName) · \(info.filesystem) · \(info.freeSpaceLabel)"
        return info.warning.map { line + "\n" + $0 } ?? line
    }

    /// Combined state key so `publishActions()` republishes whenever any control on the current page changes.
    private var actionsSignature: String {
        switch page {
        case .engines:
            let engines = gp.engineCatalog.map { "\($0.id):\($0.isInstalled):\($0.isDefault):\($0.isBundled)" }.joined(separator: ",")
            return [
                gp.busy ?? "",
                engines,
                String(gp.installedEngines.count),
                String(gp.gptkAccepted),
                String(gp.x87Installed),
                String(gp.aarchxInstalled),
                String(gp.telemetryEnabled),
            ].joined(separator: "|")
        case .storefronts:
            let steamAccounts = gp.gameport.steamQRDownloader.tool.rememberedAccounts().joined(separator: ",")
            return [
                gp.busy ?? "",
                String(gp.installedEngines.count),
                String(gp.epicInstalled),
                String(gp.epicSignedIn),
                String(gp.gogInstalled),
                String(gp.gogSignedIn),
                String(gp.bridgeStatus.overlayInstalled),
                String(gp.bridgeStatus.isReadyToLaunch),
                steamAccounts,
                String(gp.externalEnv.hasObelisk),
                String(gp.externalEnv.hasSiliconium),
                String(gp.crossOverInstallation != nil),
            ].joined(separator: "|")
        case .storage:
            return [
                gp.busy ?? "",
                gp.storageInfo?.root.path ?? gp.gameport.paths.root.path,
                String(gp.storageInfo?.isCustom ?? false),
                gp.storageOffline?.path ?? "",
                String(gp.isMovingStorage),
                String(gp.storageMoveCancelRequested),
            ].joined(separator: "|")
        }
    }

    private func publishActions() {
        let idle = gp.busy == nil
        switch page {
        case .engines:
            onActions(enginesActions(idle: idle))
        case .storefronts:
            onActions(storefrontsActions(idle: idle))
        case .storage:
            onActions(storageActions(idle: idle))
        }
    }

    private func enginesActions(idle: Bool) -> [SettingsRowAction] {
        var actions: [SettingsRowAction] = [
            .init(id: "gp-setup", title: "1-Click Guided Setup", rowID: "gp-setup", isEnabled: idle) {
                runGuidedSetup()
            },
        ]

        for entry in gp.engineCatalog {
            let rowID = "gp-engine-\(entry.id)"
            let canInstall = entry.isBundled
            let canSetDefault = entry.isInstalled && !entry.isDefault
            if canInstall && canSetDefault {
                let m = entry.manifest
                actions.append(.init(
                    id: rowID,
                    title: m.displayName,
                    rowID: rowID,
                    isEnabled: idle,
                    secondary: (title: "Set Default", activate: {
                        setDefaultEngine(entry)
                    })
                ) {
                    installEngine(m)
                })
            } else if canInstall {
                let m = entry.manifest
                actions.append(.init(id: rowID, title: m.displayName, rowID: rowID, isEnabled: idle) {
                    installEngine(m)
                })
            } else if canSetDefault {
                actions.append(.init(id: rowID, title: entry.manifest.displayName, rowID: rowID, isEnabled: idle) {
                    setDefaultEngine(entry)
                })
            }
        }

        actions.append(.init(id: "gp-import-engine", title: "Import engine manifest…", rowID: "gp-import-engine", isEnabled: idle) {
            importEngineManifest()
        })

        actions.append(.init(
            id: "gp-d3dmetal",
            title: "Apple D3DMetal Licence (DirectX 12)",
            rowID: "Apple D3DMetal Licence (DirectX 12)",
            cycle: { delta in
                let target = delta > 0
                if gp.gptkAccepted != target { setD3DMetalLicense(accepted: target) }
            }
        ) {
            setD3DMetalLicense(accepted: !gp.gptkAccepted)
        })

        actions.append(.init(id: "gp-x87", title: "x87sidecar", rowID: "gp-x87", isEnabled: idle) {
            if gp.x87Installed {
                removeX87Sidecar()
            } else {
                installX87Sidecar()
            }
        })

        actions.append(.init(id: "gp-aarchx", title: "AArchX", rowID: "gp-aarchx", isEnabled: idle) {
            if gp.aarchxInstalled {
                removeAArchX()
            } else {
                installAArchX()
            }
        })

        actions.append(.init(
            id: "gp-telemetry",
            title: "Share anonymous RAM-tier FPS results",
            rowID: "Share anonymous RAM-tier FPS results",
            cycle: { delta in
                let target = delta > 0
                if gp.telemetryEnabled != target { setTelemetryEnabled(target) }
            }
        ) {
            setTelemetryEnabled(!gp.telemetryEnabled)
        })

        return actions
    }

    private func storefrontsActions(idle: Bool) -> [SettingsRowAction] {
        [
            .init(id: "gp-epic", title: "Epic Games", rowID: "gp-epic", isEnabled: idle) {
                if !gp.epicInstalled {
                    installEpicLegendary()
                } else if !gp.epicSignedIn {
                    NSWorkspace.shared.open(EpicStorefront.loginURL)
                    gp.authPrompt = .epic
                } else {
                    signOutEpic()
                }
            },
            .init(id: "gp-gog", title: "GOG", rowID: "gp-gog", isEnabled: idle) {
                if !gp.gogInstalled {
                    installGOGTool()
                } else if !gp.gogSignedIn {
                    NSWorkspace.shared.open(GOGStorefront.loginURL)
                    gp.authPrompt = .gog
                } else {
                    gp.gameport.gog.signOut()
                    gp.refresh()
                }
            },
            .init(id: "gp-bridge", title: "Clean-Room Mac Steam Bridge", rowID: "gp-bridge", isEnabled: idle) {
                if gp.bridgeStatus.overlayInstalled, let engine = gp.installedEngines.first {
                    probeSteamBridge(engine: engine)
                } else {
                    gp.refresh()
                }
            },
            .init(id: "gp-stop-all", title: "Stop All Windows Apps", rowID: "gp-stop-all") {
                gp.stopAllWindowsApps()
            },
            .init(id: "gp-steam-downloads", title: "In-App Steam Downloads", rowID: "gp-steam-downloads") {
                handleSteamDownloadsAction()
            },
            .init(id: "gp-obelisk", title: "Obelisk", rowID: "gp-obelisk") {
                openObelisk()
            },
            .init(id: "gp-siliconium", title: "Siliconium", rowID: "gp-siliconium") {
                openSiliconium()
            },
            .init(id: "gp-crossover", title: "CrossOver (0 MB System Engine)", rowID: "gp-crossover") {
                gp.refresh()
            },
        ]
    }

    private func storageActions(idle: Bool) -> [SettingsRowAction] {
        var actions: [SettingsRowAction] = [
            .init(id: "gp-storage-move", title: "Move to Another Drive…", rowID: "gp-storage-move", isEnabled: idle) {
                gp.chooseStorageMoveDestination(onError: settingsErrorHandler)
            },
        ]

        if gp.isMovingStorage {
            actions.append(.init(
                id: "gp-storage-move-progress",
                title: gp.storageMoveCancelRequested ? "Cancelling…" : "Cancel",
                rowID: "gp-storage-move-progress",
                isEnabled: !gp.storageMoveCancelRequested
            ) {
                gp.cancelStorageMove()
            })
        }

        if (gp.storageInfo?.isCustom ?? false) && gp.storageOffline == nil {
            actions.append(.init(id: "gp-storage-move-internal", title: "Move Back to Internal SSD", rowID: "gp-storage-move-internal", isEnabled: idle) {
                gp.planMoveToInternalStorage(onError: settingsErrorHandler)
            })
        }

        actions.append(.init(id: "gp-storage", title: "Use Another Folder…", rowID: "gp-storage", isEnabled: idle) {
            gp.chooseUseAnotherStorageFolder(onError: settingsErrorHandler)
        })

        if gp.storageOffline != nil {
            actions.append(.init(id: "gp-storage-offline", title: "Check Again", rowID: "gp-storage-offline", isEnabled: idle) {
                gp.storageMayHaveChanged()
            })
        }

        if (gp.storageInfo?.isCustom ?? false) || gp.storageOffline != nil {
            actions.append(.init(id: "gp-storage-internal", title: "Use Internal", rowID: "gp-storage-internal", isEnabled: idle) {
                gp.useInternalStorageWithoutMoving(onError: settingsErrorHandler)
            })
        }

        return actions
    }

    // MARK: - Settings error routing

    private var settingsErrorHandler: GamePortSettingsErrorHandler {
        { title, message, retry in
            viewModel.showSettingsNotice(title: title, message: message, retry: retry)
        }
    }

    private func reportSettingsError(
        title: String,
        error: Error,
        fallback: String,
        retry: (() -> Void)? = nil
    ) {
        let message = GamePortErrorPresentation.message(for: error, fallback: fallback)
        gp.say("✗ \(title): \(message)")
        viewModel.showSettingsNotice(title: title, message: message, retry: retry)
    }

    // MARK: - Synchronous Settings mutations

    private func setDefaultEngine(_ entry: EngineCatalogEntry) {
        defer { gp.refresh() }
        do {
            try gp.gameport.engines.setDefaultEngine(entry.id)
        } catch {
            reportSettingsError(
                title: "Could not set default engine",
                error: error,
                fallback: "GamePort could not set \(entry.manifest.displayName) as your default Windows engine. Try again.",
                retry: { setDefaultEngine(entry) }
            )
        }
    }

    private func setD3DMetalLicense(accepted: Bool) {
        defer { gp.refresh() }
        do {
            if accepted {
                try gp.gameport.licenses.accept("apple-gptk")
            } else {
                try gp.gameport.licenses.revoke("apple-gptk")
            }
        } catch {
            reportSettingsError(
                title: accepted ? "Could not accept D3DMetal licence" : "Could not revoke D3DMetal licence",
                error: error,
                fallback: accepted
                    ? "GamePort could not save your Apple D3DMetal licence agreement. Try again."
                    : "GamePort could not remove your Apple D3DMetal licence agreement. Try again.",
                retry: { setD3DMetalLicense(accepted: accepted) }
            )
        }
    }

    private func removeX87Sidecar() {
        defer { gp.refresh() }
        do {
            try gp.gameport.x87sidecar.remove()
        } catch {
            reportSettingsError(
                title: "Could not remove x87sidecar",
                error: error,
                fallback: "GamePort could not remove x87sidecar. Close any running Windows games and try again.",
                retry: { removeX87Sidecar() }
            )
        }
    }

    private func removeAArchX() {
        defer { gp.refresh() }
        do {
            try gp.gameport.aarchx.remove()
        } catch {
            reportSettingsError(
                title: "Could not remove AArchX",
                error: error,
                fallback: "GamePort could not remove AArchX. Close any running Windows games and try again.",
                retry: { removeAArchX() }
            )
        }
    }

    private func signOutEpic() {
        defer { gp.refresh() }
        do {
            try gp.gameport.epic.signOut()
        } catch {
            reportSettingsError(
                title: "Could not sign out of Epic Games",
                error: error,
                fallback: "GamePort could not clear your Epic Games sign-in. Try again.",
                retry: { signOutEpic() }
            )
        }
    }

    private func setTelemetryEnabled(_ enabled: Bool) {
        defer { gp.refresh() }
        do {
            _ = try gp.gameport.telemetry.setEnabled(enabled)
        } catch {
            reportSettingsError(
                title: "Could not update sharing setting",
                error: error,
                fallback: "GamePort could not save your community compatibility sharing preference. Try again.",
                retry: { setTelemetryEnabled(enabled) }
            )
        }
    }

    // MARK: - Settings-originated async jobs

    private func runGuidedSetup() {
        gp.job(
            "Guided Setup",
            onError: { error in
                reportSettingsError(
                    title: "Guided Setup failed",
                    error: error,
                    fallback: "GamePort could not finish 1-Click Guided Setup. Check your internet connection and disk space, then try again.",
                    retry: { runGuidedSetup() }
                )
            }
        ) { k, p in
            try await k.guidedSetup(progress: p)
        }
    }

    private func installEngine(_ manifest: EngineManifest) {
        gp.job(
            "Installing \(manifest.id)",
            onError: { error in
                reportSettingsError(
                    title: "Could not install \(manifest.displayName)",
                    error: error,
                    fallback: "GamePort could not download or verify \(manifest.displayName). Check your internet connection and try again.",
                    retry: { installEngine(manifest) }
                )
            }
        ) { k, p in
            try await k.engines.install(manifest, progress: p).id
        }
    }

    private func installX87Sidecar() {
        gp.job(
            "Installing x87sidecar",
            onError: { error in
                reportSettingsError(
                    title: "Could not install x87sidecar",
                    error: error,
                    fallback: "GamePort could not download or install x87sidecar. Check your internet connection and try again.",
                    retry: { installX87Sidecar() }
                )
            }
        ) { k, p in
            _ = try await k.x87sidecar.install(progress: p)
            return "x87sidecar installed"
        }
    }

    private func installAArchX() {
        gp.job(
            "Installing AArchX",
            onError: { error in
                reportSettingsError(
                    title: "Could not install AArchX",
                    error: error,
                    fallback: "GamePort could not download or install AArchX. Check your internet connection and try again.",
                    retry: { installAArchX() }
                )
            }
        ) { k, p in
            _ = try await k.aarchx.install(progress: p)
            return "AArchX installed"
        }
    }

    private func installEpicLegendary() {
        gp.job(
            "Installing Epic legendary",
            onError: { error in
                reportSettingsError(
                    title: "Could not install Epic Games tool",
                    error: error,
                    fallback: "GamePort could not download or install Epic legendary. Check your internet connection and try again.",
                    retry: { installEpicLegendary() }
                )
            }
        ) { k, p in
            _ = try await k.epic.install(progress: p)
            return "Epic legendary installed"
        }
    }

    private func installGOGTool() {
        gp.job(
            "Installing GOG gogdl",
            onError: { error in
                reportSettingsError(
                    title: "Could not install GOG tool",
                    error: error,
                    fallback: "GamePort could not download or install GOG gogdl. Check your internet connection and try again.",
                    retry: { installGOGTool() }
                )
            }
        ) { k, p in
            _ = try await k.gog.install(progress: p)
            return "GOG gogdl installed"
        }
    }

    private func probeSteamBridge(engine: InstalledEngine) {
        gp.job(
            "Probing Steam Bridge",
            onError: { error in
                reportSettingsError(
                    title: "Steam Bridge self-test failed",
                    error: error,
                    fallback: "The Steam Bridge self-test did not pass. Make sure Mac Steam is installed and try again.",
                    retry: { probeSteamBridge(engine: engine) }
                )
            }
        ) { k, _ in
            let useMock = k.steamBridge.status().steamClientDylib == nil
            let res = try k.steamBridge.probe(engine: engine, mockMode: useMock)
            if res.success { return "Bridge OK on \(res.engineID)" }
            throw GamePortError.process("Bridge probe", res.exitCode)
        }
    }

    private func importEngineManifest() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = L10n.text("Choose a trusted GamePort engine manifest (.json).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installCustomEngineManifest(at: url)
    }

    private func installCustomEngineManifest(at url: URL) {
        gp.job(
            L10n.text("Installing custom engine"),
            onError: { error in
                reportSettingsError(
                    title: "Could not import engine manifest",
                    error: error,
                    fallback: "GamePort could not install the selected engine manifest. Check that the JSON file is valid and try again.",
                    retry: { installCustomEngineManifest(at: url) }
                )
            }
        ) { k, p in
            try await k.engines.install(EngineManifest.load(url), progress: p).id
        }
    }
}

/// Controller-navigable Selene confirmation overlay for moving GamePort's data folder.
/// Hosted by `SettingsView` so it covers the full screen and intercepts Settings gamepad and keyboard input.
struct StorageMoveConfirmOverlay: View {
    let gp: GamePortConsoleModel
    let pending: PendingStorageMove
    @Binding var focus: SeleneConfirmButton
    var onError: GamePortSettingsErrorHandler? = nil
    @Environment(\.seleneCanvas) private var canvas

    private var title: String {
        pending.plan.destination.standardizedFileURL == StoragePreference.anchorDirectory.standardizedFileURL
            ? "Move Games Back to Internal SSD?"
            : "Move Games to Another Drive?"
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { gp.cancelPendingStorageMove() }

            SeleneConfirmDialog(
                title: title,
                message: pending.plan.summary,
                confirmTitle: "Move",
                cancelTitle: "Cancel",
                focus: $focus,
                onCancel: { gp.cancelPendingStorageMove() },
                onConfirm: { gp.confirmStorageMove(onError: onError) }
            ) {
                VStack(alignment: .leading, spacing: canvas.u(10)) {
                    Text(pending.plan.destination.path)
                        .seleneFont(14, .regular, design: .monospaced)
                        .foregroundColor(SeleneTheme.ink75)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let warning = pending.nonAPFSWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .seleneFont(15, .medium)
                            .foregroundColor(SeleneTheme.untested)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(canvas.u(16))
                .background(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous).fill(SeleneTheme.glassLight))
                .padding(.top, canvas.u(20))
            }
        }
    }
}
