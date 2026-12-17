import Foundation
import CryptoKit
import NXLibraryCore

public enum ModInstallError: Error, Equatable {
    case notAllowed, download, damaged, unreadable, unsafe, noRomFS, noSpace
    case writeFailed(String)

    public var message: String {
        switch self {
        case .notAllowed: return L10n.text("Quit the game to install mods.")
        case .download: return L10n.text("The download didn't finish.")
        case .damaged: return L10n.text("The download was damaged. Try again.")
        case .unreadable: return L10n.text("This archive can't be opened.")
        case .unsafe: return L10n.text("This archive has files outside its folder, so it wasn't installed.")
        case .noRomFS: return L10n.text("This file has no romfs folder, so it can't work.")
        case .noSpace: return L10n.text("There isn't enough space to install this mod.")
        // The reason stays out of the sentence: the player gets plain words, not a system error.
        case .writeFailed: return L10n.text("The mod couldn't be copied into the game's folder. Try again.")
        }
    }
}

public enum ModInstallResult: Equatable {
    /// Installed and on.
    case on(String)
    /// An update of a mod the player had turned off: it stays off.
    case off(String)
    /// Installed, but the overlay line is full, so it stays off.
    case installedOff(String)

    public var folderName: String {
        switch self { case .on(let name), .off(let name), .installedOff(let name): return name }
    }

    /// The sentence to show, if any.
    public var message: String? {
        if case .installedOff = self { return L10n.text("Installed, but too many mods are on. Turn one off first.") }
        return nil
    }
}

/// Installs a downloaded GameBanana file into the game's mods folder: verify size (within `maxArchiveSize`) and MD5,
/// list the archive with the system `bsdtar`, refuse absolute or `..` paths, find the single RomFS root, enforce
/// entry-count, uncompressed-size, disk-space, and file-type limits, unpack into a hidden staging folder inside the
/// mods folder without preserving permissions or ownership, verify extracted types and byte total, then hand the RomFS
/// tree to `ModStore.adopt`. The staging folder is removed whatever happens; the downloaded archive belongs to the
/// caller.
public struct ModInstaller {
    /// Safety bounds aligned with `scripts/validate_update.py`.
    public static let maxArchiveSize: Int64 = 512 * 1024 * 1024
    public static let maxUncompressedSize: Int64 = 2 * 1024 * 1024 * 1024
    public static let maxEntryCount: Int = 30_000

    struct VerboseEntry: Equatable {
        let isDirectory: Bool
        let size: Int64
    }

    public let store: ModStore
    private let runner: CommandRunning
    private let bsdtar: URL
    private let freeSpace: (URL) -> Int64?
    private let now: () -> Date
    private let maxArchiveSize: Int64
    private let maxUncompressedSize: Int64
    private let maxEntryCount: Int

    public init(store: ModStore, runner: CommandRunning = SystemCommandRunner(),
                bsdtar: URL = URL(fileURLWithPath: "/usr/bin/bsdtar"),
                freeSpace: @escaping (URL) -> Int64? = ModInstaller.availableCapacity,
                now: @escaping () -> Date = { Date() },
                maxArchiveSize: Int64 = ModInstaller.maxArchiveSize,
                maxUncompressedSize: Int64 = ModInstaller.maxUncompressedSize,
                maxEntryCount: Int = ModInstaller.maxEntryCount) {
        self.store = store
        self.runner = runner
        self.bsdtar = bsdtar
        self.freeSpace = freeSpace
        self.now = now
        self.maxArchiveSize = maxArchiveSize
        self.maxUncompressedSize = maxUncompressedSize
        self.maxEntryCount = maxEntryCount
    }

