import XCTest
import Combine
@testable import NXLibraryCore
@testable import ArcanePorting

final class AppSettingsStoreTests: XCTestCase {
    func testFullscreenStartupSurvivesSavingAndOldSettingsStayWindowed() throws {
        let decoder = JSONDecoder()
        let enabled = try decoder.decode(AppSettings.self, from: Data(#"{"startInFullscreen":true}"#.utf8))
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(enabled)) as? [String: Any])
        XCTAssertEqual(encoded["startInFullscreen"] as? Bool, true)
        let old = try decoder.decode(AppSettings.self, from: Data("{}".utf8))
        let oldEncoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        XCTAssertEqual(oldEncoded["startInFullscreen"] as? Bool, false)
        XCTAssertTrue(SettingsCatalog.changed(in: enabled).contains { $0.id == "startInFullscreen" && $0.group == .startUp })
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("NXSettings-\(UUID().uuidString).json")
    }

    func testDefaults() {
        let store = AppSettingsStore(fileURL: tempURL())
        XCTAssertEqual(store.settings.backgroundShade, .balanced)
        XCTAssertTrue(store.settings.readableText)
        XCTAssertFalse(store.settings.reduceMotion)
        XCTAssertTrue(store.settings.restoreLastGame)
        XCTAssertNil(store.settings.lastSelectedGameID)
        XCTAssertEqual(store.settings.gameDefaults, GameRuntimeConfig())
        XCTAssertNil(store.loadError)
    }

    func testNotifyPortingEndsDefaultsOnForOldFiles() throws {
        let url = tempURL()
        try Data("{}".utf8).write(to: url)
        XCTAssertTrue(AppSettingsStore(fileURL: url).settings.notifyPortingEnds)
    }

    func testSessionCardDefaultsOnForOldFiles() throws {
        let url = tempURL()
        try Data("{}".utf8).write(to: url)
        XCTAssertTrue(AppSettingsStore(fileURL: url).settings.showsSessionCard)
    }

    func testSessionCardChoiceSurvivesARoundTrip() throws {
        var settings = AppSettings()
        settings.showsSessionCard = false
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(back.showsSessionCard)
    }

    func testCheckAppUpdatesDefaultsOnForOldFiles() throws {
        let url = tempURL()
        try Data("{}".utf8).write(to: url)
        XCTAssertTrue(AppSettingsStore(fileURL: url).settings.checkAppUpdatesAtLaunch)
    }

    func testRoundTrip() {
        let url = tempURL()
        let store = AppSettingsStore(fileURL: url)
        store.settings.backgroundShade = .deep
        store.settings.reduceMotion = true
        store.settings.lastSelectedGameID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
        store.settings.gameDefaults.enableMetalFXUpscale = true
        store.save()

        let reloaded = AppSettingsStore(fileURL: url)
        XCTAssertEqual(reloaded.settings.backgroundShade, .deep)
        XCTAssertTrue(reloaded.settings.reduceMotion)
        XCTAssertEqual(reloaded.settings.lastSelectedGameID,
                       UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        XCTAssertTrue(reloaded.settings.gameDefaults.enableMetalFXUpscale)
    }

    @MainActor
    func testSelectingAGamePersistsOffTheMainThread() async throws {
        let url = tempURL()
        let written = expectation(description: "selection written off the main thread")
        let fileManager = ObserveSettingsWrite { onMain in
            XCTAssertFalse(onMain)
            written.fulfill()
        }
        let store = AppSettingsStore(fileURL: url, fileManager: fileManager)
        let id = UUID()
        store.rememberLastSelectedGame(id)
        XCTAssertEqual(store.lastSelectedGameID, id)
        await fulfillment(of: [written], timeout: 3)
        XCTAssertEqual(AppSettingsStore(fileURL: url).lastSelectedGameID, id)
    }

    @MainActor
    func testSelectingAGameDoesNotInvalidateSettingsObservers() {
        let store = AppSettingsStore(fileURL: tempURL())
        var publications = 0
        let observation = store.objectWillChange.sink { publications += 1 }
        store.rememberLastSelectedGame(UUID())
        store.flushPendingSelection()
        XCTAssertEqual(publications, 0, "A row move must not invalidate views observing settings")
        withExtendedLifetime(observation) {}
    }

    @MainActor
    func testQuittingAndExplicitSettingsWritesKeepTheLatestSelection() {
        let url = tempURL()
        let store = AppSettingsStore(fileURL: url)
        let first = UUID(), second = UUID(), third = UUID()
        store.rememberLastSelectedGame(first)
        store.rememberLastSelectedGame(second)
        store.flushPendingSelection()
        XCTAssertEqual(AppSettingsStore(fileURL: url).settings.lastSelectedGameID, second)

        store.rememberLastSelectedGame(third)
        store.settings.showClock = false
        store.flushPendingSelection()
        let saved = AppSettingsStore(fileURL: url).settings
        XCTAssertEqual(saved.lastSelectedGameID, third)
        XCTAssertFalse(saved.showClock)
    }

    func testCorruptFileFallsBackToDefaultsAndKeepsError() throws {
        let url = tempURL()
        try Data("{ not json".utf8).write(to: url)
        let store = AppSettingsStore(fileURL: url)
        XCTAssertEqual(store.settings, AppSettings())
        XCTAssertNotNil(store.loadError)
    }

    func testChangingDefaultsAfterAReadFailurePreservesTheUnreadableFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NXSettingsRecovery-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("settings.json")
        let unreadable = Data("{ incomplete".utf8)
        try unreadable.write(to: url)
        let store = AppSettingsStore(fileURL: url)
        store.settings.showClock = false
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertTrue(files.contains { $0 != url && (try? Data(contentsOf: $0)) == unreadable })
        XCTAssertFalse(AppSettingsStore(fileURL: url).settings.showClock)
    }

