import Foundation
import GamePortKit
import NXLibraryCore

/// Shared `GamePortKit`-typed plain-language display helpers used across `SettingsGamePortSection`,
/// `WindowsGamesConsoleView`, and `WindowsOptionsView`.
enum GamePortDisplay {
    static func rendererName(_ renderer: Renderer) -> String {
        GamePortCopy.rendererName(forRawValue: renderer.rawValue)
    }

    static func executionRunnerName(_ runner: ExecutionRunner) -> String {
        GamePortCopy.executionRunnerName(forRawValue: runner.rawValue)
    }

    static func engineName(
        for engineID: String,
        installedEngines: [InstalledEngine],
        catalog: [EngineCatalogEntry] = []
    ) -> String {
        if let installed = installedEngines.first(where: { $0.id == engineID }) {
            return GameSetup.shortName(installed.manifest.displayName)
        }
        if let entry = catalog.first(where: { $0.id == engineID }) {
            return GameSetup.shortName(entry.manifest.displayName)
        }
        if engineID == CrossOverInstallation.engineID {
            return "CrossOver"
        }
        return GamePortCopy.humanizedEngineID(engineID)
    }

    static func steamBridgeSummary(for status: SteamBridgeStatus) -> String {
        if !status.overlayInstalled {
            return L10n.text("Not set up yet. Run Guided Setup to prepare Mac Steam integration.")
        }
        guard status.steamClientDylib != nil else {
            return L10n.text("Install and open Steam for Mac to connect Windows games.")
        }
        if !status.steamClientHasX86_64 {
            return L10n.text("Update Steam for Mac to support Windows games.")
        }
        return status.macSteamRunning
            ? L10n.text("Connected to Steam for Mac.")
            : L10n.text("Ready — open Steam for Mac before launching games.")
    }
}
