import XCTest
@testable import NXLibraryCore
@testable import ArcanePorting

final class AvailableModsFinderTests: XCTestCase {
    private var dir: URL!
    private let http = FakeGameBananaHTTP()
    private let tid = "0100000000010000"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("GBFinder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func finder(want: Int = 12, maxScanned: Int = 60, perPage: Int = 20,
                        installed: [Int] = []) -> AvailableModsFinder {
        let client = GameBananaClient(http: http, cacheFolder: dir.appendingPathComponent("cache"), userAgent: "test")
        return AvailableModsFinder(client: client, titleID: tid, want: want, maxScanned: maxScanned, perPage: perPage,
                                   installed: installed)
    }

    private func summary(_ id: Int, rated: Bool = false) -> String {
        #"{"_idRow": \#(id), "_sName": "Mod \#(id)", "_bHasContentRatings": \#(rated), "_aSubmitter": {"_sName": "A"}}"#
    }

    private func page(_ ids: [Int], rated: Set<Int> = [], complete: Bool, number: Int = 1) {
        let records = ids.map { summary($0, rated: rated.contains($0)) }.joined(separator: ",")
        http.serve("_nPage=\(number)&", #"{"_aMetadata": {"_bIsComplete": \#(complete)}, "_aRecords": [\#(records)]}"#)
    }

    /// A profile whose files are `(fileID, paths)`; each file's listing is served too.
    private func profile(_ id: Int, files: [(Int, [String])], requirements: String = "[]", dates: [Int: Int] = [:]) {
        let list = files.map { file in
            let timestamp = dates[file.0] ?? (1_700_000_000 + file.0)
            return #"{"_idRow": \#(file.0), "_sFile": "f\#(file.0).zip", "_nFilesize": 10, "_tsDateAdded": \#(timestamp), "_sDownloadUrl": "https://gamebanana.com/dl/\#(file.0)", "_sMd5Checksum": "x"}"#
        }.joined(separator: ",")
        http.serve("Mod/\(id)/ProfilePage", #"""
        {"_idRow": \#(id), "_sName": "Mod \#(id)", "_sProfileUrl": "https://gamebanana.com/mods/\#(id)",
         "_sText": "Hello<br>world", "_aSubmitter": {"_sName": "Author \#(id)"},
         "_aPreviewMedia": {"_aImages": [{"_sBaseUrl": "https://images.gamebanana.com/img/ss/mods", "_sFile": "\#(id).jpg", "_sFile220": "220-\#(id).jpg"}]},
         "_aRequirements": \#(requirements), "_aFiles": [\#(list)]}
        """#)
        for file in files {
            let paths = file.1.map { "\"\($0)\"" }.joined(separator: ",")
            http.serve("itemid=\(file.0)&", "[[\(paths)]]")
        }
    }

    private func collect(_ finder: AvailableModsFinder, gameID: Int = 6376) async throws -> [AvailableMod] {
        var mods: [AvailableMod] = []
        for try await mod in finder.stream(gameID: gameID) { mods.append(mod) }
        return mods
    }

    func testYieldsOnlyWorkingModsInRankOrder() async throws {
        page([1, 2, 3, 4], rated: [3], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["exefs/main.npdm"])])
        profile(3, files: [(31, ["romfs/a.bin"])])
        profile(4, files: [(41, ["romfs/b.bin"]), (42, ["60fps.pchtxt"])])
        let mods = try await collect(finder()).sorted { $0.rank < $1.rank }
        XCTAssertEqual(mods.map(\.id), [1, 4])
        XCTAssertEqual(mods[1].files.map(\.id), [41])
        XCTAssertEqual(mods[0].author, "Author 1")
        XCTAssertEqual(mods[0].description, "Hello\nworld")
        XCTAssertEqual(mods[0].pageURL, URL(string: "https://gamebanana.com/mods/1"))
        XCTAssertEqual(mods[0].thumbnailURL, URL(string: "https://images.gamebanana.com/img/ss/mods/220-1.jpg"))
        XCTAssertEqual(mods.map(\.rank), [0, 3])
        XCTAssertEqual(http.count("Mod/3/ProfilePage"), 0)
    }

    /// A mod that needs a loader is never listed; one with other requirements is, and carries them for its panel.
    func testModsNeedingALoaderAreLeftOutAndOthersCarryTheirRequirements() async throws {
        page([1, 2], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])], requirements: #"[["Trinity Mod Loader", "https://gamebanana.com/updates/1"]]"#)
        profile(2, files: [(21, ["romfs/a.bin"])], requirements: #"[["Hacked switch", ""], ["Super Mario Odyssey v1.3", ""]]"#)
        let mods = try await collect(finder())
        XCTAssertEqual(mods.map(\.id), [2])
        XCTAssertEqual(mods[0].requirements, [GameBananaRequirement(name: "Super Mario Odyssey v1.3", isOptional: false)])
        XCTAssertEqual(http.count("itemid=11&"), 0, "a hidden mod's files are not even listed")
    }

    /// An installed mod GameBanana's list leaves out for a while (an update waiting for approval) is read from its
    /// own page, so the player still sees it, and its Update. It comes after the listed mods.
    func testAnInstalledModMissingFromTheListIsReadFromItsPage() async throws {
        page([1], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(77, files: [(771, ["Pack/romfs/a.bin"])])
        let mods = try await collect(finder(installed: [77]))
        XCTAssertEqual(mods.map(\.id), [1, 77])
        XCTAssertGreaterThan(mods[1].rank, mods[0].rank)
        XCTAssertEqual(mods[1].files.map(\.id), [771])
    }

    /// An installed mod past the band's cut (twelve mods) is listed too, once.
    func testAnInstalledModPastTheCutIsListedOnce() async throws {
        page([1, 2], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["romfs/a.bin"])])
        let mods = try await collect(finder(want: 1, installed: [1, 2]))
        XCTAssertEqual(mods.map(\.id), [1, 2])
    }

    /// An installed mod that no longer works or is gone from GameBanana stays out, and the others still come.
    func testAnInstalledModThatNoLongerWorksOrIsGoneStaysOut() async throws {
        page([1], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(78, files: [(781, ["exefs/main.npdm"])])
        http.serve("Mod/79/ProfilePage", "gone", status: 404)
        let mods = try await collect(finder(installed: [78, 79]))
        XCTAssertEqual(mods.map(\.id), [1])
    }

    func testStopsAtWant() async throws {
        page([1, 2, 3, 4, 5], complete: false)
        for id in 1...5 { profile(id, files: [(id * 10, ["romfs/a"])]) }
        let mods = try await collect(finder(want: 2)).sorted { $0.rank < $1.rank }
        XCTAssertEqual(mods.map(\.id), [1, 2])
        XCTAssertEqual(mods.map(\.rank), [0, 1])
        XCTAssertEqual(http.count("_nPage=2&"), 0)
    }

    func testMultiFileArchiveChecksOverlapAndKeepNewestFirst() async throws {
        page([1], complete: true)
        profile(1, files: [
            (11, ["romfs/a.bin"]),
            (12, ["romfs/b.bin"]),
            (13, ["exefs/main.npdm"]),
            (14, ["romfs/unavailable.bin"]),
            (15, ["romfs/d.bin"]),
            (16, ["romfs/e.bin"]),
        ])
        http.serve("itemid=14&", "busy", status: 503)
        http.delay("Core/Item/Data", nanoseconds: 80_000_000)
        http.trackConcurrency("Core/Item/Data")
        let start = Date()
        let mods = try await collect(finder())
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(mods.map(\.id), [1])
        XCTAssertEqual(mods[0].files.map(\.id), [16, 15, 12, 11])
        XCTAssertGreaterThan(http.highWater(for: "Core/Item/Data"), 1, "per-file archive checks must overlap in flight")
        XCTAssertLessThanOrEqual(http.highWater(for: "Core/Item/Data"), 4, "must respect GameBananaGate 4-request limit")
        XCTAssertLessThan(elapsed, 0.40, "6 files at 80ms each should complete faster than sequential 480ms")
    }

    func testSlowModDoesNotBlockFasterModsOnSamePage() async throws {
        page([1, 2, 3], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["romfs/b.bin"])])
        profile(3, files: [(31, ["romfs/c.bin"])])
        http.delay("itemid=11&", nanoseconds: 250_000_000)
        var arrived: [Int] = []
        for try await mod in finder().stream(gameID: 6376) { arrived.append(mod.id) }
        XCTAssertEqual(arrived.count, 3)
        XCTAssertEqual(arrived.last, 1, "slow mod 1 must not block faster mods 2 and 3 from yielding")
        XCTAssertEqual(Set(arrived.prefix(2)), [2, 3])
    }

    func testWantCancelsRemainingSlowLowerRankedModsOnCurrentPage() async throws {
        page([1, 2, 3], complete: false)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["romfs/b.bin"])])
        profile(3, files: [(31, ["romfs/c.bin"])])
        http.delay("itemid=31&", nanoseconds: 500_000_000)
        let start = Date()
        let mods = try await collect(finder(want: 2)).sorted { $0.rank < $1.rank }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(mods.map(\.id), [1, 2])
        XCTAssertEqual(mods.map(\.rank), [0, 1])
        XCTAssertLessThan(elapsed, 0.35, "reaching want should cancel remaining lower-ranked slow tasks on the page")
        XCTAssertEqual(http.count("_nPage=2&"), 0)
    }

    func testSlowHigherRankedValidModIsNotDisplacedByFasterLowerRankedMods() async throws {
        defer { http.releaseAll() }
        page([1, 2, 3], complete: false)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["romfs/b.bin"])])
        profile(3, files: [(31, ["romfs/c.bin"])])
        http.hold("itemid=11&")
        http.hold("itemid=21&")
        http.hold("itemid=31&")
        let finder = self.finder(want: 2)
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("Core/Item/Data", count: 3)
        http.release("itemid=21&")
        http.release("itemid=31&")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(http.cancelled.contains(where: { $0.contains("itemid=11&") }),
                       "rank 0 probe must not be cancelled while it can still displace rank 2")
        http.release("itemid=11&")
        let collected = try await task.value
        let mods = collected.sorted { $0.rank < $1.rank }
        XCTAssertEqual(mods.map(\.id), [1, 2])
        XCTAssertEqual(mods.map(\.rank), [0, 1])
        XCTAssertEqual(http.count("_nPage=2&"), 0)
    }

    func testInvalidSlowHigherRankedModAllowsLowerRankedModToFinalize() async throws {
        defer { http.releaseAll() }
        page([1, 2, 3], complete: false)
        profile(1, files: [(11, ["exefs/main.npdm"])])
        profile(2, files: [(21, ["romfs/b.bin"])])
        profile(3, files: [(31, ["romfs/c.bin"])])
        http.hold("itemid=11&")
        http.hold("itemid=21&")
        http.hold("itemid=31&")
        let finder = self.finder(want: 2)
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("Core/Item/Data", count: 3)
        http.release("itemid=21&")
        http.release("itemid=31&")
        try? await Task.sleep(nanoseconds: 30_000_000)
        http.release("itemid=11&")
        let collected = try await task.value
        let mods = collected.sorted { $0.rank < $1.rank }
        XCTAssertEqual(mods.map(\.id), [2, 3])
        XCTAssertEqual(mods.map(\.rank), [1, 2])
        XCTAssertEqual(http.count("_nPage=2&"), 0)
    }

    func testSlowHighRankedValidModWithCandidatesExceedingWantStreamsNonDisplaceableAndStopsPastCutoff() async throws {
        defer { http.releaseAll() }
        page([1, 2, 3, 4, 5, 6, 7], complete: false)
        for id in 1...7 { profile(id, files: [(id * 10 + 1, ["romfs/a.bin"])]) }
        for fileID in [11, 21, 31, 41, 51, 61] { http.hold("itemid=\(fileID)&") }
        let finder = self.finder(want: 3)
        let arrivalTask = Task<([Int], [AvailableMod]), Error> {
            var firstTwo: [Int] = []
            var all: [AvailableMod] = []
            for try await mod in finder.stream(gameID: 6376) {
                all.append(mod)
                if all.count <= 2 { firstTwo.append(mod.id) }
            }
            return (firstTwo, all)
        }
        await http.waitForRequests("Core/Item/Data", count: 4)
        XCTAssertEqual(http.count("Mod/5/ProfilePage"), 0, "bounded probing should start at most 4 candidates initially")
        http.release("itemid=21&")
        http.release("itemid=31&")
        await http.waitForRequests("itemid=51&")
        await http.waitForRequests("itemid=61&")
        http.release("itemid=41&")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(http.cancelled.contains(where: { $0.contains("itemid=11&") }),
                       "rank 0 probe must not be cancelled even after 3 lower-ranked valid mods resolve")
        XCTAssertEqual(http.count("Mod/7/ProfilePage"), 0,
                       "candidates past the cutoff must not start once enough valid mods are resolved")
        http.release("itemid=11&")
        await http.waitForCancelled("itemid=51&")
        await http.waitForCancelled("itemid=61&")
        let (firstTwo, all) = try await arrivalTask.value
        XCTAssertEqual(Set(firstTwo), [2, 3], "ranks 1 and 2 cannot be displaced from top 3 and should stream before rank 0 resolves")
        let ordered = all.sorted { $0.rank < $1.rank }
        XCTAssertEqual(ordered.map(\.id), [1, 2, 3])
        XCTAssertEqual(ordered.map(\.rank), [0, 1, 2])
        XCTAssertEqual(http.count("Mod/7/ProfilePage"), 0)
        XCTAssertEqual(http.count("_nPage=2&"), 0)
    }

    func testUnshownInstalledModsRunConcurrentlyWithDeterministicRanks() async throws {
        page([1], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        for id in [71, 72, 73, 74] { profile(id, files: [(id * 10 + 1, ["romfs/a.bin"])]) }
        http.delay("Mod/7", nanoseconds: 80_000_000)
        http.trackConcurrency("Mod/7")
        let start = Date()
        let mods = try await collect(finder(installed: [71, 72, 73, 74]))
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(mods.first?.id, 1)
        let ordered = mods.sorted { $0.rank < $1.rank }
        XCTAssertEqual(ordered.map(\.id), [1, 71, 72, 73, 74])
        XCTAssertEqual(ordered.map(\.rank), [0, 1, 2, 3, 4])
        XCTAssertGreaterThan(http.highWater(for: "Mod/7"), 1, "unshown installed mods must load concurrently")
        XCTAssertLessThanOrEqual(http.highWater(for: "Mod/7"), 4, "must respect GameBananaGate 4-request limit")
        XCTAssertLessThan(elapsed, 0.28, "4 installed mods at 80ms each should complete faster than sequential 320ms")
    }

    func testOutOfOrderArchiveProbesPreserveNewestFirstAndTieBreakOrder() async throws {
        defer { http.releaseAll() }
        page([1], complete: true)
        profile(1, files: [
            (11, ["romfs/oldest.bin"]),
            (12, ["romfs/newest.bin"]),
            (13, ["romfs/tie-first.bin"]),
            (14, ["romfs/tie-second.bin"]),
        ], dates: [
            11: 1_700_000_010,
            12: 1_700_000_030,
            13: 1_700_000_020,
            14: 1_700_000_020,
        ])
        for fileID in [11, 12, 13, 14] { http.hold("itemid=\(fileID)&") }
        let finder = self.finder()
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("Core/Item/Data", count: 4)
        for fileID in [11, 14, 13, 12] {
            http.release("itemid=\(fileID)&")
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let mods = try await task.value
        XCTAssertEqual(mods.map(\.id), [1])
        XCTAssertEqual(mods[0].files.map(\.id), [12, 13, 14, 11],
                       "files must sort newest first with profile order breaking equal dateAdded ties")
    }

    func testOutOfOrderModProbesPreserveRankAcrossPagesAndInstalledMods() async throws {
        defer { http.releaseAll() }
        page([1, 2, 3], complete: true)
        for id in [1, 2, 3] { profile(id, files: [(id * 10 + 1, ["romfs/a.bin"])]) }
        for id in [71, 72, 73] { profile(id, files: [(id * 10 + 1, ["romfs/a.bin"])]) }
        for fileID in [11, 21, 31, 711, 721, 731] { http.hold("itemid=\(fileID)&") }
        let finder = self.finder(installed: [71, 72, 73])
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("Core/Item/Data", count: 3)
        for fileID in [31, 21, 11] {
            http.release("itemid=\(fileID)&")
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        await http.waitForRequests("itemid=7", count: 3)
        for fileID in [731, 721, 711] {
            http.release("itemid=\(fileID)&")
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let mods = try await task.value
        XCTAssertEqual(mods.map(\.id), [3, 2, 1, 73, 72, 71], "stream yields each mod as its probe completes")
        let ordered = mods.sorted { $0.rank < $1.rank }
        XCTAssertEqual(ordered.map(\.id), [1, 2, 3, 71, 72, 73])
        XCTAssertEqual(ordered.map(\.rank), [0, 1, 2, 3, 4, 5])
    }

    func testCancellingStreamMidScanCancelsInFlightArchiveProbesAndStopsSubsequentWork() async throws {
        defer { http.releaseAll() }
        page([1, 2], complete: false)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["romfs/b.bin"])])
        profile(77, files: [(771, ["romfs/c.bin"])])
        http.hold("itemid=11&")
        http.hold("itemid=21&")
        let finder = self.finder(installed: [77])
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("Core/Item/Data", count: 2)
        task.cancel()
        await http.waitForCancelled("itemid=11&")
        await http.waitForCancelled("itemid=21&")
        let mods = try await task.value
        XCTAssertEqual(mods, [])
        XCTAssertEqual(http.count("_nPage=2&"), 0)
        XCTAssertEqual(http.count("Mod/77/ProfilePage"), 0)
    }

    func testCancellingStreamDuringInstalledModsCancelsInFlightProbes() async throws {
        defer { http.releaseAll() }
        page([1], complete: true)
        profile(1, files: [(11, ["romfs/a.bin"])])
        for id in [71, 72, 73, 74, 75, 76] { profile(id, files: [(id * 10 + 1, ["romfs/a.bin"])]) }
        for fileID in [711, 721, 731, 741] { http.hold("itemid=\(fileID)&") }
        let finder = self.finder(installed: [71, 72, 73, 74, 75, 76])
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("itemid=7", count: 4)
        task.cancel()
        await http.waitForCancelled("itemid=711&")
        let mods = try await task.value
        XCTAssertEqual(mods.map(\.id), [1])
        XCTAssertEqual(http.count("Mod/75/ProfilePage"), 0)
        XCTAssertEqual(http.count("Mod/76/ProfilePage"), 0)
    }

    func testStaleArchiveProbeCompletingAfterWantCutoffIsNotYieldedOrCached() async throws {
        defer { http.releaseAll() }
        page([1, 2, 3], complete: false)
        profile(1, files: [(11, ["romfs/a.bin"])])
        profile(2, files: [(21, ["romfs/b.bin"])])
        profile(3, files: [(31, ["romfs/c.bin"])])
        http.hold("itemid=11&")
        http.hold("itemid=21&")
        http.hold("itemid=31&", releaseOnCancel: false)
        let finder = self.finder(want: 2)
        let task = Task { try await self.collect(finder) }
        await http.waitForRequests("itemid=31&")
        http.release("itemid=11&")
        http.release("itemid=21&")
        await http.waitForCancelled("itemid=31&")
        http.release("itemid=31&")
        let collected = try await task.value
        let mods = collected.sorted { $0.rank < $1.rank }
        XCTAssertEqual(mods.map(\.id), [1, 2])
        XCTAssertEqual(mods.map(\.rank), [0, 1])
        XCTAssertEqual(http.count("_nPage=2&"), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("cache/listing/31.json").path),
                       "a stale archive probe completing after cancellation must not populate the cache")
    }

    func testStopsAtMaxScanned() async throws {
        page(Array(1...20), complete: false)
        for id in 1...20 { profile(id, files: [(id * 10, ["exefs/main.npdm"])]) }
        let mods = try await collect(finder(maxScanned: 20, perPage: 20))
        XCTAssertEqual(mods, [])
        XCTAssertEqual(http.count("_nPage=2&"), 0)
    }

    func testEndsWhenListIsComplete() async throws {
        page([1], complete: true)
        profile(1, files: [(10, ["File1.bin"])])
        let mods = try await collect(finder())
        XCTAssertEqual(mods, [])
        XCTAssertEqual(http.count("Mod/Index"), 1)
    }

    func testOfflineEndsStream() async throws {
        http.fail("Mod/Index", URLError(.notConnectedToInternet))
        do {
            _ = try await collect(finder())
            XCTFail("expected offline")
        } catch {
            XCTAssertEqual(error as? GameBananaError, .offline)
        }
    }

    func testUpdateWhenInstalledFileIsGone() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let record = ModRecord(folderName: "Pack", isOn: true, gameBananaModID: 1, gameBananaFileID: 10, md5: "x", installedAt: t)
        func mod(_ files: [(Int, Date)]) -> AvailableMod {
            AvailableMod(id: 1, rank: 0, name: "Pack", author: "A", avatarURL: nil, images: [], thumbnailURL: nil, version: "",
                         updated: t, pageURL: URL(string: "https://gamebanana.com/mods/1")!, description: "", likes: 0,
                         downloads: 0, files: files.map {
                             GameBananaFile(id: $0.0, name: "f", size: 1, downloadURL: nil, md5: "", dateAdded: $0.1)
                         })
        }
        XCTAssertEqual(ModUpdateCheck.update(for: record, in: mod([(12, t + 86400)]))?.id, 12)
        XCTAssertNil(ModUpdateCheck.update(for: record, in: mod([(10, t), (12, t + 86400)])))
        XCTAssertNil(ModUpdateCheck.update(for: record, in: mod([(11, t - 86400)])))
    }

    func testInstalledModIsMarked() throws {
        let support = dir.appendingPathComponent("nxnative/\(tid)")
        let records = dir.appendingPathComponent("NXLibrary/mods/\(tid).json")
        let folder = support.appendingPathComponent("mods/Pack/romfs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: records.deletingLastPathComponent(), withIntermediateDirectories: true)
        let record = ModRecord(folderName: "Pack", isOn: false, gameBananaModID: 49049, gameBananaFileID: 7)
        try JSONEncoder().encode([record]).write(to: records)
        let store = ModStore(supportFolder: support, recordsFile: records, titleID: tid, canWrite: { true }, trash: { _ in })
        XCTAssertEqual(store.gameBananaRecords()[49049], record)
        try FileManager.default.removeItem(at: support.appendingPathComponent("mods/Pack"))
        XCTAssertNil(store.gameBananaRecords()[49049])
    }
}
