import Foundation

/// Validation errors for user-entered `winetricks` verbs.
public enum WinetricksVerbValidationError: LocalizedError, Equatable, Sendable {
    case empty
    case invalidVerb(String)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "Enter at least one Winetricks verb (for example vcrun2022 or d3dcompiler_47)."
        case .invalidVerb(let verb):
            return "“\(verb)” is not a valid Winetricks verb. Use letters, numbers, underscores, dots, or hyphens only."
        }
    }
}

/// Parses and validates `winetricks` verb lists and formats user-facing recovery guidance.
public enum WinetricksVerbParser {
    /// Common Windows runtimes players install into a prefix.
    public static let recommendedVerbs: [String] = [
        "vcrun2022",
        "d3dcompiler_47",
        "dotnet48",
        "corefonts",
        "faudio",
        "xact",
    ]

    /// Splits a whitespace- or comma-separated verb string, deduplicating while preserving order.
    public static func parse(_ input: String) throws -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        let rawTokens = input
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return try validate(rawTokens)
    }

    /// Validates an array of verbs, rejecting empty lists, option flags, path traversal, and shell metacharacters.
    public static func validate(_ verbs: [String]) throws -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in verbs {
            let verb = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !verb.isEmpty else { continue }
            guard isSafeVerb(verb) else {
                throw WinetricksVerbValidationError.invalidVerb(verb)
            }
            let key = verb.lowercased()
            if seen.insert(key).inserted {
                result.append(verb)
            }
        }
        guard !result.isEmpty else {
            throw WinetricksVerbValidationError.empty
        }
        return result
    }

    /// True when `verb` is a safe Winetricks verb token (alphanumeric, `_`, `-`, `.`, not starting with `-` or `.`, no `..`).
    public static func isSafeVerb(_ verb: String) -> Bool {
        guard !verb.isEmpty, verb.count <= 64 else { return false }
        guard !verb.hasPrefix("-"), !verb.hasPrefix("."), !verb.contains("..") else { return false }
        return verb.unicodeScalars.allSatisfy { scalar in
            guard scalar.isASCII else { return false }
            let ch = Character(scalar)
            return ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "."
        }
    }

    /// Toggles `verb` inside a space-separated input string for quick-pick chips.
    public static func toggling(_ verb: String, in input: String) -> String {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        var tokens = input
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let index = tokens.firstIndex(where: { $0.caseInsensitiveCompare(verb) == .orderedSame }) {
            tokens.remove(at: index)
        } else {
            tokens.append(verb)
        }
        return tokens.joined(separator: " ")
    }

    /// Clear recovery guidance when `winetricks` is not found in the engine or on PATH.
    public static func missingBinaryMessage(searchedPaths: [String]) -> String {
        let checked = searchedPaths.isEmpty ? "" : " Checked: \(searchedPaths.joined(separator: ", "))."
        return "Winetricks was not found for this game's engine or on your Mac. Install it with Homebrew (`brew install winetricks`) or reinstall a GamePort engine that bundles Winetricks, then try again.\(checked)"
    }
}
