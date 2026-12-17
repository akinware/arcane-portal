import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI
import UniformTypeIdentifiers

/// Native Selene Settings section for `Windows (GamePort)` inside Arcane's Settings sidebar.
@MainActor
struct SettingsGamePortSection: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var gp = GamePortConsoleModel.shared
    let onActions: ([SettingsRowAction]) -> Void
    @State private var authPrompt: StorefrontKind?
    @State private var authCode = ""

    private var steamDownloadAccountSummary: String {
        let tool = gp.gameport.steamQRDownloader.tool
        if let account = tool.rememberedAccounts().first { return "Signed in as \(account)" }
        return tool.isInstalled ? "Ready (QR sign-in on first download)" : "Installs on first download"
    }

    var body: some View {
        VStack(spacing: 9) {
            SeleneButtonRow(
                "1-Click Guided Setup",
                subtitle: gp.installedEngines.isEmpty || gp.steamBase == nil
                    ? "Installs the default Windows engine and prepares the shared Steam base."
                    : "Ready · \(gp.installedEngines.count) engine(s) installed, Steam base ready.",
                buttonTitle: gp.busy != nil ? "Working…" : "Run Setup"
            ) {
                runGuidedSetup()
            }.disabled(gp.busy != nil)

            SettingsSubheading("Storage & External APFS SSD")
            SeleneValueRow(
                "GamePort data folder",
                subtitle: storageSubtitle,
                value: gp.storageInfo.root.path,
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
            if gp.storageInfo.isCustom && gp.storageOffline == nil {
                SeleneButtonRow(
                    "Move Back to Internal SSD",
                    subtitle: "Moves your games, engines and Windows copies back to ~/Library/Application Support/GamePort.",
                    buttonTitle: "Move Back to Internal SSD"
                ) {
                    gp.planMoveToInternalStorage(onError: settingsErrorHandler)
                }.disabled(gp.busy != nil)
            }
            SeleneButtonRow(
                "Use Another Folder…",
                subtitle: "Switches to another GamePort folder without moving anything.",
                buttonTitle: "Use Another Folder…"
            ) {
                gp.chooseUseAnotherStorageFolder(onError: settingsErrorHandler)
            }.disabled(gp.busy != nil)
            if let offline = gp.storageOffline {
                SeleneButtonRow("Drive not connected", subtitle: "Your chosen folder \(offline.path) is on a drive that is not connected. GamePort uses the internal folder until you connect it, then switches back by itself.", buttonTitle: "Check Again") {
                    gp.storageMayHaveChanged()
                }.disabled(gp.busy != nil)
            }
            if gp.storageInfo.isCustom || gp.storageOffline != nil {
                SeleneButtonRow("Use the internal SSD again", subtitle: "GamePort goes back to ~/Library/Application Support/GamePort. Nothing is moved or deleted: games on the drive stay there and come back if you choose the drive again.", buttonTitle: "Use Internal") {
                    gp.useInternalStorageWithoutMoving(onError: settingsErrorHandler)
                }.disabled(gp.busy != nil)
            }

            SettingsSubheading("Windows Engines (SHA-256 Verified)")
            ForEach(gp.engineCatalog) { entry in
                let status = [
                    entry.isInstalled ? "Installed" : "Available",
                    entry.isDefault ? "Default" : nil,
                    entry.manifest.arch.label,
                    "~\(entry.manifest.downloadSizeLabel)",
                ].compactMap { $0 }.joined(separator: " · ")

                SeleneRow(entry.manifest.displayName, id: "gp-engine-\(entry.id)", subtitle: status, verbatimTitle: true) {
                    HStack(spacing: 10) {
                        if entry.isInstalled && !entry.isDefault {
                            Button("Set Default") {
                                setDefaultEngine(entry)
                            }.buttonStyle(.plain).foregroundColor(SeleneTheme.glyph)
                        }
                        if entry.isBundled {
                            Button(entry.isInstalled ? "Reinstall" : "Install") {
                                installEngine(entry.manifest)
                            }.buttonStyle(.plain).foregroundColor(SeleneTheme.glyph).disabled(gp.busy != nil)
                        }
                    }
                }
            }
            SeleneButtonRow("Import engine manifest…", subtitle: "Install a custom CrossOver, WineHQ, or ARM64/FEX JSON manifest.", buttonTitle: "Import") {
                importEngineManifest()
            }.disabled(gp.busy != nil)

            SettingsSubheading("Apple D3DMetal & Performance Tools")
            SeleneToggleRow(
                "Apple D3DMetal Licence (DirectX 12)",
                subtitle: "Required to use Apple's Game Porting Toolkit D3DMetal renderer for DirectX 12 games.",
                info: "D3DMetal belongs to Apple and allows non-commercial evaluation on Apple hardware.",
                isOn: Binding(
                    get: { gp.gptkAccepted },
                    set: { on in setD3DMetalLicense(accepted: on) }
                )
            )
            SeleneButtonRow(
                "x87sidecar (Rosetta x87 JIT · 182 KB, MIT)",
                subtitle: gp.x87Installed ? "Installed (\(gp.x87Version ?? "ready")) — accelerates 32-bit/DX9 games under Rosetta." : "Not installed.",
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
                subtitle: gp.aarchxInstalled ? "Installed (\(gp.aarchxVersion ?? "ready")) — experimental macOS 26+ runner." : "Not installed.",
                buttonTitle: gp.aarchxInstalled ? "Remove" : "Install"
            ) {
                if gp.aarchxInstalled {
                    removeAArchX()
                } else {
                    installAArchX()
                }
            }.disabled(gp.busy != nil)

            SettingsSubheading("External Launchers Detected")
            SeleneValueRow("Obelisk", subtitle: "Optional Linux anti-cheat runner (Rocket League, Elden Ring online).",
                           value: gp.externalEnv.hasObelisk ? "Installed" : "Not installed",
                           actionTitle: gp.externalEnv.hasObelisk ? "Open" : "Website") {
                if let app = gp.externalEnv.obeliskApp { NSWorkspace.shared.open(app) }
                else if let url = URL(string: ExternalEnvironment.obeliskWebsite) { NSWorkspace.shared.open(url) }
            }
            SeleneValueRow("Siliconium", subtitle: "Optional dedicated classic Call of Duty / Plutonium / IW4X app.",
                           value: gp.externalEnv.hasSiliconium ? "Installed" : "Not installed",
                           actionTitle: gp.externalEnv.hasSiliconium ? "Open" : "Website") {
                if let app = gp.externalEnv.siliconiumApp { NSWorkspace.shared.open(app) }
                else if let url = URL(string: ExternalEnvironment.siliconiumWebsite) { NSWorkspace.shared.open(url) }
            }
            SeleneValueRow("CrossOver (0 MB System Engine)", subtitle: gp.crossOverInstallation != nil
                           ? "Detected CrossOver \(gp.crossOverInstallation?.version ?? "") · \(gp.crossOverGames.count) 1-click bottle game(s)."
                           : "Optional: if installed in /Applications, GamePort uses CrossOver directly with 0 MB engine download.",
                           value: gp.crossOverInstallation != nil ? "Connected (\(gp.crossOverGames.count))" : "Not installed",
                           actionTitle: "Refresh") {
                gp.refresh()
            }

            SettingsSubheading("Epic Games, GOG & Heroic (Zero Store Launcher)")
            SeleneValueRow(
                "Epic Games (legendary \(EpicStorefront.version))",
                subtitle: gp.epicSignedIn
                    ? "Connected\(gp.epicAccount.map { " as \($0)" } ?? "") · \(gp.epicLibrary.count) Windows titles available."
                    : "Native arm64 downloader & launcher — runs straight on CrossOver.app or PowerKit with zero Epic Launcher in RAM.",
                value: gp.epicInstalled ? (gp.epicSignedIn ? "Connected" : "Installed") : "Not Installed",
                actionTitle: gp.epicInstalled ? (gp.epicSignedIn ? "Sign Out" : "Sign In") : "Install"
            ) {
                if !gp.epicInstalled {
                    installEpicLegendary()
                } else if !gp.epicSignedIn {
                    NSWorkspace.shared.open(EpicStorefront.loginURL)
                    authCode = ""
                    authPrompt = .epic
                } else {
                    signOutEpic()
                }
            }
            SeleneValueRow(
                "GOG (gogdl \(GOGStorefront.version) · DRM-Free)",
                subtitle: "Native arm64 DRM-free GOG downloader — launches directly with zero GOG Galaxy.",
                value: gp.gogInstalled ? (gp.gogSignedIn ? "Connected" : "Installed") : "Not Installed",
                actionTitle: gp.gogInstalled ? (gp.gogSignedIn ? "Sign Out" : "Sign In") : "Install"
            ) {
                if !gp.gogInstalled {
                    installGOGTool()
                } else if !gp.gogSignedIn {
                    NSWorkspace.shared.open(GOGStorefront.loginURL)
                    authCode = ""
                    authPrompt = .gog
                } else {
                    gp.gameport.gog.signOut()
                    gp.refresh()
                }
            }

            SettingsSubheading("GamePort Steam Bridge (Zero Windows Steam)")
            SeleneValueRow(
                "Clean-Room Mac Steam Bridge",
                subtitle: gp.bridgeStatus.readinessSummary,
                value: gp.bridgeStatus.isReadyToLaunch ? "Ready" : (gp.bridgeStatus.overlayInstalled ? "Needs Mac Steam" : "Not Built"),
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
                subtitle: "Quits Windows Steam, games and any Wine processes still running in the background, in every profile and CrossOver bottle.",
                value: "",
                actionTitle: "Stop All"
            ) {
                gp.stopAllWindowsApps()
            }
            SeleneValueRow(
                "In-App Steam Downloads (DepotDownloader \(DepotDownloaderTool.version))",
                subtitle: "Downloads Windows Steam games inside Arcane Portal. Sign in once with the Steam Mobile App QR code — no password, no Windows Steam.",
                value: steamDownloadAccountSummary,
                actionTitle: gp.gameport.steamQRDownloader.tool.rememberedAccounts().isEmpty ? "Refresh" : "Sign Out"
            ) {
                if gp.gameport.steamQRDownloader.tool.rememberedAccounts().isEmpty {
                    gp.refresh()
                } else {
                    gp.signOutSteamDownloads()
                }
            }

            SettingsSubheading("Community Compatibility Sharing")
            SeleneToggleRow(
                "Share anonymous RAM-tier FPS results",
                subtitle: "Sends anonymous chip, RAM tier, renderer, and FPS verdicts — never Steam ID, username, or paths.",
                info: "Helps GamePort recommend the fastest renderer for M1–M5 Macs.",
                isOn: Binding(
                    get: { gp.telemetryEnabled },
                    set: { on in setTelemetryEnabled(on) }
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
        .sheet(item: $gp.pendingStorageMove) { pending in
            VStack(alignment: .leading, spacing: 12) {
                Text(pending.plan.destination.standardizedFileURL == StoragePreference.anchorDirectory.standardizedFileURL
                     ? "Move Games Back to Internal SSD?"
                     : "Move Games to Another Drive?")
                    .font(.headline)
                Text(pending.plan.summary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text(pending.plan.destination.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let warning = pending.nonAPFSWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel") {
                        gp.cancelPendingStorageMove()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Move") {
                        gp.confirmStorageMove(onError: settingsErrorHandler)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
        .sheet(item: $authPrompt) { kind in
            VStack(alignment: .leading, spacing: 12) {
                Text(kind == .epic ? "Sign In to Epic Games" : "Sign In to GOG").font(.headline)
                Text(kind == .epic
                     ? "Sign in on the Epic page that opened in your browser, copy the authorizationCode value, and paste it below."
                     : "Sign in on the GOG page that opened in your browser, copy the code= value from the final URL, and paste it below.")
                    .font(.callout).foregroundStyle(.secondary)
                TextField("Authorization code", text: $authCode).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { authPrompt = nil }
                    Button("Connect") {
                        let code = authCode
                        authPrompt = nil
                        if kind == .epic {
                            signInEpic(code: code)
                        } else {
                            signInGOG(code: code)
                        }
                    }.buttonStyle(.borderedProminent).disabled(authCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 440)
        }
    }

    /// "Samsung T7 · APFS · 812 GB free", and why a drive that is not APFS works less well.
    private var storageSubtitle: String {
        let info = gp.storageInfo
        let line = "\(info.volumeName) · \(info.filesystem) · \(info.freeSpaceLabel)"
        return info.warning.map { line + "\n" + $0 } ?? line
    }

    private func publishActions() {
        var actions: [SettingsRowAction] = [
            .init(id: "gp-setup", title: "1-Click Guided Setup", isEnabled: gp.busy == nil) {
                runGuidedSetup()
            },
            .init(id: "gp-storage-move", title: "Move to Another Drive…", rowID: "GamePort data folder", isEnabled: gp.busy == nil) {
                gp.chooseStorageMoveDestination(onError: settingsErrorHandler)
            },
            .init(id: "gp-storage", title: "Use Another Folder…", isEnabled: gp.busy == nil) {
                gp.chooseUseAnotherStorageFolder(onError: settingsErrorHandler)
            },
        ]
        if gp.storageInfo.isCustom && gp.storageOffline == nil {
            actions.append(.init(id: "gp-storage-move-internal", title: "Move Back to Internal SSD", isEnabled: gp.busy == nil) {
                gp.planMoveToInternalStorage(onError: settingsErrorHandler)
            })
        }
        onActions(actions)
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

    private func signInEpic(code: String) {
        gp.signInEpic(code: code) { error in
            reportSettingsError(
                title: "Could not sign in to Epic Games",
                error: error,
                fallback: "Epic Games did not accept that authorization code. Copy a fresh code from your browser and try again.",
                retry: {
                    authCode = ""
                    authPrompt = .epic
                }
            )
        }
    }

    private func signInGOG(code: String) {
        gp.signInGOG(code: code) { error in
            reportSettingsError(
                title: "Could not sign in to GOG",
                error: error,
                fallback: "GOG did not accept that authorization code. Copy a fresh code from your browser and try again.",
                retry: {
                    authCode = ""
                    authPrompt = .gog
                }
            )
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
        panel.message = "Choose a trusted GamePort engine manifest (.json)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installCustomEngineManifest(at: url)
    }

    private func installCustomEngineManifest(at url: URL) {
        gp.job(
            "Installing custom engine",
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
