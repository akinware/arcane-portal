import CryptoKit
import Foundation

/// One ordered key-value environment variable override for a Windows game profile.
public struct LaunchEnvironmentVariable: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String

    public init(id: UUID = UUID(), key: String, value: String) {
        self.id = id
        self.key = key
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, value
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKey = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        let decodedValue = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        id = try c.decodeIfPresent(UUID.self, forKey: .id)
            ?? Self.stableID(for: "env-decode:\(decodedKey)=\(decodedValue)")
        key = decodedKey
        value = decodedValue
    }

    /// Deterministic UUID derived from a canonical seed so fallback-hydrated and legacy
    /// entries remain `Equatable` across repeated no-op `refresh()` calls.
    static func stableID(for seed: String) -> UUID {
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

/// Per-game custom launch arguments and ordered environment variable overrides for a Windows profile.
/// Backward-compatible: older or empty JSON objects decode with empty defaults.
public struct WindowsGameLaunchOptions: Codable, Equatable, Sendable {
    public var launchArguments: String
    public var environmentVariables: [LaunchEnvironmentVariable]

    public init(launchArguments: String = "", environmentVariables: [LaunchEnvironmentVariable] = []) {
        self.launchArguments = launchArguments
        self.environmentVariables = environmentVariables
    }

    private enum CodingKeys: String, CodingKey {
        case launchArguments, environmentVariables
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launchArguments = try c.decodeIfPresent(String.self, forKey: .launchArguments) ?? ""
        environmentVariables = try c.decodeIfPresent([LaunchEnvironmentVariable].self, forKey: .environmentVariables) ?? []
    }

    public var isEmpty: Bool {
        LaunchArgumentParser.normalize(launchArguments).isEmpty && environmentVariables.isEmpty
    }

    public var tokenizedArguments: [String] {
        LaunchArgumentParser.tokenize(launchArguments)
    }

    public var mergedEnvironment: [String: String] {
        LaunchArgumentParser.mergedEnvironment(from: environmentVariables)
    }
}

/// Safe parsing, validation, summary formatting, and diagnostic redaction for per-game launch options.
public enum LaunchArgumentParser {
    /// Trims surrounding whitespace and newlines from a raw launch arguments string.
    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses a command-line argument string into tokens, supporting single quotes (`'...'`),
    /// double quotes (`"..."`), and backslash escaping outside single quotes.
    public static func tokenize(_ raw: String) -> [String] {
        let input = normalize(raw)
        guard !input.isEmpty else { return [] }

        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character? = nil
        var escaping = false

        for ch in input {
            if escaping {
                current.append(ch)
                inToken = true
                escaping = false
                continue
            }

            if let activeQuote = quote {
                if activeQuote == "\"" && ch == "\\" {
                    escaping = true
                } else if ch == activeQuote {
                    quote = nil
                } else {
                    current.append(ch)
                }
                inToken = true
                continue
            }

            if ch == "\\" {
                escaping = true
                inToken = true
            } else if ch == "\"" || ch == "'" {
                quote = ch
                inToken = true
            } else if ch.isWhitespace {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else {
                current.append(ch)
                inToken = true
            }
        }

        if escaping {
            current.append("\\")
            inToken = true
        }
        if inToken {
            tokens.append(current)
        }
        return tokens
    }

    /// Validates an environment variable key against POSIX identifier rules (`[A-Za-z_][A-Za-z0-9_]*`).
    public static func isValidEnvironmentKey(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first else { return false }
        let isFirstValid = (first >= "A" && first <= "Z") || (first >= "a" && first <= "z") || first == "_"
        guard isFirstValid else { return false }
        for scalar in key.unicodeScalars.dropFirst() {
            let valid = (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
            if !valid { return false }
        }
        return true
    }

    /// Returns a concise inline validation error for an environment variable key, or `nil` when valid.
    public static func environmentKeyError(for rawKey: String) -> String? {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            return L10n.text("Variable name cannot be empty.")
        }
        if !isValidEnvironmentKey(key) {
            return L10n.text("Use letters, numbers, and underscores, starting with a letter or underscore.")
        }
        return nil
    }

    /// Merges ordered environment pairs into a dictionary (later entries win on duplicate keys).
    /// Entries with invalid keys are skipped.
    public static func mergedEnvironment(from pairs: [LaunchEnvironmentVariable]) -> [String: String] {
        var result: [String: String] = [:]
        for pair in pairs {
            let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidEnvironmentKey(key) else { continue }
            result[key] = pair.value
        }
        return result
    }

    /// Brief summary of configured launch arguments for an options row, or `nil` when empty.
    public static func argumentsSummary(_ raw: String, maxLength: Int = 44) -> String? {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return nil }
        if normalized.count <= maxLength { return normalized }
        return String(normalized.prefix(max(1, maxLength - 1))) + "…"
    }

    /// Brief summary of configured environment variables for an options row, or `nil` when empty.
    public static func environmentSummary(_ pairs: [LaunchEnvironmentVariable]) -> String? {
        let keys = pairs
            .map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isValidEnvironmentKey)
        guard !keys.isEmpty else { return nil }
        if keys.count == 1 { return keys[0] }
        if keys.count == 2 { return "\(keys[0]), \(keys[1])" }
        return "\(keys[0]), \(keys[1]) +\(keys.count - 2)"
    }

    /// Combines launch arguments and environment overrides into a short parent-row suffix, or `nil` when none are set.
    public static func combinedOverridesSummary(_ options: WindowsGameLaunchOptions) -> String? {
        var parts: [String] = []
        let tokens = options.tokenizedArguments
        if !tokens.isEmpty {
            parts.append(tokens.count == 1 ? "1 arg" : "\(tokens.count) args")
        }
        let validEnvCount = options.environmentVariables
            .map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isValidEnvironmentKey)
            .count
        if validEnvCount > 0 {
            parts.append(validEnvCount == 1 ? "1 env" : "\(validEnvCount) env")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Appends a redacted custom launch overrides section to a diagnostic report, exporting only
    /// an argument count (never arbitrary launch argument values) and environment variable key names
    /// (never their values), while scrubbing custom argument and environment values (including short
    /// values) if they appeared in the report body.
    public static func redactedDiagnosticReport(
        _ baseReport: String,
        launchArguments: String,
        environment: [String: String]
    ) -> String {
        var sanitized = baseReport
        let sortedKeys = environment.keys.sorted()

        // Scrub custom environment values (longest first so longer secrets are scrubbed before substrings).
        let envEntriesByLength = sortedKeys
            .compactMap { key -> (key: String, value: String)? in
                guard let value = environment[key], !value.isEmpty else { return nil }
                return (key, value)
            }
            .sorted { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
                return lhs.key < rhs.key
            }

        for entry in envEntriesByLength {
            sanitized = scrubKeyScoped(sanitized, key: entry.key, value: entry.value)
            if entry.value.count >= 4 {
                sanitized = sanitized.replacingOccurrences(of: entry.value, with: "<redacted>")
            } else if entry.value.count >= 2 {
                sanitized = scrubWordBounded(sanitized, needle: entry.value)
            }
        }

        // Scrub custom launch argument values if they leaked into logs or command-line output.
        let normalizedArgs = normalize(launchArguments)
        let tokens = tokenize(launchArguments)
        if !normalizedArgs.isEmpty {
            sanitized = sanitized.replacingOccurrences(of: normalizedArgs, with: "<redacted>")
        }
        // Scrub flag + value pairs (e.g. `-pin x7q` or `-token "abc"`).
        if tokens.count >= 2 {
            for idx in 0..<(tokens.count - 1) {
                let flag = tokens[idx]
                let value = tokens[idx + 1]
                guard (flag.hasPrefix("-") || flag.hasPrefix("+")), !value.isEmpty else { continue }
                sanitized = sanitized.replacingOccurrences(of: "\(flag) \"\(value)\"", with: "\(flag) \"<redacted>\"")
                sanitized = sanitized.replacingOccurrences(of: "\(flag) '\(value)'", with: "\(flag) '<redacted>'")
                sanitized = sanitized.replacingOccurrences(of: "\(flag) \(value)", with: "\(flag) <redacted>")
            }
        }
        // Scrub key=value tokens and individual argument tokens (longest first).
        for token in tokens.sorted(by: { $0.count > $1.count }) {
            if let eqIndex = token.firstIndex(of: "=") {
                let lhs = String(token[..<eqIndex])
                let rhs = String(token[token.index(after: eqIndex)...])
                sanitized = sanitized.replacingOccurrences(of: token, with: "\(lhs)=<redacted>")
                if rhs.count >= 4 {
                    sanitized = sanitized.replacingOccurrences(of: rhs, with: "<redacted>")
                } else if rhs.count >= 2 {
                    sanitized = scrubWordBounded(sanitized, needle: rhs)
                }
            } else if token.count >= 4 {
                sanitized = sanitized.replacingOccurrences(of: token, with: "<redacted>")
            } else if !token.hasPrefix("-"), !token.hasPrefix("+"), token.count >= 2 {
                sanitized = scrubWordBounded(sanitized, needle: token)
            }
        }

        var extraLines: [String] = []
        if !tokens.isEmpty {
            let countLabel = tokens.count == 1
                ? "1 argument configured (values redacted)"
                : "\(tokens.count) arguments configured (values redacted)"
            extraLines.append("- **Custom Launch Arguments:** \(countLabel)")
        }
        if !sortedKeys.isEmpty {
            let keyList = sortedKeys.map { "`\($0)=<redacted>`" }.joined(separator: ", ")
            extraLines.append("- **Custom Environment Variables (values redacted):** \(keyList)")
        }
        guard !extraLines.isEmpty else { return sanitized }

        // Insert right before the log section if present so metadata stays grouped together.
        if let logRange = sanitized.range(of: "\n\n#### ") {
            let insertion = "\n" + extraLines.joined(separator: "\n")
            sanitized.insert(contentsOf: insertion, at: logRange.lowerBound)
            return sanitized
        }
        if sanitized.isEmpty {
            return extraLines.joined(separator: "\n")
        }
        return sanitized + "\n" + extraLines.joined(separator: "\n")
    }

    private static func scrubKeyScoped(_ text: String, key: String, value: String) -> String {
        let escapedKey = NSRegularExpression.escapedPattern(for: key)
        let escapedValue = NSRegularExpression.escapedPattern(for: value)
        let keyTemplate = NSRegularExpression.escapedTemplate(for: key)
        var result = text
        let patterns: [(String, String)] = [
            ("(?<![A-Za-z0-9_])\(escapedKey)(\\s*[=:]\\s*)\"\(escapedValue)\"", "\(keyTemplate)$1\"<redacted>\""),
            ("(?<![A-Za-z0-9_])\(escapedKey)(\\s*[=:]\\s*)'\(escapedValue)'", "\(keyTemplate)$1'<redacted>'"),
            ("(?<![A-Za-z0-9_])\(escapedKey)(\\s*[=:]\\s*)\(escapedValue)(?![A-Za-z0-9_])", "\(keyTemplate)$1<redacted>"),
        ]
        for (pattern, template) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
        }
        return result
    }

    private static func scrubWordBounded(_ text: String, needle: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: needle)
        guard let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])") else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "<redacted>")
    }
}

