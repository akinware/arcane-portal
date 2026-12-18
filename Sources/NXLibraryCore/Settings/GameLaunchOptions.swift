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
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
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

    /// Appends a redacted custom launch overrides section to a diagnostic report, listing only
    /// environment variable key names (never their values) and scrubbing non-trivial custom values
    /// if they appeared in the report body.
    public static func redactedDiagnosticReport(
        _ baseReport: String,
        launchArguments: String,
        environment: [String: String]
    ) -> String {
        var sanitized = baseReport
        let sortedKeys = environment.keys.sorted()
        // Scrub any non-trivial custom env values (4+ chars) that might have leaked into logs.
        for key in sortedKeys {
            guard let value = environment[key], value.count >= 4 else { continue }
            sanitized = sanitized.replacingOccurrences(of: value, with: "<redacted>")
        }

        let normalizedArgs = normalize(launchArguments)
        var extraLines: [String] = []
        if !normalizedArgs.isEmpty {
            extraLines.append("- **Custom Launch Arguments:** `\(normalizedArgs)`")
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
        let vars = fallbackEnvironment.keys.sorted().map { key in
            LaunchEnvironmentVariable(key: key, value: fallbackEnvironment[key] ?? "")
        }
        return WindowsGameLaunchOptions(launchArguments: "", environmentVariables: vars)
    }

    /// Persists launch options atomically into `profileDirectory/launch-options.json`.
    public static func save(_ options: WindowsGameLaunchOptions, profileDirectory: URL) throws {
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        let normalized = WindowsGameLaunchOptions(
            launchArguments: LaunchArgumentParser.normalize(options.launchArguments),
            environmentVariables: options.environmentVariables.map { pair in
                LaunchEnvironmentVariable(
                    id: pair.id,
                    key: pair.key.trimmingCharacters(in: .whitespacesAndNewlines),
                    value: pair.value
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try data.write(to: fileURL(in: profileDirectory), options: .atomic)
    }
}
