import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI
import UniformTypeIdentifiers

/// Native Selene Settings section for `Windows (GamePort)` inside Arcane's Settings sidebar.
@MainActor
struct SettingsGamePortSection: View {
    @ObservedObject var gp = GamePortConsoleModel.shared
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

            SettingsSubheading("Storage & External APFS SSD")
            SeleneValueRow(
                "GamePort data folder",
                id: "gp-storage-move",
                subtitle: storageSubtitle,
                value: gp.storageInfo.root.path,
                actionTitle: "Move to Another Drive…"
            ) {
                gp.chooseStorageMoveDestination()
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

            if gp.storageInfo.isCustom && gp.storageOffline == nil {
                SeleneButtonRow(
                    "Move Back to Internal SSD",
                    id: "gp-storage-move-internal",
                    subtitle: L10n.text("Moves your games, engines and Windows copies back to ~/Library/Application Support/GamePort."),
                    buttonTitle: "Move Back to Internal SSD"
                ) {
                    gp.planMoveToInternalStorage()
                }.disabled(gp.busy != nil)
            }

            SeleneButtonRow(
                "Use Another Folder…",
                id: "gp-storage",
                subtitle: L10n.text("Switches to another GamePort folder without moving anything."),
                buttonTitle: "Use Another Folder…"
            ) {
                gp.chooseUseAnotherStorageFolder()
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

            if gp.storageInfo.isCustom || gp.storageOffline != nil {
                SeleneButtonRow(
                    "Use the internal SSD again",
                    id: "gp-storage-internal",
                    subtitle: L10n.text("GamePort goes back to ~/Library/Application Support/GamePort. Nothing is moved or deleted: games on the drive stay there and come back if you choose the drive again."),
                    buttonTitle: "Use Internal"
                ) {
                    gp.useInternalStorageWithoutMoving()
                }.disabled(gp.busy != nil)
            }

            SettingsSubheading("Windows Engines (SHA-256 Verified)")
            ForEach(gp.engineCatalog) { entry in
                let rowID = "gp-engine-\(entry.id)"
                let rowFocused = focusedRowID == rowID
                let status = [
                    entry.isInstalled ? L10n.text("Installed") : L10n.text("Available"),
                    entry.isDefault ? L10n.text("Default") : nil,
                    entry.manifest.arch.label,
                    "~\(entry.manifest.downloadSizeLabel)",
                ].compactMap { $0 }.joined(separator: " · ")

                SeleneRow(entry.manifest.displayName, id: rowID, subtitle: status, verbatimTitle: true) {
                    HStack(spacing: 10) {
                        if entry.isInstalled && !entry.isDefault {
                            Button(L10n.text("Set Default")) {
                                try? gp.gameport.engines.setDefaultEngine(entry.id)
                                gp.refresh()
                            }
                            .buttonStyle(.plain)
                            .seleneFont(14, .semibold)
                            .foregroundColor(rowFocused && focusedButton == 0 ? SeleneTheme.focus : SeleneTheme.glyph)
                        }
                        if entry.isBundled {
                            let isSecond = entry.isInstalled && !entry.isDefault
                            let highlighted = rowFocused && focusedButton == (isSecond ? 1 : 0)
                            Button(entry.isInstalled ? L10n.text("Reinstall") : L10n.text("Install")) {
                                installEngine(entry.manifest)
                            }
                            .buttonStyle(.plain)
                            .seleneFont(14, .semibold)
                            .foregroundColor(highlighted ? SeleneTheme.focus : SeleneTheme.glyph)
                            .disabled(gp.busy != nil)
                        }
                    }
                }
            }

            SeleneButtonRow(
                "Import engine manifest…",
                id: "gp-import-engine",
                subtitle: L10n.text("Install a custom CrossOver, WineHQ, or ARM64/FEX JSON manifest."),
                buttonTitle: "Import"
            ) {
                importEngineManifest()
            }.disabled(gp.busy != nil)

            SettingsSubheading("Apple D3DMetal & Performance Tools")
            SeleneToggleRow(
                "Apple D3DMetal Licence (DirectX 12)",
                subtitle: "Required to use Apple's Game Porting Toolkit D3DMetal renderer for DirectX 12 games.",
                info: "D3DMetal belongs to Apple and allows non-commercial evaluation on Apple hardware.",
                isOn: Binding(
                    get: { gp.gptkAccepted },
                    set: { setD3DMetalAccepted($0) }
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
                toggleX87()
            }.disabled(gp.busy != nil)

            SeleneButtonRow(
                "AArchX (No-Rosetta Runner · 7.7 MB, LGPL-2.1)",
                id: "gp-aarchx",
                subtitle: gp.aarchxInstalled
                    ? L10n.format("Installed (%@) — experimental macOS 26+ runner.", [gp.aarchxVersion ?? L10n.text("ready")])
                    : L10n.text("Not installed."),
                buttonTitle: gp.aarchxInstalled ? "Remove" : "Install"
            ) {
                toggleAArchX()
            }.disabled(gp.busy != nil)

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
                handleEpicAction()
            }

            SeleneValueRow(
                L10n.format("GOG (gogdl %@ · DRM-Free)", [GOGStorefront.version]),
                id: "gp-gog",
                subtitle: L10n.text("Native arm64 DRM-free GOG downloader — launches directly with zero GOG Galaxy."),
                verbatimTitle: true,
                value: gp.gogInstalled ? (gp.gogSignedIn ? L10n.text("Connected") : L10n.text("Installed")) : L10n.text("Not Installed"),
                actionTitle: gp.gogInstalled ? (gp.gogSignedIn ? "Sign Out" : "Sign In") : "Install"
            ) {
                handleGOGAction()
            }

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
                handleBridgeAction()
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
        .onAppear {
            gp.refresh()
            publishActions()
        }
        .onChange(of: gp.storageInfo) { _, _ in publishActions() }
        .onChange(of: gp.storageOffline) { _, _ in publishActions() }
        .onChange(of: gp.busy) { _, _ in publishActions() }
        .onChange(of: gp.isMovingStorage) { _, _ in publishActions() }
        .onChange(of: gp.storageMoveCancelRequested) { _, _ in publishActions() }
        .onChange(of: gp.engineCatalog.count) { _, _ in publishActions() }
        .onChange(of: gp.installedEngines.count) { _, _ in publishActions() }
        .onChange(of: gp.gptkAccepted) { _, _ in publishActions() }
        .onChange(of: gp.x87Installed) { _, _ in publishActions() }
        .onChange(of: gp.aarchxInstalled) { _, _ in publishActions() }
        .onChange(of: gp.epicInstalled) { _, _ in publishActions() }
        .onChange(of: gp.epicSignedIn) { _, _ in publishActions() }
        .onChange(of: gp.gogInstalled) { _, _ in publishActions() }
        .onChange(of: gp.gogSignedIn) { _, _ in publishActions() }
        .onChange(of: gp.telemetryEnabled) { _, _ in publishActions() }
        .onChange(of: gp.bridgeStatus.overlayInstalled) { _, _ in publishActions() }
    }

    /// "Samsung T7 · APFS · 812 GB free", and why a drive that is not APFS works less well.
    private var storageSubtitle: String {
        let info = gp.storageInfo
        let line = "\(info.volumeName) · \(info.filesystem) · \(info.freeSpaceLabel)"
        return info.warning.map { line + "\n" + $0 } ?? line
    }

    // MARK: - Actions

    private func runGuidedSetup() {
        gp.job(L10n.text("Guided Setup")) { k, p in try await k.guidedSetup(progress: p) }
    }

    private func installEngine(_ manifest: EngineManifest) {
        gp.job(L10n.format("Installing %@", [manifest.id])) { k, p in try await k.engines.install(manifest, progress: p).id }
    }

    private func setD3DMetalAccepted(_ on: Bool) {
        if on { try? gp.gameport.licenses.accept("apple-gptk") }
        else { try? gp.gameport.licenses.revoke("apple-gptk") }
        gp.refresh()
    }

    private func toggleX87() {
        if gp.x87Installed {
            try? gp.gameport.x87sidecar.remove()
            gp.refresh()
        } else {
            gp.job(L10n.text("Installing x87sidecar")) { k, p in
                _ = try await k.x87sidecar.install(progress: p)
                return L10n.text("x87sidecar installed")
            }
        }
    }

    private func toggleAArchX() {
        if gp.aarchxInstalled {
            try? gp.gameport.aarchx.remove()
            gp.refresh()
        } else {
            gp.job(L10n.text("Installing AArchX")) { k, p in
                _ = try await k.aarchx.install(progress: p)
                return L10n.text("AArchX installed")
            }
        }
    }

    private func openObelisk() {
        if let app = gp.externalEnv.obeliskApp { NSWorkspace.shared.open(app) }
        else if let url = URL(string: ExternalEnvironment.obeliskWebsite) { NSWorkspace.shared.open(url) }
    }

    private func openSiliconium() {
        if let app = gp.externalEnv.siliconiumApp { NSWorkspace.shared.open(app) }
        else if let url = URL(string: ExternalEnvironment.siliconiumWebsite) { NSWorkspace.shared.open(url) }
    }

    private func handleEpicAction() {
        if !gp.epicInstalled {
            gp.job(L10n.text("Installing Epic legendary")) { k, p in
                _ = try await k.epic.install(progress: p)
                return L10n.text("Epic legendary installed")
            }
        } else if !gp.epicSignedIn {
            NSWorkspace.shared.open(EpicStorefront.loginURL)
            gp.authPrompt = .epic
        } else {
            try? gp.gameport.epic.signOut()
            gp.refresh()
        }
    }

    private func handleGOGAction() {
        if !gp.gogInstalled {
            gp.job(L10n.text("Installing GOG gogdl")) { k, p in
                _ = try await k.gog.install(progress: p)
                return L10n.text("GOG gogdl installed")
            }
        } else if !gp.gogSignedIn {
            NSWorkspace.shared.open(GOGStorefront.loginURL)
            gp.authPrompt = .gog
        } else {
            gp.gameport.gog.signOut()
            gp.refresh()
        }
    }

    private func handleBridgeAction() {
        if gp.bridgeStatus.overlayInstalled, let engine = gp.installedEngines.first {
            gp.job(L10n.text("Probing Steam Bridge")) { k, _ in
                let useMock = k.steamBridge.status().steamClientDylib == nil
                let res = try k.steamBridge.probe(engine: engine, mockMode: useMock)
                if res.success { return L10n.format("Bridge OK on %@", [res.engineID]) }
                throw GamePortError.process("Bridge probe", res.exitCode)
            }
        } else {
            gp.refresh()
        }
    }

    private func handleSteamDownloadsAction() {
        if gp.gameport.steamQRDownloader.tool.rememberedAccounts().isEmpty {
            gp.refresh()
        } else {
            gp.signOutSteamDownloads()
        }
    }

    private func setTelemetryEnabled(_ on: Bool) {
        _ = try? gp.gameport.telemetry.setEnabled(on)
        gp.refresh()
    }

    private func publishActions() {
        let idle = gp.busy == nil
        var actions: [SettingsRowAction] = [
            .init(id: "gp-setup", title: "1-Click Guided Setup", rowID: "gp-setup", isEnabled: idle) {
                runGuidedSetup()
            },
            .init(id: "gp-storage-move", title: "Move to Another Drive…", rowID: "gp-storage-move", isEnabled: idle) {
                gp.chooseStorageMoveDestination()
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

        if gp.storageInfo.isCustom && gp.storageOffline == nil {
            actions.append(.init(id: "gp-storage-move-internal", title: "Move Back to Internal SSD", rowID: "gp-storage-move-internal", isEnabled: idle) {
                gp.planMoveToInternalStorage()
            })
        }

        actions.append(.init(id: "gp-storage", title: "Use Another Folder…", rowID: "gp-storage", isEnabled: idle) {
            gp.chooseUseAnotherStorageFolder()
        })

        if gp.storageOffline != nil {
            actions.append(.init(id: "gp-storage-offline", title: "Check Again", rowID: "gp-storage-offline", isEnabled: idle) {
                gp.storageMayHaveChanged()
            })
        }

        if gp.storageInfo.isCustom || gp.storageOffline != nil {
            actions.append(.init(id: "gp-storage-internal", title: "Use Internal", rowID: "gp-storage-internal", isEnabled: idle) {
                gp.useInternalStorageWithoutMoving()
            })
        }

        for entry in gp.engineCatalog {
            let rowID = "gp-engine-\(entry.id)"
            let canSetDefault = entry.isInstalled && !entry.isDefault
            let canInstall = entry.isBundled
            if canSetDefault && canInstall {
                actions.append(.init(
                    id: rowID,
                    title: entry.manifest.displayName,
                    rowID: rowID,
                    isEnabled: idle,
                    secondary: (title: entry.isInstalled ? "Reinstall" : "Install", activate: { installEngine(entry.manifest) })
                ) {
                    try? gp.gameport.engines.setDefaultEngine(entry.id)
                    gp.refresh()
                })
            } else if canSetDefault {
                actions.append(.init(id: rowID, title: entry.manifest.displayName, rowID: rowID, isEnabled: true) {
                    try? gp.gameport.engines.setDefaultEngine(entry.id)
                    gp.refresh()
                })
            } else if canInstall {
                actions.append(.init(id: rowID, title: entry.manifest.displayName, rowID: rowID, isEnabled: idle) {
                    installEngine(entry.manifest)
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
                if gp.gptkAccepted != target { setD3DMetalAccepted(target) }
            }
        ) {
            setD3DMetalAccepted(!gp.gptkAccepted)
        })

        actions.append(.init(id: "gp-x87", title: "x87sidecar", rowID: "gp-x87", isEnabled: idle) {
            toggleX87()
        })

        actions.append(.init(id: "gp-aarchx", title: "AArchX", rowID: "gp-aarchx", isEnabled: idle) {
            toggleAArchX()
        })

        actions.append(.init(id: "gp-obelisk", title: "Obelisk", rowID: "gp-obelisk") {
            openObelisk()
        })

        actions.append(.init(id: "gp-siliconium", title: "Siliconium", rowID: "gp-siliconium") {
            openSiliconium()
        })

        actions.append(.init(id: "gp-crossover", title: "CrossOver (0 MB System Engine)", rowID: "gp-crossover") {
            gp.refresh()
        })

        actions.append(.init(id: "gp-epic", title: "Epic Games", rowID: "gp-epic", isEnabled: idle) {
            handleEpicAction()
        })

        actions.append(.init(id: "gp-gog", title: "GOG", rowID: "gp-gog", isEnabled: idle) {
            handleGOGAction()
        })

        actions.append(.init(id: "gp-bridge", title: "Clean-Room Mac Steam Bridge", rowID: "gp-bridge", isEnabled: idle) {
            handleBridgeAction()
        })

        actions.append(.init(id: "gp-stop-all", title: "Stop All Windows Apps", rowID: "gp-stop-all") {
            gp.stopAllWindowsApps()
        })

        actions.append(.init(id: "gp-steam-downloads", title: "In-App Steam Downloads", rowID: "gp-steam-downloads") {
            handleSteamDownloadsAction()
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

        onActions(actions)
    }

    private func importEngineManifest() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = L10n.text("Choose a trusted GamePort engine manifest (.json).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        gp.job(L10n.text("Installing custom engine")) { k, p in
            try await k.engines.install(EngineManifest.load(url), progress: p).id
        }
    }
}