/// Atomic per-profile storage for `WindowsGameLaunchOptions` alongside GamePortKit's `profile.json`.
public enum WindowsLaunchOptionsStore {
    public static let fileName = "launch-options.json"

    public static func fileURL(in profileDirectory: URL) -> URL {
        profileDirectory.appendingPathComponent(fileName)
    }

    /// Loads saved launch options for a profile, falling back to `fallbackEnvironment`
    /// (typically `Profile.environment`) when no `launch-options.json` exists yet.
    public static func load(
        profileDirectory: URL,
        fallbackEnvironment: [String: String] = [:]
    ) -> WindowsGameLaunchOptions {
        let url = fileURL(in: profileDirectory)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(WindowsGameLaunchOptions.self, from: data) {
            return decoded
        }
        guard !fallbackEnvironment.isEmpty else { return WindowsGameLaunchOptions() }
        let profileKey = profileDirectory.standardizedFileURL.path
        let vars = fallbackEnvironment.keys.sorted().map { key in
            LaunchEnvironmentVariable(
                id: LaunchEnvironmentVariable.stableID(for: "env-fallback:\(profileKey):\(key)"),
                key: key,
                value: fallbackEnvironment[key] ?? ""
            )
        }
        return WindowsGameLaunchOptions(launchArguments: "", environmentVariables: vars)
    }