    /// Free space on the volume of `url` (or its nearest existing parent), for important use.
    public static func availableCapacity(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// Size (bounded by `maxArchiveSize`) first, then the MD5 GameBanana publishes (any case).
    public static func verify(_ archive: URL, file: GameBananaFile,
                              maxArchiveSize: Int64 = ModInstaller.maxArchiveSize) throws {
        let size = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        guard let size, size > 0, size == file.size else { throw ModInstallError.damaged }
        guard size <= maxArchiveSize else { throw ModInstallError.noSpace }
        guard let handle = try? FileHandle(forReadingFrom: archive) else { throw ModInstallError.damaged }
        defer { try? handle.close() }
        var md5 = Insecure.MD5()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { md5.update(data: chunk) }
        let digest = md5.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == file.md5.lowercased() else { throw ModInstallError.damaged }
    }

    public func install(archive: URL, file: GameBananaFile, mod: AvailableMod) throws -> ModInstallResult {
        guard store.isWritable else { throw ModInstallError.notAllowed }
        try Self.verify(archive, file: file, maxArchiveSize: maxArchiveSize)
        let compressedNeed = file.size.multipliedReportingOverflow(by: 3)
        guard !compressedNeed.overflow else { throw ModInstallError.noSpace }
        if let free = freeSpace(store.modsFolder), free < compressedNeed.partialValue {
            throw ModInstallError.noSpace
        }

        let listing = try tar(["-tf", archive.path])
        let raw = listing.split(separator: "\n").map(String.init)
        guard raw.count <= maxEntryCount else { throw ModInstallError.unsafe }
        let paths = raw.map { line in
            line.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }.joined(separator: "/")
        }.filter { !$0.isEmpty }
        guard !raw.contains(where: { $0.hasPrefix("/") }),
              !paths.contains(where: { $0.split(separator: "/").contains("..") }) else { throw ModInstallError.unsafe }
        guard let root = ModSupport.romfsRoot(in: paths, titleID: store.titleID) else { throw ModInstallError.noRomFS }

        // Only regular files (`-`) and directories (`d`) are allowed; symlinks, hard links, FIFOs,
        // device nodes, sockets, and unparseable lines are refused before unpacking.
        let verboseLines = try tar(["-tvf", archive.path]).split(separator: "\n")
        guard !verboseLines.isEmpty, verboseLines.count <= maxEntryCount else { throw ModInstallError.unsafe }
        var uncompressedTotal: Int64 = 0
        for line in verboseLines {
            guard let entry = Self.parseVerboseEntry(line) else { throw ModInstallError.unsafe }
            let (nextTotal, overflow) = uncompressedTotal.addingReportingOverflow(entry.size)
            guard !overflow else { throw ModInstallError.unsafe }
            guard nextTotal <= maxUncompressedSize else { throw ModInstallError.noSpace }
            uncompressedTotal = nextTotal
        }

        let headroom = max(file.size, uncompressedTotal / 10)
        let (uncompressedNeed, headroomOverflow) = uncompressedTotal.addingReportingOverflow(headroom)
        guard !headroomOverflow else { throw ModInstallError.noSpace }
        let requiredSpace = max(compressedNeed.partialValue, uncompressedNeed)
        if let free = freeSpace(store.modsFolder), free < requiredSpace {
            throw ModInstallError.noSpace
        }

        let fm = FileManager.default
        let staging = store.modsFolder.appendingPathComponent(".installing-\(UUID().uuidString)")
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: true) }
        catch { throw ModInstallError.writeFailed(error.localizedDescription) }
        defer { try? fm.removeItem(at: staging) }

        _ = try tar(["-xf", archive.path, "--no-same-permissions", "--no-same-owner", "-C", staging.path])
        try Self.verifyExtracted(staging, maxBytes: maxUncompressedSize, maxEntries: maxEntryCount)
        let tree = staging.appendingPathComponent(root)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: tree.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ModInstallError.noRomFS
        }

        let isUpdate = store.gameBananaRecords()[mod.id] != nil
        let existing = Set(ModFolderScanner.entries(in: store.modsFolder).map(\.lastPathComponent))
        let name = ModFolderName.make(from: mod.name, modID: mod.id, existing: existing)
        let record = ModRecord(folderName: name, isOn: false, gameBananaModID: mod.id, gameBananaFileID: file.id,
                               md5: file.md5.lowercased(), installedAt: now())
        let on: Bool
        do {
            on = try store.adopt(staged: tree, folderName: name, record: record, turnOn: true)
        } catch ModStoreError.notAllowed {
            throw ModInstallError.notAllowed
        } catch let ModStoreError.writeFailed(reason) {
            throw ModInstallError.writeFailed(reason)
        } catch {
            throw ModInstallError.writeFailed(error.localizedDescription)
        }
        let folder = store.gameBananaRecords()[mod.id]?.folderName ?? name
        if on { return .on(folder) }
        return isUpdate ? .off(folder) : .installedOff(folder)
    }

    private func tar(_ arguments: [String]) throws -> String {
        let result: CommandResult
        do { result = try runner.run(bsdtar, arguments, environment: nil, currentDirectory: nil) }
        catch { throw ModInstallError.unreadable }
        guard result.status == 0 else { throw ModInstallError.unreadable }
        return result.stdout
    }

    /// Parses one `bsdtar -tvf` line, accepting only regular files (`-`) and directories (`d`).
    /// Returns `nil` for symlinks (`l`), hard links (`link to`), FIFOs (`p`), device nodes (`b`, `c`),
    /// sockets (`s`), or any line whose mode or byte size cannot be parsed unambiguously.
    static func parseVerboseEntry(_ line: Substring) -> VerboseEntry? {
        guard !line.contains(" link to ") else { return nil }
        let tokens = line.split(whereSeparator: \.isWhitespace)
        // Minimum: mode, nlink, owner/group (>= 1), size, date (3), path (>= 1) -> 8 tokens.
        guard tokens.count >= 8 else { return nil }

        let mode = tokens[0]
        guard mode.count == 10 || (mode.count == 11 && (mode.last == "@" || mode.last == "+")),
              let kind = mode.first, kind == "-" || kind == "d",
              mode.dropFirst().prefix(9).allSatisfy({ "-rwxstST".contains($0) }) else {
            return nil
        }

        guard let nlink = Int(tokens[1]), nlink >= 0 else { return nil }

        // Standard bsdtar -tvf layout puts size at index 4 (after mode, nlink, owner, group).
        // Check index 4 first, then allow multi-token owner/group (>= 5) or combined owner/group (3).
        let candidateIndices = [4] + Array(5..<max(5, tokens.count - 4)) + [3]
        for sizeIdx in candidateIndices {
            guard sizeIdx + 4 < tokens.count,
                  let size = Int64(tokens[sizeIdx]), size >= 0,
                  isVerboseTimestamp(tokens[sizeIdx + 1], tokens[sizeIdx + 2], tokens[sizeIdx + 3]) else {
                continue
            }
            return VerboseEntry(isDirectory: kind == "d", size: size)
        }
        return nil
    }

    private static func isVerboseTimestamp(_ first: Substring, _ second: Substring, _ third: Substring) -> Bool {
        guard isTimeOrYear(third) else { return false }
        let firstIsDay = isDayOfMonth(first)
        let secondIsDay = isDayOfMonth(second)
        // Accept `Mon DD` or `DD Mon`, where the month token is non-empty and not purely numeric.
        if secondIsDay && !isAllASCIIDigits(first) { return true }
        if firstIsDay && !isAllASCIIDigits(second) { return true }
        return false
    }

    private static func isDayOfMonth(_ token: Substring) -> Bool {
        guard isAllASCIIDigits(token), let day = Int(token) else { return false }
        return (1...31).contains(day)
    }

    private static func isTimeOrYear(_ token: Substring) -> Bool {
        let bytes = Array(token.utf8)
        if bytes.count == 5, bytes[2] == UInt8(ascii: ":") {
            let hh = bytes[0...1].allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
            let mm = bytes[3...4].allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
            if hh && mm,
               let hour = Int(token.prefix(2)), (0...23).contains(hour),
               let minute = Int(token.suffix(2)), (0...59).contains(minute) {
                return true
            }
        }
        return bytes.count == 4 && bytes.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    private static func isAllASCIIDigits(_ token: Substring) -> Bool {
        !token.isEmpty && token.utf8.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    /// Walks extracted staging contents without following symlinks, rejecting any non-regular,
    /// non-directory entry and enforcing the entry count and uncompressed byte budget.
    private static func verifyExtracted(_ folder: URL, maxBytes: Int64, maxEntries: Int) throws {
        let fm = FileManager.default
        var failed = false
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in
            failed = true
            return false
        }) else {
            throw ModInstallError.unsafe
        }
        var entries = 0
        var totalBytes: Int64 = 0
        for case let url as URL in walker {
            entries += 1
            guard entries <= maxEntries else { throw ModInstallError.unsafe }
            let attrs: [FileAttributeKey: Any]
            do { attrs = try fm.attributesOfItem(atPath: url.path) }
            catch { throw ModInstallError.unsafe }
            switch attrs[.type] as? FileAttributeType {
            case .typeDirectory:
                continue
            case .typeRegular:
                guard let size = (attrs[.size] as? NSNumber)?.int64Value, size >= 0 else {
                    throw ModInstallError.unsafe
                }
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(size)
                guard !overflow else { throw ModInstallError.unsafe }
                guard nextTotal <= maxBytes else { throw ModInstallError.noSpace }
                totalBytes = nextTotal
            default:
                throw ModInstallError.unsafe
            }
        }
        if failed { throw ModInstallError.unsafe }
    }
}
