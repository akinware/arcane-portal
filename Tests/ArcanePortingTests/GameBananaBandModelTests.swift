import XCTest
@testable import NXLibraryCore
@testable import ArcanePorting

@MainActor
final class GameBananaBandModelTests: XCTestCase {
    private var dir: URL!
    private let http = FakeGameBananaHTTP()
    private let gameA = "0100000000010000"
    private let gameB = "0100000000020000"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("GBBand-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private var matches: GameBananaMatchStore { GameBananaMatchStore(file: dir.appendingPathComponent("matches.json")) }

    private func band() -> GameBananaBandModel {
        let client = GameBananaClient(http: http, cacheFolder: dir.appendingPathComponent("cache"), userAgent: "test")
        return GameBananaBandModel(client: client, matches: matches, userAgent: "test")
    }

    private func store(_ titleID: String) -> ModStore {
        ModStore(supportFolder: dir.appendingPathComponent("nxnative/\(titleID)"),
                 recordsFile: dir.appendingPathComponent("NXLibrary/mods/\(titleID).json"), titleID: titleID,
                 canWrite: { true }, trash: { try FileManager.default.removeItem(at: $0) })
    }

    /// Game A is matched to GameBanana game 6376, which has one mod that works.
    private func serveGameA() throws {
        try matches.set(.game(id: 6376, name: "A", profileURL: URL(string: "https://gamebanana.com/games/6376")!),
                        titleID: gameA)
        http.serve("_nPage=1&", #"{"_aMetadata": {"_bIsComplete": true}, "_aRecords": [{"_idRow": 1, "_sName": "Mod 1", "_aSubmitter": {"_sName": "A"}}]}"#)
        http.serve("Mod/1/ProfilePage", #"""
        {"_idRow": 1, "_sName": "Mod 1", "_sProfileUrl": "https://gamebanana.com/mods/1", "_aSubmitter": {"_sName": "A"},
         "_aFiles": [{"_idRow": 11, "_sFile": "f.zip", "_nFilesize": 10, "_tsDateAdded": 1700000000,
                      "_sDownloadUrl": "https://gamebanana.com/dl/11", "_sMd5Checksum": "x"}]}
        """#)
        http.serve("itemid=11&", #"[["romfs/a.bin"]]"#)
        http.serve("Util/Search", #"{"_aRecords": []}"#)
    }

    /// Game A with twelve mods that work, six on each of two pages, each with its art.
    private func serveTwelveMods() throws {
        try matches.set(.game(id: 6376, name: "A", profileURL: URL(string: "https://gamebanana.com/games/6376")!),
                        titleID: gameA)
        func page(_ ids: ClosedRange<Int>, number: Int, complete: Bool) {
            let records = ids.map { #"{"_idRow": \#($0), "_sName": "Mod \#($0)", "_aSubmitter": {"_sName": "A"}}"# }
            http.serve("_nPage=\(number)&", #"{"_aMetadata": {"_bIsComplete": \#(complete)}, "_aRecords": [\#(records.joined(separator: ","))]}"#)
        }
        page(1...6, number: 1, complete: false)
        page(7...12, number: 2, complete: true)
        for id in 1...12 {
            http.serve("Mod/\(id)/ProfilePage", #"""
            {"_idRow": \#(id), "_sName": "Mod \#(id)", "_sProfileUrl": "https://gamebanana.com/mods/\#(id)", "_aSubmitter": {"_sName": "A"},
             "_aPreviewMedia": {"_aImages": [{"_sBaseUrl": "https://images.gamebanana.com/img/ss/mods", "_sFile": "\#(id).jpg", "_sFile220": "220-\#(id).jpg"}]},
             "_aFiles": [{"_idRow": \#(id * 10 + 1), "_sFile": "f.zip", "_nFilesize": 10, "_tsDateAdded": 1700000000,
                          "_sDownloadUrl": "https://gamebanana.com/dl/\#(id * 10 + 1)", "_sMd5Checksum": "x"}]}
            """#)
            http.serve("itemid=\(id * 10 + 1)&", #"[["romfs/a.bin"]]"#)
        }
        http.serve("Util/Search", #"{"_aRecords": []}"#)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    func testAnotherGameNeverShowsThePreviousGamesMods() async throws {
        try serveGameA()
        let model = band()
        model.start(names: ["A"], store: store(gameA))
        await waitUntil { model.phase == .ready }
        XCTAssertEqual(model.available.map(\.id), [1])
        model.start(names: ["B"], store: store(gameB))
        XCTAssertEqual(model.available.map(\.id), [])
    }

    /// A mod installed from GameBanana shows in the band even when GameBanana's list leaves it out.
    func testAnInstalledModShowsEvenWhenTheListLeavesItOut() async throws {
        try serveGameA()
        http.serve("Mod/55/ProfilePage", #"""
        {"_idRow": 55, "_sName": "Renamed UI", "_sProfileUrl": "https://gamebanana.com/mods/55", "_aSubmitter": {"_sName": "B"},
         "_aFiles": [{"_idRow": 551, "_sFile": "ui.zip", "_nFilesize": 10, "_tsDateAdded": 1700000000,
                      "_sDownloadUrl": "https://gamebanana.com/dl/551", "_sMd5Checksum": "x"}]}
        """#)
        http.serve("itemid=551&", #"[["UI/romfs/a.bin"]]"#)
        let mods = store(gameA)
        let staged = dir.appendingPathComponent("staged/romfs")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try mods.adopt(staged: staged, folderName: "UI",
                       record: ModRecord(folderName: "UI", isOn: false, gameBananaModID: 55, gameBananaFileID: 540),
                       turnOn: false)
        let model = band()
        model.start(names: ["A"], store: mods)
        await waitUntil { model.phase == .ready }
        XCTAssertEqual(model.available.map(\.id), [1, 55])
    }

    func testStopForgetsTheGamesMods() async throws {
        try serveGameA()
        let model = band()
        model.start(names: ["A"], store: store(gameA))
        await waitUntil { model.phase == .ready }
        model.stop()
        XCTAssertEqual(model.available.map(\.id), [])
        XCTAssertNil(model.match)
    }

    func testStartClearsLeftoversOfAnInterruptedInstall() async throws {
        // A title no other test starts: leftovers are cleared once per game per run.
        let gameC = "0100000000030000"
        http.serve("Util/Search", #"{"_aRecords": []}"#)
        let mods = store(gameC).modsFolder
        try FileManager.default.createDirectory(at: mods.appendingPathComponent(".installing-OLD/romfs"),
                                                withIntermediateDirectories: true)
        try Data("x".utf8).write(to: mods.appendingPathComponent(".installing-OLD.download"))
        band().start(names: ["C"], store: store(gameC))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: mods.path), [])
    }

    // MARK: - Installing

    /// A mod with two files, neither with a download address: an install of either fails without the network.
    private func twoFileMod() -> AvailableMod {
        AvailableMod(id: 7, rank: 0, name: "Pack", author: "A", avatarURL: nil, images: [], thumbnailURL: nil,
                     version: "", updated: Date(timeIntervalSince1970: 1_700_000_000),
                     pageURL: URL(string: "https://gamebanana.com/mods/7")!, description: "", likes: 0, downloads: 0,
                     files: [GameBananaFile(id: 71, name: "a.zip", size: 1, downloadURL: nil, md5: ""),
                             GameBananaFile(id: 72, name: "b.zip", size: 1, downloadURL: nil, md5: "")])
    }

    /// An install is for one of the mod's files: only that file shows it, while it runs and once it has ended.
    /// Shown for the whole mod, every file of a mod with eight looked as if it were downloading.
    func testAnInstallShowsOnlyOnTheFileItIsFor() async {
        let model = band()
        model.attach(store: store(gameA))
        let mod = twoFileMod()
        model.install(mod, file: mod.files[1])
        XCTAssertEqual(model.installState(mod: mod.id, file: 72), .downloading(0))
        XCTAssertNil(model.installState(mod: mod.id, file: 71))
        XCTAssertTrue(model.isInstalling(mod.id))
        await waitUntil { model.installs[mod.id] != .downloading(0) }
        XCTAssertEqual(model.installState(mod: mod.id, file: 72), .failed(ModInstallError.download.message))
        XCTAssertNil(model.installState(mod: mod.id, file: 71))
        XCTAssertFalse(model.isInstalling(mod.id))
    }

    /// After a failed file, another file of the same mod starts its own install; the failure leaves with it.
    func testAnotherFileAfterAFailureShowsOnlyItsOwnInstall() async {
        let model = band()
        model.attach(store: store(gameA))
        let mod = twoFileMod()
        model.install(mod, file: mod.files[1])
        await waitUntil { !model.isInstalling(mod.id) }
        model.install(mod, file: mod.files[0])
        XCTAssertEqual(model.installState(mod: mod.id, file: 71), .downloading(0))
        XCTAssertNil(model.installState(mod: mod.id, file: 72))
    }

    // MARK: - Arrival

    /// The band fills calmly: a row's worth of mods beside Add mods as soon as there are five, the rest together
    /// once the search has ended, never one tile after another.
    func testModsArriveInTwoGroupsAtMost() async throws {
        try serveTwelveMods()
        let model = band()
        var counts: [Int] = []
        let watch = model.$available.sink { counts.append($0.count) }
        model.start(names: ["A"], store: store(gameA))
        await waitUntil { model.phase == .ready }
        watch.cancel()
        XCTAssertEqual(counts.filter { $0 > 0 }, [5, 12])
        XCTAssertEqual(model.available.map(\.id), Array(1...12))
    }

    /// Each group shows with its art already decoded, so no tile fills in after the others.
    func testEachGroupsArtIsReadyBeforeItShows() async throws {
        try serveTwelveMods()
        let model = band()
        var asked: [[URL]] = []
        var shownWhenAsked: [Int] = []
        model.prepareImages = { urls in
            asked.append(urls)
            shownWhenAsked.append(model.available.count)
        }
        model.start(names: ["A"], store: store(gameA))
        await waitUntil { model.phase == .ready }
        XCTAssertEqual(shownWhenAsked, [0, 5])
        XCTAssertEqual(asked.flatMap { $0 }, model.available.compactMap(\.thumbnailURL))
        XCTAssertEqual(asked.first?.count, 5)
    }

    /// Slow art holds the mods back only briefly: they show, and the art fades in when it comes.
    func testSlowArtHoldsTheModsOnlyBriefly() async throws {
        try serveTwelveMods()
        let model = band()
        model.imageWait = 0.05
        model.prepareImages = { _ in try? await Task.sleep(nanoseconds: 30_000_000_000) }
        model.start(names: ["A"], store: store(gameA))
        await waitUntil { model.phase == .ready }
        XCTAssertEqual(model.available.count, 12)
    }

    /// Art that arrives after the player moved to another game never brings the previous game's mods back.
    func testArtArrivingAfterAnotherGameStartedShowsNothing() async throws {
        try serveTwelveMods()
        let model = band()
        var release: CheckedContinuation<Void, Never>?
        model.prepareImages = { _ in await withCheckedContinuation { release = $0 } }
        model.start(names: ["A"], store: store(gameA))
        await waitUntil { release != nil }
        model.start(names: ["B"], store: store(gameB))
        release?.resume()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.available.map(\.id), [])
    }

    // MARK: - Find the game

    func testNoneOfTheseWaitsForTheSearch() async throws {
        http.serve("Util/Search", #"{"_aRecords": []}"#)
        http.delayNanoseconds = 300_000_000
        let model = band()
        model.start(names: ["B"], store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "B", using: model)
        find.activate(find.focus, using: model)
        XCTAssertNil(matches.choice(titleID: gameB))
        XCTAssertTrue(find.isOpen)
    }

    func testUpFromTheFirstRowEditsTheName() {
        let find = GameBananaFindModel()
        XCTAssertFalse(find.editing)
        XCTAssertTrue(find.move(by: -1))
        XCTAssertTrue(find.editing)
        XCTAssertTrue(find.move(by: 1))
        XCTAssertFalse(find.editing)
        XCTAssertEqual(find.focus, 0)
    }

    func testConfirmWhileEditingSearches() {
        http.delayNanoseconds = 300_000_000
        let model = band()
        model.start(names: ["B"], store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "B", using: model)
        _ = find.move(by: -1)
        find.query = "Other name"
        find.confirm(using: model)
        XCTAssertFalse(find.editing)
        XCTAssertTrue(find.searching)
        XCTAssertTrue(find.isOpen)
    }

    func testSearchPropagatesOfflineAndUnavailableErrors() async {
        let model = band()
        http.fail("Util/Search", URLError(.notConnectedToInternet))
        do {
            _ = try await model.search("Hollow Knight")
            XCTFail("expected offline error")
        } catch {
            XCTAssertEqual(error as? GameBananaError, .offline)
        }

        http.clearFailures()
        http.serve("Util/Search", "server error", status: 500)
        do {
            _ = try await model.search("Hollow Knight")
            XCTFail("expected unavailable error")
        } catch {
            XCTAssertEqual(error as? GameBananaError, .unavailable)
        }
    }

    func testFindDistinguishesErrorFromEmptyAndBlocksNoneOfTheseDuringOutage() async {
        http.serve("Util/Search", "upstream failure", status: 503)
        let model = band()
        model.attach(store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "Hollow Knight", using: model)
        await waitUntil { !find.searching }

        XCTAssertEqual(find.failure, .unavailable)
        XCTAssertFalse(find.canSelectNoneOfThese)
        XCTAssertEqual(find.rows, [.retry, .noneOfThese])
        XCTAssertEqual(find.focus, 0)

        // Attempting to activate "None of these" during an outage must not persist .noPage or close.
        find.activate(1, using: model)
        XCTAssertNil(matches.choice(titleID: gameB))
        XCTAssertTrue(find.isOpen)

        // Retry after recovery succeeds with a true empty result and enables "None of these".
        http.serve("Util/Search", #"{"_aRecords": []}"#)
        find.confirm(using: model)
        XCTAssertTrue(find.searching)
        await waitUntil { !find.searching }

        XCTAssertNil(find.failure)
        XCTAssertTrue(find.searched)
        XCTAssertTrue(find.results.isEmpty)
        XCTAssertTrue(find.canSelectNoneOfThese)
        XCTAssertEqual(find.rows, [.noneOfThese])

        find.activate(0, using: model)
        XCTAssertEqual(matches.choice(titleID: gameB), .noPage)
        XCTAssertFalse(find.isOpen)
    }

    func testFindDistinguishesOfflineAndPreservesPreviousResultsOnFailure() async {
        http.serve("Util/Search", #"{"_aRecords": [{"_idRow": 6376, "_sName": "Hollow Knight", "_sProfileUrl": "https://gamebanana.com/games/6376"}]}"#)
        let model = band()
        model.attach(store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "Hollow Knight", using: model)
        await waitUntil { !find.searching }

        XCTAssertNil(find.failure)
        XCTAssertEqual(find.results.map(\.id), [6376])
        XCTAssertTrue(find.canSelectNoneOfThese)

        // A follow-up search fails offline: previous results stay visible, Retry is focused, None of these is blocked.
        http.fail("Util/Search", URLError(.notConnectedToInternet))
        find.query = "Silksong"
        find.search(using: model)
        await waitUntil { !find.searching }

        XCTAssertEqual(find.failure, .offline)
        XCTAssertEqual(find.results.map(\.id), [6376], "previous results are preserved on failure")
        XCTAssertEqual(find.lastSuccessfulQuery, "Hollow Knight")
        XCTAssertEqual(find.submittedQuery, "Silksong")
        XCTAssertFalse(find.resultsMatchSubmittedQuery)
        XCTAssertTrue(find.resultsAreStale)
        XCTAssertFalse(find.canSelectResult)
        XCTAssertEqual(find.focus, 0, "Retry row takes focus after failure")
        XCTAssertEqual(find.rows.first, .retry)
        XCTAssertEqual(find.rows.last, .noneOfThese)
        XCTAssertFalse(find.canSelectNoneOfThese)

        find.activate(find.rows.count - 1, using: model)
        XCTAssertNil(matches.choice(titleID: gameB))
        XCTAssertTrue(find.isOpen)
    }

    func testFindBlocksStalePreviousQueryResultActivationUntilRetrySucceeds() async throws {
        let initialChoice = GameBananaChoice.game(id: 5000, name: "Original Mapping",
                                                  profileURL: URL(string: "https://gamebanana.com/games/5000")!)
        try matches.set(initialChoice, titleID: gameB)

        http.serve("Hollow", #"{"_aRecords": [{"_idRow": 6376, "_sName": "Hollow Knight", "_sProfileUrl": "https://gamebanana.com/games/6376"}]}"#)
        let model = band()
        model.attach(store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "Hollow Knight", using: model)
        await waitUntil { !find.searching }

        XCTAssertEqual(find.results.map(\.id), [6376])
        XCTAssertEqual(find.lastSuccessfulQuery, "Hollow Knight")
        XCTAssertTrue(find.resultsMatchSubmittedQuery)
        XCTAssertFalse(find.resultsAreStale)
        XCTAssertTrue(find.canSelectResult)

        // Start a different-query search that will fail: old game 6376 stays visible as stale and cannot be activated
        // either while the new request is in flight or after it fails (via tap activate or controller confirm).
        http.delayNanoseconds = 150_000_000
        http.fail("Silksong", URLError(.notConnectedToInternet))
        find.query = "Silksong"
        find.search(using: model)
        XCTAssertTrue(find.searching)
        XCTAssertTrue(find.resultsAreStale)
        XCTAssertFalse(find.resultsMatchSubmittedQuery)
        XCTAssertFalse(find.canSelectResult)

        // Attempt activation during the in-flight different-query search (controller and direct activate).
        find.activate(0, using: model)
        find.confirm(using: model)
        XCTAssertEqual(matches.choice(titleID: gameB), initialChoice)
        XCTAssertTrue(find.isOpen)

        await waitUntil { !find.searching }
        XCTAssertEqual(find.failure, .offline)
        XCTAssertEqual(find.rows.count, 3)
        XCTAssertEqual(find.rows[0], .retry)
        XCTAssertEqual(find.focus, 0)
        XCTAssertTrue(find.resultsAreStale)
        XCTAssertFalse(find.canSelectResult)

        // Move controller focus to the stale previous-query game row and try both confirm and activate.
        XCTAssertTrue(find.move(by: 1))
        XCTAssertEqual(find.focus, 1)
        find.confirm(using: model)
        find.activate(1, using: model)
        XCTAssertEqual(matches.choice(titleID: gameB), initialChoice)
        XCTAssertTrue(find.isOpen)

        // Recover and retry the failed "Silksong" query, then confirm the new mapping.
        http.delayNanoseconds = 0
        http.clearFailures()
        http.serve("Silksong", #"{"_aRecords": [{"_idRow": 9001, "_sName": "Hollow Knight: Silksong", "_sProfileUrl": "https://gamebanana.com/games/9001"}]}"#)
        XCTAssertTrue(find.move(by: -1))
        XCTAssertEqual(find.focus, 0)
        find.confirm(using: model)
        await waitUntil { !find.searching }

        XCTAssertNil(find.failure)
        XCTAssertEqual(find.results.map(\.id), [9001])
        XCTAssertEqual(find.lastSuccessfulQuery, "Silksong")
        XCTAssertTrue(find.resultsMatchSubmittedQuery)
        XCTAssertFalse(find.resultsAreStale)
        XCTAssertTrue(find.canSelectResult)
        XCTAssertEqual(find.focus, 0)

        find.confirm(using: model)
        XCTAssertEqual(matches.choice(titleID: gameB),
                       .game(id: 9001, name: "Hollow Knight: Silksong",
                             profileURL: URL(string: "https://gamebanana.com/games/9001")!))
        XCTAssertFalse(find.isOpen)
    }

    func testFindSameQueryRetryPreservesSelectableResultsWithStaleIndication() async throws {
        http.serve("Hollow", #"{"_aRecords": [{"_idRow": 6376, "_sName": "Hollow Knight", "_sProfileUrl": "https://gamebanana.com/games/6376"}]}"#)
        let model = band()
        model.attach(store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "Hollow Knight", using: model)
        await waitUntil { !find.searching }
        XCTAssertEqual(http.count("Hollow"), 1)

        // Remove the known fixture search cache file inside this test's temporary dir so the same-query retry hits FakeGameBananaHTTP.
        let cachedSearchFile = dir
            .appendingPathComponent("cache/search", isDirectory: true)
            .appendingPathComponent("\(GameBananaClient.hash("hollow knight")).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedSearchFile.path))
        try FileManager.default.removeItem(at: cachedSearchFile)

        // Retrying the same query when offline preserves previously valid results with stale indication.
        http.fail("Hollow", URLError(.notConnectedToInternet))
        find.search(using: model)
        await waitUntil { !find.searching }

        XCTAssertEqual(http.count("Hollow"), 2)
        XCTAssertEqual(find.failure, .offline)
        XCTAssertEqual(find.results.map(\.id), [6376])
        XCTAssertTrue(find.resultsMatchSubmittedQuery)
        XCTAssertTrue(find.resultsAreStale)
        XCTAssertTrue(find.canSelectResult)
        XCTAssertFalse(find.canSelectNoneOfThese)

        // Previously valid result for the same query remains selectable.
        find.activate(1, using: model)
        XCTAssertEqual(matches.choice(titleID: gameB),
                       .game(id: 6376, name: "Hollow Knight",
                             profileURL: URL(string: "https://gamebanana.com/games/6376")!))
        XCTAssertFalse(find.isOpen)
    }

    func testFindIgnoresStaleAndCancelledResponses() async {
        http.serve("First", #"{"_aRecords": [{"_idRow": 1, "_sName": "First Game"}]}"#)
        http.serve("Second", #"{"_aRecords": [{"_idRow": 2, "_sName": "Second Game"}]}"#)
        http.delayNanoseconds = 200_000_000

        let model = band()
        model.attach(store: store(gameB))
        let find = GameBananaFindModel()
        find.open(name: "First", using: model)
        await waitUntil { self.http.count("First") >= 1 }

        // Supersede the slow first search with a faster second search.
        http.delayNanoseconds = 0
        find.query = "Second"
        find.search(using: model)
        await waitUntil { !find.searching && find.results.map(\.id) == [2] }

        // Wait past the first search's delay to ensure its stale response cannot overwrite results.
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(find.results.map(\.id), [2])
        XCTAssertNil(find.failure)

        // Closing cancels an in-flight failing search without mutating state.
        http.fail("Third", URLError(.timedOut))
        http.delayNanoseconds = 150_000_000
        find.query = "Third"
        find.search(using: model)
        await waitUntil { self.http.count("Third") >= 1 }
        find.close()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(find.isOpen)
        XCTAssertFalse(find.searching)
        XCTAssertNil(find.failure)
    }
}