    /// Persists launch options atomically into `profileDirectory/launch-options.json`.
    public static func save(_ options: WindowsGameLaunchOptions, profileDirectory: URL) throws {
        try saveNormalized(normalizedOptions(options), profileDirectory: profileDirectory)
    }

    /// Persists launch options to `launch-options.json` and executes `commitProfile`.
    /// If `commitProfile` throws after the sidecar has been written, rolls back `launch-options.json`
    /// to its previous bytes (or deletes the newly created sidecar) before rethrowing.
    public static func save(
        _ options: WindowsGameLaunchOptions,
        profileDirectory: URL,
        commitProfile: (WindowsGameLaunchOptions) throws -> Void
    ) throws {
        let url = fileURL(in: profileDirectory)
        let fm = FileManager.default
        let hadExistingFile = fm.fileExists(atPath: url.path)
        let previousData = hadExistingFile ? try Data(contentsOf: url) : nil

        let normalized = normalizedOptions(options)
        try saveNormalized(normalized, profileDirectory: profileDirectory)
        do {
            try commitProfile(normalized)
        } catch {
            if let previousData {
                try? previousData.write(to: url, options: .atomic)
            } else {
                try? fm.removeItem(at: url)
            }
            throw error
        }
    }

    private static func normalizedOptions(_ options: WindowsGameLaunchOptions) -> WindowsGameLaunchOptions {
        WindowsGameLaunchOptions(
            launchArguments: LaunchArgumentParser.normalize(options.launchArguments),
            environmentVariables: options.environmentVariables.map { pair in
                LaunchEnvironmentVariable(
                    id: pair.id,
                    key: pair.key.trimmingCharacters(in: .whitespacesAndNewlines),
                    value: pair.value
                )
            }
        )
    }

    private static func saveNormalized(_ normalized: WindowsGameLaunchOptions, profileDirectory: URL) throws {
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try data.write(to: fileURL(in: profileDirectory), options: .atomic)
    }
}
