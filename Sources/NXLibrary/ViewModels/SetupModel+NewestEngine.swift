import ArcanePorting
import Foundation
import NXLibraryCore

/// Settings → Setup and engine, Newest engine: the player may build with nxnative main before Arcane has tested it.
/// Never automatic (AGENTS.md): only these two actions move the checkout away from, or back to, the tested pin.
extension SetupModel {
    /// The commit the gate expects and builds record: the player's newest engine, else the tested pin.
    var activeEngineCommit: String { newestEngineChoice?.commit ?? app.pinnedEngineCommit }

    var usesNewestEngine: Bool { newestEngineChoice != nil }

    /// Upstream main, when it is ahead of the tested pin and not already the engine in use.
    var newestEngineOffer: UpstreamStatus? {
        guard case .loaded(let status) = upstreamState, status.newCommitsCount > 0,
              status.upstreamCommit != newestEngineChoice?.commit else { return nil }
        return status
    }

    /// Reads main's lock after an Upstream check, so the row can say in advance whether main needs a newer app.
    func checkNewestEngineReadiness(_ status: UpstreamStatus) {
        newestEngineReadiness = nil
        guard status.newCommitsCount > 0 else { return }
        let repo = URL(fileURLWithPath: nxnativePath)
        let pinned = app.pinnedEngineCommit
        Task { @MainActor [weak self] in
            let lock = await NewestEngine.fetchLock(commit: status.upstreamCommit)
            let tested = await Task.detached { NewestEngineSwitcher(repo: repo).lockMetal(at: pinned) }.value
                ?? ToolchainRequirements.current.fallbackMetal
            guard let self, case .loaded(let current) = self.upstreamState,
                  current.upstreamCommit == status.upstreamCommit else { return }
            self.newestEngineReadiness = NewestEngine.readiness(newestLock: lock, testedMetal: tested)
        }
    }

    /// The Newest engine row's buttons: Use newest, or Update beside Back to tested once main has moved on.
    var newestEngineActions: [NewestEngineAction] {
        NewestEngine.actions(choice: newestEngineChoice, main: newestEngineOffer?.upstreamCommit,
                             readiness: newestEngineReadiness)
    }

    var canSwitchEngine: Bool {
        isNxnativeValid && !isSwitchingEngine && !app.isBuilding && !app.isUpdatingApp
    }

    /// Moves the engine to upstream main and turns the untested-toolchain override on. While the newest engine is
    /// already in use this is Update: the checkout moves to the newer main and the override's origin is kept.
    func useNewestEngine() {
        guard canSwitchEngine, let status = newestEngineOffer else { return }
        if case .needsNewerApp = newestEngineReadiness { return }
        let repo = URL(fileURLWithPath: nxnativePath)
        let pinned = app.pinnedEngineCommit
        let commit = status.upstreamCommit
        let ahead = status.newCommitsCount
        isSwitchingEngine = true
        newestEngineProblem = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let switcher = NewestEngineSwitcher(repo: repo)
            let tested = switcher.lockMetal(at: pinned) ?? ToolchainRequirements.current.fallbackMetal
            let result = Result { try switcher.useNewest(commit: commit, testedMetal: tested) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSwitchingEngine = false
                switch result {
                case .success:
                    let previous = self.newestEngineChoice
                    let turnedOn = !self.allowUntestedToolchain || previous?.turnedOnOverride == true
                    self.allowUntestedToolchain = true
                    self.newestEngineChoice = NewestEngineChoice(commit: commit, aheadBy: ahead, turnedOnOverride: turnedOn)
                    let message: String
                    if let previous {
                        message = L10n.format("Engine updated from %@ to nxnative main %@ (%@); builds are recorded as untested.",
                                              [previous.shortCommit, String(commit.prefix(7)), NewestEngineCopy.ahead(ahead)])
                    } else {
                        message = L10n.format("Engine switched to nxnative main %@ (%@); builds are recorded as untested.",
                                              [String(commit.prefix(7)), NewestEngineCopy.ahead(ahead)])
                    }
                    self.app.logs.append(LogEntry(level: .warning, message: message))
                case .failure(let error):
                    if case NewestEngineError.needsNewerApp(let metal) = error {
                        self.newestEngineReadiness = .needsNewerApp(metal: metal)
                    }
                    self.newestEngineProblem = error.localizedDescription
                    self.app.logs.append(LogEntry(level: .warning, message: L10n.format("Newest engine: %@", [String(describing: error.localizedDescription)])))
                }
                self.refreshCompatibility()
            }
        }
    }

    /// Returns the engine to the tested pin; the override goes back off if the choice turned it on.
    func useTestedEngine() {
        guard canSwitchEngine, usesNewestEngine else { return }
        let repo = URL(fileURLWithPath: nxnativePath)
        let pinned = app.pinnedEngineCommit
        isSwitchingEngine = true
        newestEngineProblem = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try NewestEngineSwitcher(repo: repo).useTested(pinned: pinned) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSwitchingEngine = false
                switch result {
                case .success:
                    self.forgetNewestEngine()
                    self.app.logs.append(LogEntry(level: .info, message: L10n.format("Engine back to the tested %@.", [String(describing: pinned.prefix(7))])))
                case .failure(let error):
                    self.newestEngineProblem = error.localizedDescription
                    self.app.logs.append(LogEntry(level: .warning, message: L10n.format("Back to tested: %@", [String(describing: error.localizedDescription)])))
                }
                self.refreshCompatibility()
            }
        }
    }

    /// Drops the choice once the checkout is no longer at it.
    func forgetNewestEngine() {
        guard let choice = newestEngineChoice else { return }
        newestEngineChoice = nil
        if choice.turnedOnOverride { self.allowUntestedToolchain = false }
    }
}