    func testUnreadableSettingsAreNotOverwrittenIfTheRecoveryCopyFails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NXSettingsCopyFailure-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("settings.json")
        let unreadable = Data("{ incomplete".utf8)
        try unreadable.write(to: url)
        let store = AppSettingsStore(fileURL: url, fileManager: RejectSettingsCopy())
        store.settings.showClock = false
        XCTAssertEqual(try Data(contentsOf: url), unreadable)
        XCTAssertNotNil(store.loadError)
    }

    func testExplicitSaveFailureIsObservableAndKeepsTheSavedValues() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(AppSettings()).write(to: url)
        let store = AppSettingsStore(fileURL: url, fileManager: RejectSettingsWrite())
        var notifications = 0
        let subscription = store.objectWillChange.sink { notifications += 1 }
        store.save()
        XCTAssertNotNil(store.loadError)
        XCTAssertGreaterThan(notifications, 0)
        XCTAssertEqual(AppSettingsStore(fileURL: url).settings, AppSettings())
        withExtendedLifetime(subscription) {}
    }

    func testPartialGameDefaultsKeepValidGlobalAndPerGameChoices() throws {
        let data = Data(#"{"backgroundShade":"deep","gameDefaults":{"enable60FPS":false,"language":"it"}}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.backgroundShade, .deep)
        XCTAssertFalse(settings.gameDefaults.enable60FPS)
        XCTAssertEqual(settings.gameDefaults.language, "it")
        XCTAssertTrue(settings.gameDefaults.rumble)
        XCTAssertEqual(settings.gameDefaults.renderScale, 1)
    }

    func testModuleKeysRoundTripUnchanged() throws {
        let kept = #"""
        {"gameDefaults":{"fullscreen":true,"language":"it","renderScale":0.75,"rumbleGain":2},
         "cloudSaves":{"folder":{"_0":"/x"}},"cloudSavesPickedFolder":"/x",
         "future":{"n":1},"showClock":false}
        """#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(kept.utf8))
        XCTAssertEqual(Set(settings.moduleValues.keys), AppSettings.moduleKeys)
        XCTAssertFalse(settings.showClock)
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(kept.utf8)) as? NSDictionary)
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? NSDictionary)
        for key in AppSettings.moduleKeys {
            XCTAssertEqual(output[key] as? NSObject, input[key] as? NSObject, key)
        }
        XCTAssertNil(output["future"], "a key nobody reads is dropped, as before")
        XCTAssertEqual(settings.cloudSaves, .folder("/x"))
        XCTAssertEqual(settings.gameDefaults.renderScale, 0.75)
    }

    func testEveryBaseKeyIsWritten() throws {
        var settings = AppSettings()
        settings.appRegion = "IT"
        settings.lastSelectedGameID = UUID()
        settings.wallpaperID = "moon"
        settings.settingsWallpaperID = "moon"
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        XCTAssertEqual(Set(output.keys), Set(AppSettings.CodingKeys.allCases.map(\.stringValue)))
    }

    func testOldJSONWithoutSpotlightFieldsDecodesDefaults() throws {
        let old = Data(#"{"backgroundShade":"deep","colorThemeID":"selene"}"#.utf8)
        let s = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertEqual(s.backgroundShade, .deep)
        XCTAssertEqual(s.spotlightCards, [.surprise, .activity, .addGame])
        XCTAssertEqual(s.spotlightOrder, [])
        XCTAssertEqual(s.startingTab, "All games")
        XCTAssertEqual(s.surprisePool, .installed)
    }

    func testModsCardIsShownAndNeverSavedWhereTheReleasedAppReadsCards() throws {
        // Older settings show the Mods card too.
        let old = Data(#"{"spotlightCards":["activity"]}"#.utf8)
        var s = try JSONDecoder().decode(AppSettings.self, from: old)
        // The Windows Games card is on by default.
        XCTAssertEqual(s.visibleSpotlightCards, [.windowsGames, .activity, .mods])
        s.visibleSpotlightCards = [.surprise, .mods]
        XCTAssertEqual(s.spotlightCards, [.surprise], "the released app cannot read a card it does not know")
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        XCTAssertFalse(json.contains(#""mods""#))
        s.visibleSpotlightCards = [.surprise]
        let back = try JSONDecoder().decode(AppSettings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(back.visibleSpotlightCards, [.surprise])
        // A list that somehow holds the card keeps it out of the saved cards.
        let stray = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"spotlightCards":["mods","addGame"]}"#.utf8))
        XCTAssertEqual(stray.spotlightCards, [.addGame])
        XCTAssertEqual(stray.visibleSpotlightCards, [.windowsGames, .mods, .addGame])
    }

    func testSettingsWithRetiredSteamGridDBKeyStillDecode() throws {
        let old = Data(#"{"backgroundShade":"deep","steamGridDbApiKey":"abc"}"#.utf8)
        let s = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertEqual(s.backgroundShade, .deep)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(s), as: UTF8.self).contains("steamGridDbApiKey"))
    }

    func testOldSettingsFileDecodesWithDefaults() throws {
        // Only keys written before the Selene fidelity pass.
        let old = Data(#"{"backgroundShade":"deep","readableText":false,"startOn":"collection"}"#.utf8)
        let s = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertEqual(s.backgroundShade, .deep)
        XCTAssertFalse(s.readableText)
        XCTAssertEqual(s.startOn, .collection)
        XCTAssertTrue(s.introAnimation)
        XCTAssertEqual(s.buttonNames, .automatic)
        XCTAssertTrue(s.viewButtonSwitches)
        XCTAssertTrue(s.interfaceSounds)
        XCTAssertEqual(s.soundVolume, 0.6)
        XCTAssertTrue(s.quietLaunch)
        XCTAssertNil(s.wallpaperID)
        XCTAssertEqual(s.backgroundSizing, .fill)
        XCTAssertTrue(s.animatedBackground)
        XCTAssertEqual(s.launchStyle, .artAndLogo)
        XCTAssertTrue(s.launchMotion)
        XCTAssertEqual(s.launchShade, .soft)
    }

    func testNewSettingsRoundTrip() throws {
        var settings = AppSettings()
        settings.introAnimation = false
        settings.viewButtonSwitches = false
        settings.interfaceSounds = false
        settings.soundVolume = 0.25
        settings.quietLaunch = false
        settings.wallpaperID = "gruvbox/2-flower-basket"
        settings.backgroundSizing = .stretch
        settings.animatedBackground = false
        settings.launchStyle = .logoOnBlack
        settings.launchMotion = false
        settings.launchShade = .dark
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: data), settings)
    }

    func testBackgroundShadeScrimsIncrease() {
        XCTAssertLessThan(BackgroundShade.light.heroScrimOpacity,
                          BackgroundShade.balanced.heroScrimOpacity)
        XCTAssertLessThan(BackgroundShade.balanced.heroScrimOpacity,
                          BackgroundShade.deep.heroScrimOpacity)
    }

    func testSpotlightScrimMultipliers() {
        XCTAssertEqual(BackgroundShade.light.scrimMultiplier, 0.7)
        XCTAssertEqual(BackgroundShade.balanced.scrimMultiplier, 1)
        XCTAssertEqual(BackgroundShade.deep.scrimMultiplier, 1.6)
    }
}

private final class RejectSettingsCopy: FileManager, @unchecked Sendable {
    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        throw CocoaError(.fileWriteNoPermission)
    }
}

private final class RejectSettingsWrite: FileManager, @unchecked Sendable {
    override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        throw CocoaError(.fileWriteNoPermission)
    }
}

private final class ObserveSettingsWrite: FileManager, @unchecked Sendable {
    let onWrite: (Bool) -> Void

    init(onWrite: @escaping (Bool) -> Void) { self.onWrite = onWrite }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        try super.moveItem(at: srcURL, to: dstURL)
        onWrite(Thread.isMainThread)
    }
}

final class SettingsSectionTests: XCTestCase {
    func testAllSectionsArePresent() {
        XCTAssertEqual(SettingsSection.allCases.map(\.title), [
            "Search", "Changed", "Start-up", "Navigation", "Spotlight", "Sound & music", "Look", "Controllers",
            "Online services", "Sources", "Games", "Storage",
            "Engines & tools", "Storefronts & bridge", "Windows storage",
            "Setup and engine", "Keys", "Folders & scans", "New games",
            "Cloud saves", "Build caches", "About", "Console"
        ])
        XCTAssertTrue(SettingsSection.allCases.allSatisfy { !$0.icon.rawValue.isEmpty })
    }

    func testSidebarGroupsInScreenOrder() {
        XCTAssertEqual(SettingsSidebarGroup.all.map(\.title), [nil, "General", "Library", "Windows (GamePort)", "Porting", "System"])
        // The sidebar's Up/Down follows the groups as drawn, and every section is in exactly one group.
        XCTAssertEqual(SettingsSidebarGroup.all.flatMap(\.sections), SettingsSection.allCases)
        XCTAssertEqual(SettingsSection.sources.group.title, "Library")
    }

    func testPortingSectionsAreNamedWithTheirGroupWhereSearchListsThem() {
        XCTAssertEqual(SettingsSection.gamePort.place, "Windows (GamePort) · Engines & tools")
        XCTAssertEqual(SettingsSection.gamePortStorefronts.place, "Windows (GamePort) · Storefronts & bridge")
        XCTAssertEqual(SettingsSection.gamePortStorage.place, "Windows (GamePort) · Windows storage")
        XCTAssertEqual(SettingsSection.library.place, "Porting · Folders & scans")
        XCTAssertEqual(SettingsSection.games.place, "Porting · New games")
        XCTAssertEqual(SettingsSection.portingStorage.place, "Porting · Build caches")
        XCTAssertEqual(SettingsSection.sources.place, "Sources")
        XCTAssertEqual(SettingsSection.look.place, "Look")
        XCTAssertEqual(SettingsSection.storage.place, "Storage")
    }

    func testStartScreenDefaultsAndDecode() throws {
        let settings = AppSettings()
        XCTAssertEqual(settings.startOn, .spotlight)
        XCTAssertEqual(settings.lastHome, .spotlight)

        // Files written before the setting existed decode to the defaults.
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.startOn, .spotlight)
        XCTAssertEqual(old.lastHome, .spotlight)

        let json = Data(#"{"startOn":"last","lastHome":"collection"}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertEqual(decoded.startOn, .last)
        XCTAssertEqual(decoded.lastHome, .collection)
        XCTAssertEqual(StartScreen.allCases, [.spotlight, .collection, .last])
    }
}
