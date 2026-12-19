import Foundation
import XCTest
@testable import NXLibraryCore

final class GamePortUninstallScopeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GamePortUninstallScopeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testPlanIncludesOnlyExistingOwnedProfileAndDepotDirectories() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/hades", isDirectory: true)
        let depotDir = gpRoot.appendingPathComponent("tools/depots/1145360", isDirectory: true)
        try fm.createDirectory(at: profileDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: depotDir, withIntermediateDirectories: true)

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )

        XCTAssertEqual(plan.targets.count, 2)
        XCTAssertEqual(plan.targets[0].kind, .profile)
        XCTAssertEqual(plan.targets[0].url.standardizedFileURL, profileDir.standardizedFileURL)
        XCTAssertEqual(plan.targets[1].kind, .steamDepot)
        XCTAssertEqual(plan.targets[1].url.standardizedFileURL, depotDir.standardizedFileURL)
    }

    func testPlanExcludesExternalInstallsAndNonOwnedDirectories() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let siblingDir = tempRoot.appendingPathComponent("GamePortExternal/profiles/hades", isDirectory: true)
        let macSteamDir = tempRoot.appendingPathComponent("Steam/steamapps/common/Hades", isDirectory: true)
        let crossOverDir = tempRoot.appendingPathComponent("CrossOver/Bottles/Steam", isDirectory: true)
        let highballDir = tempRoot.appendingPathComponent("Highball/bottles/default", isDirectory: true)
        for dir in [gpRoot, siblingDir, macSteamDir, crossOverDir, highballDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        XCTAssertFalse(GamePortUninstallScope.isOwnedPath(gpRoot, within: gpRoot))
        XCTAssertFalse(GamePortUninstallScope.isOwnedPath(siblingDir, within: gpRoot))
        XCTAssertFalse(GamePortUninstallScope.isOwnedPath(macSteamDir, within: gpRoot))
        XCTAssertFalse(GamePortUninstallScope.isOwnedPath(crossOverDir, within: gpRoot))
        XCTAssertFalse(GamePortUninstallScope.isOwnedPath(highballDir, within: gpRoot))

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: crossOverDir,
            depotDirectory: macSteamDir
        )
        XCTAssertTrue(plan.isEmpty)
    }

    func testPlanRejectsSymlinkEscapingGamePortRoot() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profilesRoot = gpRoot.appendingPathComponent("profiles", isDirectory: true)
        let externalTarget = tempRoot.appendingPathComponent("MacSteamGame", isDirectory: true)
        try fm.createDirectory(at: profilesRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalTarget, withIntermediateDirectories: true)

        let symlinkProfile = profilesRoot.appendingPathComponent("escaped", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkProfile, withDestinationURL: externalTarget)

        XCTAssertFalse(GamePortUninstallScope.isOwnedPath(symlinkProfile, within: gpRoot))

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: symlinkProfile,
            depotDirectory: nil
        )
        XCTAssertTrue(plan.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: externalTarget.path))
    }

    func testRemoveOwnedTargetsDeletesOwnedFoldersAndPreservesExternal() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/celeste", isDirectory: true)
        let depotDir = gpRoot.appendingPathComponent("tools/depots/504230", isDirectory: true)
        let macSteamDir = tempRoot.appendingPathComponent("Steam/steamapps/common/Celeste", isDirectory: true)
        for dir in [profileDir, depotDir, macSteamDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )
        let removed = try GamePortUninstallScope.removeOwnedTargets(plan, within: gpRoot)

        XCTAssertEqual(removed.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: profileDir.path))
        XCTAssertFalse(fm.fileExists(atPath: depotDir.path))
        XCTAssertTrue(fm.fileExists(atPath: macSteamDir.path))
    }

    func testRemoveOwnedTargetsThrowsForUnownedTargetWithoutDeleting() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let externalDir = tempRoot.appendingPathComponent("Highball/bottles/mygame", isDirectory: true)
        try fm.createDirectory(at: gpRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let forgedPlan = GamePortUninstallPlan(targets: [
            GamePortUninstallTarget(kind: .profile, url: externalDir, label: "External")
        ])

        XCTAssertThrowsError(try GamePortUninstallScope.removeOwnedTargets(forgedPlan, within: gpRoot)) { error in
            XCTAssertEqual(error as? GamePortUninstallError, .outsideGamePortRoot(externalDir.path))
        }
        XCTAssertTrue(fm.fileExists(atPath: externalDir.path))
    }

    func testValidateOwnedTargetsAbortsBeforeDeletingEarlierValidTarget() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let ownedDir = gpRoot.appendingPathComponent("profiles/hades", isDirectory: true)
        let externalDir = tempRoot.appendingPathComponent("Steam/steamapps/common/Hades", isDirectory: true)
        try fm.createDirectory(at: ownedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let mixedPlan = GamePortUninstallPlan(targets: [
            GamePortUninstallTarget(kind: .profile, url: ownedDir, label: "GamePort profile"),
            GamePortUninstallTarget(kind: .steamDepot, url: externalDir, label: "External")
        ])

        XCTAssertThrowsError(try GamePortUninstallScope.removeOwnedTargets(mixedPlan, within: gpRoot)) { error in
            XCTAssertEqual(error as? GamePortUninstallError, .outsideGamePortRoot(externalDir.path))
        }
        XCTAssertThrowsError(try GamePortUninstallScope.trashOwnedTargets(mixedPlan, within: gpRoot)) { error in
            XCTAssertEqual(error as? GamePortUninstallError, .outsideGamePortRoot(externalDir.path))
        }
        XCTAssertTrue(fm.fileExists(atPath: ownedDir.path))
        XCTAssertTrue(fm.fileExists(atPath: externalDir.path))
    }

    func testTrashOwnedTargetsMovesOwnedFoldersAndReportsRemainingOnFailure() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/celeste", isDirectory: true)
        let depotDir = gpRoot.appendingPathComponent("tools/depots/504230", isDirectory: true)
        let trashBin = tempRoot.appendingPathComponent("FakeTrash", isDirectory: true)
        for dir in [profileDir, depotDir, trashBin] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )
        XCTAssertTrue(plan.includesProfile)

        // Simulate Trash succeeding for profileDir and failing for depotDir.
        XCTAssertThrowsError(
            try GamePortUninstallScope.trashOwnedTargets(plan, within: gpRoot) { url in
                if url.standardizedFileURL == profileDir.standardizedFileURL {
                    let dest = trashBin.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                    try fm.moveItem(at: url, to: dest)
                    return dest
                }
                throw CocoaError(.featureUnsupported)
            }
        ) { error in
            guard let uninstallError = error as? GamePortUninstallError,
                  case .trashFailed(let remaining, let reason, _) = uninstallError else {
                return XCTFail("Expected .trashFailed, got \(error)")
            }
            XCTAssertFalse(reason.isEmpty)
            XCTAssertEqual(remaining.targets.count, 1)
            XCTAssertEqual(remaining.targets.first?.kind, .steamDepot)
            XCTAssertEqual(remaining.targets.first?.url.standardizedFileURL, depotDir.standardizedFileURL)
            XCTAssertFalse(remaining.includesProfile)
        }

        XCTAssertFalse(fm.fileExists(atPath: profileDir.path))
        XCTAssertTrue(fm.fileExists(atPath: depotDir.path))
    }

    func testExecutePreservesSavesByDefaultBeforeTrashingProfile() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-title", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/MyGame/slot1.sav")
        let appDataSave = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/AppData/Roaming/MyGame/settings.bin")
        let snapshotFile = profileDir.appendingPathComponent("snapshots/2026-12-18/marker.txt")
        let depotDir = gpRoot.appendingPathComponent("tools/depots/1145360", isDirectory: true)
        let trashBin = tempRoot.appendingPathComponent("FakeTrash", isDirectory: true)

        for dir in [
            saveFile.deletingLastPathComponent(),
            appDataSave.deletingLastPathComponent(),
            snapshotFile.deletingLastPathComponent(),
            depotDir,
            trashBin,
        ] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let savePayload = Data("disposable-save-progress-42".utf8)
        let appDataPayload = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try savePayload.write(to: saveFile)
        try appDataPayload.write(to: appDataSave)
        try Data("snap".utf8).write(to: snapshotFile)

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )

        var trashedNames: [String] = []
        let result = try GamePortUninstallScope.execute(
            plan,
            within: gpRoot,
            mode: .trash,
            preserveSaves: true,
            stopProfile: { true },
            trashHandler: { url in
                trashedNames.append(url.lastPathComponent)
                let dest = trashBin.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)", isDirectory: true)
                try fm.moveItem(at: url, to: dest)
                return dest
            }
        )

        XCTAssertEqual(result.removedURLs.count, 2)
        XCTAssertEqual(Set(trashedNames), Set(["disposable-title", "1145360"]))
        XCTAssertFalse(fm.fileExists(atPath: profileDir.path))
        XCTAssertFalse(fm.fileExists(atPath: depotDir.path))

        let preservedUsers = try XCTUnwrap(result.preservedSavesURL)
        XCTAssertTrue(GamePortUninstallScope.isOwnedPath(preservedUsers, within: gpRoot))
        XCTAssertEqual(
            try Data(contentsOf: preservedUsers.appendingPathComponent("steamuser/Documents/MyGame/slot1.sav")),
            savePayload
        )
        XCTAssertEqual(
            try Data(contentsOf: preservedUsers.appendingPathComponent("steamuser/AppData/Roaming/MyGame/settings.bin")),
            appDataPayload
        )
    }

    func testExecuteOptOutSkipsSavePreservation() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-optout", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/save.dat")
        let trashBin = tempRoot.appendingPathComponent("FakeTrash", isDirectory: true)
        try fm.createDirectory(at: saveFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: trashBin, withIntermediateDirectories: true)
        try Data("optout".utf8).write(to: saveFile)

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: nil
        )

        let result = try GamePortUninstallScope.execute(
            plan,
            within: gpRoot,
            mode: .trash,
            preserveSaves: false,
            stopProfile: { true },
            trashHandler: { url in
                let dest = trashBin.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                try fm.moveItem(at: url, to: dest)
                return dest
            }
        )

        XCTAssertNil(result.preservedSavesURL)
        XCTAssertFalse(fm.fileExists(atPath: profileDir.path))
        XCTAssertFalse(fm.fileExists(atPath: GamePortUninstallScope.preservedSavesRoot(within: gpRoot).path))
    }

    func testExecuteTrashFailureCancelingPermanentFallbackKeepsRemainingTargetsIntact() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-cancel", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Saved Games/slot.sav")
        let depotDir = gpRoot.appendingPathComponent("tools/depots/777001", isDirectory: true)
        try fm.createDirectory(at: saveFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: depotDir, withIntermediateDirectories: true)
        let payload = Data("keep-me-on-cancel".utf8)
        try payload.write(to: saveFile)

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )

        var capturedRemaining: GamePortUninstallPlan?
        var capturedPreserved: URL?
        XCTAssertThrowsError(
            try GamePortUninstallScope.execute(
                plan,
                within: gpRoot,
                mode: .trash,
                preserveSaves: true,
                stopProfile: { true },
                trashHandler: { _ in
                    throw CocoaError(.featureUnsupported)
                }
            )
        ) { error in
            guard let uninstallError = error as? GamePortUninstallError,
                  case .trashFailed(let remaining, _, let preservedSavesURL) = uninstallError else {
                return XCTFail("Expected .trashFailed, got \(error)")
            }
            capturedRemaining = remaining
            capturedPreserved = preservedSavesURL
        }

        // User cancels the permanent fallback dialog: nothing is permanently deleted.
        XCTAssertEqual(capturedRemaining?.targets.count, 2)
        XCTAssertNotNil(capturedPreserved)
        XCTAssertTrue(fm.fileExists(atPath: profileDir.path))
        XCTAssertTrue(fm.fileExists(atPath: depotDir.path))
        XCTAssertEqual(try Data(contentsOf: saveFile), payload)

        // If user instead confirms permanent fallback, only remaining targets are removed and preserved saves stay intact.
        let remaining = try XCTUnwrap(capturedRemaining)
        let permanentResult = try GamePortUninstallScope.execute(
            remaining,
            within: gpRoot,
            mode: .permanent,
            preserveSaves: true,
            alreadyPreservedSavesURL: capturedPreserved,
            stopProfile: { true }
        )
        XCTAssertEqual(permanentResult.removedURLs.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: profileDir.path))
        XCTAssertFalse(fm.fileExists(atPath: depotDir.path))
        let preservedUsers = try XCTUnwrap(permanentResult.preservedSavesURL)
        XCTAssertEqual(
            try Data(contentsOf: preservedUsers.appendingPathComponent("steamuser/Saved Games/slot.sav")),
            payload
        )
    }

    func testExecuteAbortsOnMissingOrDisconnectedDriveBeforeTouchingAnything() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-drive", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/save.sav")
        try fm.createDirectory(at: saveFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("drive-save".utf8).write(to: saveFile)

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: nil
        )

        // 1. Disconnected volume reported by reachability check.
        var stopCalled = false
        var trashCalled = false
        XCTAssertThrowsError(
            try GamePortUninstallScope.execute(
                plan,
                within: gpRoot,
                mode: .trash,
                preserveSaves: true,
                isVolumeReachable: { _ in false },
                stopProfile: { stopCalled = true; return true },
                trashHandler: { _ in trashCalled = true; return nil }
            )
        ) { error in
            XCTAssertEqual(error as? GamePortUninstallError, .driveUnavailable(gpRoot.path))
        }
        XCTAssertFalse(stopCalled)
        XCTAssertFalse(trashCalled)
        XCTAssertTrue(fm.fileExists(atPath: saveFile.path))

        // 2. Target vanished after plan creation (e.g. drive ejected mid-confirmation).
        let vanishedDir = gpRoot.appendingPathComponent("profiles/vanished-drive-title", isDirectory: true)
        let vanishedPlan = GamePortUninstallPlan(targets: [
            GamePortUninstallTarget(kind: .profile, url: vanishedDir, label: "GamePort profile")
        ])
        XCTAssertThrowsError(
            try GamePortUninstallScope.execute(
                vanishedPlan,
                within: gpRoot,
                mode: .trash,
                preserveSaves: true,
                stopProfile: { stopCalled = true; return true }
            )
        ) { error in
            XCTAssertEqual(error as? GamePortUninstallError, .driveUnavailable(vanishedDir.path))
        }
        XCTAssertFalse(stopCalled)
    }

    func testExecuteAbortsOnFailedStopWithoutPreservingOrDeletingFiles() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)
        let profileDir = gpRoot.appendingPathComponent("profiles/disposable-running", isDirectory: true)
        let saveFile = profileDir.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/running.sav")
        let depotDir = gpRoot.appendingPathComponent("tools/depots/888001", isDirectory: true)
        try fm.createDirectory(at: saveFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: depotDir, withIntermediateDirectories: true)
        let payload = Data("still-running".utf8)
        try payload.write(to: saveFile)

        let plan = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: profileDir,
            depotDirectory: depotDir
        )

        // 1. Stop reports the profile is still running.
        var trashCalled = false
        XCTAssertThrowsError(
            try GamePortUninstallScope.execute(
                plan,
                within: gpRoot,
                mode: .trash,
                preserveSaves: true,
                stopProfile: { false },
                trashHandler: { _ in trashCalled = true; return nil }
            )
        ) { error in
            XCTAssertEqual(error as? GamePortUninstallError, .profileStillRunning("disposable-running"))
        }
        XCTAssertFalse(trashCalled)
        XCTAssertTrue(fm.fileExists(atPath: profileDir.path))
        XCTAssertTrue(fm.fileExists(atPath: depotDir.path))
        XCTAssertEqual(try Data(contentsOf: saveFile), payload)
        XCTAssertFalse(fm.fileExists(atPath: GamePortUninstallScope.preservedSavesRoot(within: gpRoot).path))

        // 2. Stop throws an error.
        struct StopFailure: Error {}
        XCTAssertThrowsError(
            try GamePortUninstallScope.execute(
                plan,
                within: gpRoot,
                mode: .trash,
                preserveSaves: true,
                stopProfile: { throw StopFailure() },
                trashHandler: { _ in trashCalled = true; return nil }
            )
        ) { error in
            XCTAssertTrue(error is StopFailure)
        }
        XCTAssertFalse(trashCalled)
        XCTAssertTrue(fm.fileExists(atPath: profileDir.path))
        XCTAssertTrue(fm.fileExists(atPath: depotDir.path))
    }

    func testUninstallingOneTitleNeverTouchesAnyOtherTitlesSaves() throws {
        let fm = FileManager.default
        let gpRoot = tempRoot.appendingPathComponent("GamePort", isDirectory: true)

        // Title A: disposable target being uninstalled
        let titleAProfile = gpRoot.appendingPathComponent("profiles/title-a", isDirectory: true)
        let titleASave = titleAProfile.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/TitleA/save.dat")
        let titleADepot = gpRoot.appendingPathComponent("tools/depots/100001", isDirectory: true)

        // Title B: another GamePort Windows title (profile, saves, snapshot, depot, and prior preserved saves)
        let titleBProfile = gpRoot.appendingPathComponent("profiles/title-b", isDirectory: true)
        let titleBSave = titleBProfile.appendingPathComponent("prefix/drive_c/users/steamuser/Documents/TitleB/save.dat")
        let titleBSnapshot = titleBProfile.appendingPathComponent("snapshots/2026-12-18/prefix.bin")
        let titleBDepot = gpRoot.appendingPathComponent("tools/depots/200002", isDirectory: true)
        let titleBPreservedSave = gpRoot.appendingPathComponent("preserved-saves/title-b/20261201-000000/users/steamuser/Documents/TitleB/old.dat")

        // Title C: external Mac Steam / Switch / CrossOver / Highball saves outside GamePort root
        let externalSwitchSave = tempRoot.appendingPathComponent("nxnative/saves/0100000000000001/save/progress.bin")
        let externalCrossOverSave = tempRoot.appendingPathComponent("CrossOver/Bottles/OtherTitle/drive_c/users/crossover/Documents/save.bin")
        let trashBin = tempRoot.appendingPathComponent("FakeTrash", isDirectory: true)

        for file in [titleASave, titleBSave, titleBSnapshot, titleBPreservedSave, externalSwitchSave, externalCrossOverSave] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        for dir in [titleADepot, titleBDepot, trashBin] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let titleAPayload = Data("title-a-save".utf8)
        let titleBPayload = Data("title-b-save-must-not-change".utf8)
        let titleBSnapPayload = Data("title-b-snap".utf8)
        let titleBPreservedPayload = Data("title-b-old-preserved".utf8)
        let switchPayload = Data("switch-save-untouched".utf8)
        let crossOverPayload = Data("crossover-save-untouched".utf8)

        try titleAPayload.write(to: titleASave)
        try titleBPayload.write(to: titleBSave)
        try titleBSnapPayload.write(to: titleBSnapshot)
        try titleBPreservedPayload.write(to: titleBPreservedSave)
        try switchPayload.write(to: externalSwitchSave)
        try crossOverPayload.write(to: externalCrossOverSave)

        let planA = GamePortUninstallScope.plan(
            gamePortRoot: gpRoot,
            profileDirectory: titleAProfile,
            depotDirectory: titleADepot
        )
        let result = try GamePortUninstallScope.execute(
            planA,
            within: gpRoot,
            mode: .trash,
            preserveSaves: true,
            stopProfile: { true },
            trashHandler: { url in
                let dest = trashBin.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)", isDirectory: true)
                try fm.moveItem(at: url, to: dest)
                return dest
            }
        )

        // Title A removed + its own saves preserved
        XCTAssertFalse(fm.fileExists(atPath: titleAProfile.path))
        XCTAssertFalse(fm.fileExists(atPath: titleADepot.path))
        let preservedA = try XCTUnwrap(result.preservedSavesURL)
        XCTAssertEqual(
            try Data(contentsOf: preservedA.appendingPathComponent("steamuser/Documents/TitleA/save.dat")),
            titleAPayload
        )

        // Title B and external titles completely untouched
        XCTAssertEqual(try Data(contentsOf: titleBSave), titleBPayload)
        XCTAssertEqual(try Data(contentsOf: titleBSnapshot), titleBSnapPayload)
        XCTAssertTrue(fm.fileExists(atPath: titleBDepot.path))
        XCTAssertEqual(try Data(contentsOf: titleBPreservedSave), titleBPreservedPayload)
        XCTAssertEqual(try Data(contentsOf: externalSwitchSave), switchPayload)
        XCTAssertEqual(try Data(contentsOf: externalCrossOverSave), crossOverPayload)
    }

    func testProfileStillRunningErrorHasClearDescription() {
        let error = GamePortUninstallError.profileStillRunning("hades")
        XCTAssertTrue(error.localizedDescription.contains("Stop All Windows Apps"))
    }

    func testBlockReasonGuardsBusyActiveLaunchAndActiveDownload() {
        XCTAssertEqual(
            GamePortUninstallScope.blockReason(
                busy: "Snapshot hades",
                activeLaunchProfileID: nil,
                isLaunchActive: false,
                targetProfileID: "hades",
                activeDownloadAppID: nil,
                isDownloadActive: false,
                targetAppID: 1145360
            ),
            .busy("Snapshot hades")
        )

        XCTAssertEqual(
            GamePortUninstallScope.blockReason(
                busy: nil,
                activeLaunchProfileID: "hades",
                isLaunchActive: true,
                targetProfileID: "hades",
                activeDownloadAppID: nil,
                isDownloadActive: false,
                targetAppID: 1145360
            ),
            .gameActive
        )

        XCTAssertEqual(
            GamePortUninstallScope.blockReason(
                busy: nil,
                activeLaunchProfileID: nil,
                isLaunchActive: false,
                targetProfileID: "hades",
                activeDownloadAppID: 1145360,
                isDownloadActive: true,
                targetAppID: 1145360
            ),
            .downloadActive
        )

        // Unrelated active launch or download does not block a different game.
        XCTAssertNil(
            GamePortUninstallScope.blockReason(
                busy: nil,
                activeLaunchProfileID: "other-profile",
                isLaunchActive: true,
                targetProfileID: "hades",
                activeDownloadAppID: 999999,
                isDownloadActive: true,
                targetAppID: 1145360
            )
        )
    }
}
