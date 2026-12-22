import XCTest
import Combine
@testable import NXLibraryCore

final class ConsoleLogStoreTests: XCTestCase {
    func testRingBufferCapsEntriesAndMaintainsIncrementalErrorCount() {
        let store = ConsoleLogStore(capacity: 500)
        var notifications = 0
        let cancellable = store.objectWillChange.sink { _ in notifications += 1 }
        defer { cancellable.cancel() }

        for index in 0..<6_000 {
            let level: LogLevel = (index % 10 == 0) ? .error : .info
            store.append(LogEntry(level: level, message: "line \(index)"))
        }

        XCTAssertEqual(store.count, 500)
        XCTAssertEqual(store.entries.count, 500)
        XCTAssertEqual(store.entries.first?.message, "line 5500")
        XCTAssertEqual(store.entries.last?.message, "line 5999")
        XCTAssertEqual(store.version, 6_000)
        XCTAssertEqual(notifications, 6_000)

        let scannedErrors = store.entries.filter { $0.level == .error }.count
        XCTAssertEqual(store.errorCount, scannedErrors)
        XCTAssertEqual(store.errorCount, 50)
    }

    func testDefaultCapacityCapsTenThousandLines() {
        let store = ConsoleLogStore()
        XCTAssertEqual(store.capacity, ConsoleLogStore.defaultCapacity)
        for index in 0..<10_000 {
            let level: LogLevel = (index % 7 == 0) ? .error : .step
            store.append(LogEntry(level: level, message: "build \(index)"))
        }
        XCTAssertEqual(store.count, ConsoleLogStore.defaultCapacity)
        XCTAssertEqual(store.entries.first?.message, "build \(10_000 - ConsoleLogStore.defaultCapacity)")
        XCTAssertEqual(store.errorCount, store.entries.filter { $0.level == .error }.count)
    }

    func testRemoveAllResetsEntriesAndErrorCountWithoutTouchingDiskLogs() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConsoleLogStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let diskLog = tempDir.appendingPathComponent("build.log")
        let diskContent = "line 1\nline 2\nline 3\n"
        try diskContent.write(to: diskLog, atomically: true, encoding: .utf8)

        let store = ConsoleLogStore(capacity: 2)
        store.append(LogEntry(level: .error, message: "a"))
        store.append(LogEntry(level: .info, message: "b"))
        store.append(LogEntry(level: .error, message: "c"))
        XCTAssertEqual(store.count, 2)
        XCTAssertEqual(store.errorCount, 1)

        let versionBeforeClear = store.version
        store.removeAll()
        XCTAssertTrue(store.isEmpty)
        XCTAssertEqual(store.errorCount, 0)
        XCTAssertEqual(store.version, versionBeforeClear + 1)

        // Calling removeAll again when already empty is a no-op.
        let versionAfterClear = store.version
        store.removeAll()
        XCTAssertEqual(store.version, versionAfterClear)

        // Disk build log remains completely untouched.
        XCTAssertEqual(try String(contentsOf: diskLog, encoding: .utf8), diskContent)
    }
}
