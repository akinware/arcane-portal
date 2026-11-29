import AppKit
import GamePortKit

extension GamePortConsoleModel {
    /// Asks Highball to start a game from its library, with the environment and settings set up there. Highball
    /// stays behind the launch screen when its link carries Highball's token; without one Highball asks the player
    /// first, so it comes to the front to show the question.
    func launchHighballGame(_ game: HighballGame, title: String) {
        guard let app = externalEnv.highballApp, let home = externalEnv.highballHome,
              let url = HighballLibrary.playURL(for: game, home: home) else {
            say("✗ Highball is not installed, so \(title) cannot start from here")
            return
        }
        SoundEffectService.shared.play(.launch)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = url.query == nil
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in self?.say("✗ Highball could not start \(title): \(error.localizedDescription)") }
        }
        say(url.query == nil ? "Asked Highball to start \(title). Confirm it in Highball."
                             : "Asked Highball to start \(title)")
    }
}
