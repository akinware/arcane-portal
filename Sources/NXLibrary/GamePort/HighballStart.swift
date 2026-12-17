import AppKit
import GamePortKit
import NXLibraryCore

extension GamePortConsoleModel {
    /// How long to wait for Highball's single library window to appear before handing over the play link.
    private static let highballColdStartPatience: TimeInterval = 5.0
    private static let highballReopenPatience: TimeInterval = 2.0
    private static let highballPollInterval: Duration = .milliseconds(100)
    /// Short settle beat once Highball's first window is on screen so SwiftUI binds its URL handler to it
    /// instead of opening a second duplicate library window.
    private static let highballWindowSettle: Duration = .milliseconds(300)

    /// Asks Highball to start a game from its library, with the environment and settings set up there. Highball
    /// stays behind the launch screen when its link carries Highball's token; without one Highball asks the player
    /// first, so it comes to the front to show the question.
    ///
    /// When Highball is quit or has no library window open, macOS SwiftUI `WindowGroup` apps can spawn two
    /// identical windows if the app launch and the `highball://` URL event arrive together. Starting or reopening
    /// Highball first and sending the play link once its single window is up avoids that duplicate window.
    func launchHighballGame(_ game: HighballGame, title: String, hubGame: UnifiedHubGame? = nil) {
        if let hubGame { clearGameError(for: hubGame) }
        guard let app = externalEnv.highballApp, let home = externalEnv.highballHome,
              let url = HighballLibrary.playURL(for: game, home: home) else {
            let message = "Highball is not installed, so \(title) cannot start from here."
            say("✗ \(message)")
            if let hubGame {
                setGameError(
                    for: hubGame,
                    title: "Highball is not installed",
                    message: message,
                    retry: { [weak self] in self?.launchHighballGame(game, title: title, hubGame: hubGame) }
                )
            }
            return
        }
        SoundEffectService.shared.play(.launch)
        highballStartTask?.cancel()
        say(url.query == nil ? "Asked Highball to start \(title). Confirm it in Highball."
                             : "Asked Highball to start \(title)")

        let activates = url.query == nil
        let running = Self.runningHighballApplication(matching: app)

        highballStartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let alreadyHasWindow: Bool
            if let running, running.isFinishedLaunching {
                let pid = running.processIdentifier
                alreadyHasWindow = await Task.detached(priority: .utility) {
                    HubWindowProbe.hasVisibleWindow(pid: pid)
                }.value
            } else {
                alreadyHasWindow = false
            }
            guard !Task.isCancelled else { return }

            if alreadyHasWindow {
                self.deliverHighballPlayURL(url, app: app, game: game, title: title, hubGame: hubGame, activates: activates)
                return
            }

            // Highball is not running yet (or has no window open): open Highball first so its single
            // library window registers before the `highball://play/...` URL event arrives.
            let wasRunning = running != nil
            let prepConfig = NSWorkspace.OpenConfiguration()
            prepConfig.activates = activates
            do {
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: prepConfig)
            } catch {
                guard !Task.isCancelled else { return }
                // Fall back to direct URL delivery if pre-opening the app bundle failed.
                self.deliverHighballPlayURL(url, app: app, game: game, title: title, hubGame: hubGame, activates: activates)
                return
            }

            let patience = wasRunning ? Self.highballReopenPatience : Self.highballColdStartPatience
            let deadline = Date().addingTimeInterval(patience)
            var sawWindow = false
            while !Task.isCancelled && Date() < deadline {
                if let current = Self.runningHighballApplication(matching: app), current.isFinishedLaunching {
                    let pid = current.processIdentifier
                    let visible = await Task.detached(priority: .utility) {
                        HubWindowProbe.hasVisibleWindow(pid: pid)
                    }.value
                    if visible {
                        sawWindow = true
                        break
                    }
                }
                try? await Task.sleep(for: Self.highballPollInterval)
            }
            guard !Task.isCancelled else { return }
            if sawWindow {
                try? await Task.sleep(for: Self.highballWindowSettle)
                guard !Task.isCancelled else { return }
            }
            self.deliverHighballPlayURL(url, app: app, game: game, title: title, hubGame: hubGame, activates: activates)
        }
    }

    private func deliverHighballPlayURL(
        _ url: URL,
        app: URL,
        game: HighballGame,
        title: String,
        hubGame: UnifiedHubGame?,
        activates: Bool
    ) {
        let workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        let completed: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                guard let self else { return }
                self.say("✗ Highball could not start \(title): \(error.localizedDescription)")
                if let hubGame {
                    let message = GamePortErrorPresentation.message(
                        for: error,
                        fallback: "Highball could not start \(title). Open Highball to verify the game and try again."
                    )
                    self.setGameError(
                        for: hubGame,
                        title: "Could not start \(title)",
                        message: message,
                        retry: { [weak self] in self?.launchHighballGame(game, title: title, hubGame: hubGame) }
                    )
                }
            }
        }
        // Use the URL handler just as Highball's own shortcuts do when it points to the discovered copy.
        // If another app owns the scheme, send the link (and its launch token) directly to Highball.
        let handler = workspace.urlForApplication(toOpen: url)
        if handler?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path {
            workspace.open(url, configuration: configuration, completionHandler: completed)
        } else {
            workspace.open([url], withApplicationAt: app, configuration: configuration, completionHandler: completed)
        }
    }

    private static func runningHighballApplication(matching app: URL) -> NSRunningApplication? {
        let byBundleID = NSRunningApplication.runningApplications(withBundleIdentifier: HighballLibrary.bundleID)
            .first { !$0.isTerminated }
        if let byBundleID { return byBundleID }
        let targetPath = app.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.first {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == targetPath
        }
    }
}
