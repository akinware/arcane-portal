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
                  case .trashFailed(let remaining, let reason) = uninstallError else {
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
