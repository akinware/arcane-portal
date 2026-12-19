import Foundation

/// Shared plain-language copy for Windows / GamePort controls, renderers, execution runners, and engine names.
/// Keeps `WindowsGamesConsoleView`, `WindowsOptionsView`, and `SettingsGamePortSection` aligned on one vocabulary.
public enum GamePortCopy {
    // MARK: - Performance Toggle Titles

    public static var performanceCoresTitle: String { L10n.text("Performance cores") }
    public static var metalFXTitle: String { L10n.text("MetalFX upscaling") }
    public static var x87AccelerationTitle: String { L10n.text("x87 acceleration") }
    public static var metalHUDTitle: String { L10n.text("Metal HUD") }

    // MARK: - Renderer Names

    /// Maps a `GamePortKit.Renderer.rawValue` to its consistent plain-language name.
    public static func rendererName(forRawValue rawValue: String) -> String {
        switch rawValue.lowercased() {
        case "dxmt": return "DXMT"
        case "dxvk": return "DXVK"
        case "d3dmetal": return "D3DMetal"
        case "wined3d": return "WineD3D"
        default: return rawValue.uppercased()
        }
    }

    // MARK: - Execution Runner Names

    /// Maps a `GamePortKit.ExecutionRunner.rawValue` to its consistent plain-language name.
    public static func executionRunnerName(forRawValue rawValue: String, context: AppLocale? = nil) -> String {
        switch rawValue.lowercased() {
        case "rosetta":
            return L10n.text("Rosetta 2", context: context)
        case "aarchx":
            return L10n.text("Experimental translator", context: context)
        case "aarchx-fex":
            return L10n.text("Experimental translator (Alternate)", context: context)
        default:
            return L10n.text("Rosetta 2", context: context)
        }
    }

    // MARK: - Engine Identifier Fallback

    /// Converts an unknown internal engine identifier slug (such as `wine-11.21-crossover`) into a readable label
    /// when its manifest display name is unavailable.
    public static func humanizedEngineID(_ engineID: String, context: AppLocale? = nil) -> String {
        let trimmed = engineID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L10n.text("Windows Engine", context: context) }
        if trimmed.lowercased().contains("crossover") && !trimmed.lowercased().contains("wine") {
            return "CrossOver"
        }
        let tokens = trimmed
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map { token -> String in
                let raw = String(token)
                switch raw.lowercased() {
                case "wine": return "Wine"
                case "crossover": return "CrossOver"
                case "powerkit": return "PowerKit"
                case "staging": return "Staging"
                case "gptk": return "GPTK"
                default:
                    if raw.first?.isNumber == true { return raw }
                    return raw.prefix(1).uppercased() + raw.dropFirst()
                }
            }
        return tokens.isEmpty ? L10n.text("Windows Engine", context: context) : tokens.joined(separator: " ")
    }
}

/// Extracts OAuth authorization codes from Epic Games and GOG callback URLs or redirect JSON payloads
/// so players never have to manually slice `authorizationCode` or `code=` parameters.
public enum GamePortStoreAuthParser {
    public enum Store: Equatable, Sendable {
        case epic
        case gog
    }

    /// Returns an authorization code if `input` is a redirect URL, Epic redirect JSON response, or raw code.
    public static func extractCode(from input: String, store: Store) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. JSON payload returned by Epic's `/id/api/redirect` page.
        if trimmed.first == "{", let code = extractCodeFromJSON(trimmed) {
            return code
        }
        if let jsonRange = trimmed.range(of: #"\{[^\{\}]*"authorizationCode"[^\{\}]*\}"#, options: .regularExpression),
           let code = extractCodeFromJSON(String(trimmed[jsonRange])) {
            return code
        }

        // 2. Full redirect URL with query or fragment parameters.
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return extractCode(from: url, store: store)
        }

        // 3. Partial query string pasted directly (e.g. `origin=client&code=abc` or `code=abc`).
        if trimmed.contains("=") {
            if let fromQuery = extractCodeFromQueryString(trimmed) {
                return fromQuery
            }
        }

        // 4. Reject anything that looks like a broken URL or JSON without a valid code.
        let lowered = trimmed.lowercased()
        if lowered.contains("://") || lowered.contains("{") || lowered.contains("}") || trimmed.contains(where: \.isWhitespace) {
            return nil
        }

        return trimmed
    }

    /// Extracts the OAuth authorization code from a captured callback URL.
    public static func extractCode(from url: URL, store: Store) -> String? {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            if let items = components.queryItems {
                let preferredKeys: [String] = store == .epic
                    ? ["authorizationCode", "code"]
                    : ["code", "authorizationCode"]
                for key in preferredKeys {
                    if let value = items.first(where: { $0.name == key })?.value?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !value.isEmpty {
                        return value
                    }
                }
            }
            if let fragment = components.fragment, let code = extractCodeFromQueryString(fragment) {
                return code
            }
        }
        return nil
    }

    private static func extractCodeFromJSON(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        for key in ["authorizationCode", "code"] {
            if let raw = object[key] as? String {
                let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !code.isEmpty { return code }
            }
        }
        return nil
    }

    private static func extractCodeFromQueryString(_ query: String) -> String? {
        var components = URLComponents()
        components.percentEncodedQuery = query.hasPrefix("?") ? String(query.dropFirst()) : query
        guard let items = components.queryItems else { return nil }
        for key in ["authorizationCode", "code"] {
            if let value = items.first(where: { $0.name == key })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

/// An owned GOG game entry parsed from the authenticated GOG library API.
public struct GOGCatalogEntry: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let artworkURL: URL?
    public let supportsWindows: Bool

    public init(id: String, title: String, artworkURL: URL? = nil, supportsWindows: Bool = true) {
        self.id = id
        self.title = title
        self.artworkURL = artworkURL
        self.supportsWindows = supportsWindows
    }
}

/// Reads the OAuth access token stored by `gogdl` in its `auth.json` file.
public enum GOGAuthTokenReader {
    public static let defaultClientID = "46899977096215655"

    public static func accessToken(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let clientDict = root[defaultClientID] as? [String: Any],
           let token = nonEmptyString(clientDict["access_token"]) {
            return token
        }
        if let token = nonEmptyString(root["access_token"]) {
            return token
        }
        for value in root.values {
            if let nested = value as? [String: Any],
               let token = nonEmptyString(nested["access_token"]) {
                return token
            }
        }
        return nil
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Parses and searches paginated owned-game responses from `embed.gog.com/account/getFilteredProducts`.
public enum GOGLibraryParser {
    public struct Page: Equatable, Sendable {
        public let entries: [GOGCatalogEntry]
        public let totalPages: Int

        public init(entries: [GOGCatalogEntry], totalPages: Int) {
            self.entries = entries
            self.totalPages = totalPages
        }
    }

    public static func parseFilteredProducts(_ data: Data) -> Page? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let products = root["products"] as? [[String: Any]] else {
            return nil
        }

        let totalPages = max(1, (root["totalPages"] as? Int) ?? (root["totalPages"] as? NSNumber)?.intValue ?? 1)
        var entries: [GOGCatalogEntry] = []
        entries.reserveCapacity(products.count)

        for product in products {
            guard let id = parseProductID(product["id"]) else { continue }
            let title = (product["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? id
            guard !title.isEmpty else { continue }

            let supportsWindows: Bool
            if let worksOn = product["worksOn"] as? [String: Any], let win = worksOn["Windows"] as? Bool {
                supportsWindows = win
            } else {
                supportsWindows = true
            }

            let artworkURL = normalizeImageURL(product["image"] as? String)
            entries.append(GOGCatalogEntry(
                id: id,
                title: title,
                artworkURL: artworkURL,
                supportsWindows: supportsWindows
            ))
        }

        return Page(entries: entries, totalPages: totalPages)
    }

    /// Filters GOG entries by title (case- and diacritic-insensitive) or exact numeric ID.
    public static func filter(_ entries: [GOGCatalogEntry], query: String) -> [GOGCatalogEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        return entries.filter { entry in
            entry.title.localizedCaseInsensitiveContains(trimmed) || entry.id == trimmed
        }
    }

    private static func parseProductID(_ raw: Any?) -> String? {
        if let intID = raw as? Int { return String(intID) }
        if let numID = raw as? NSNumber { return String(numID.int64Value) }
        if let strID = raw as? String {
            let trimmed = strID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private static func normalizeImageURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") {
            trimmed = "https:" + trimmed
        }
        let lowered = trimmed.lowercased()
        let hasImageExtension = lowered.hasSuffix(".jpg") || lowered.hasSuffix(".jpeg")
            || lowered.hasSuffix(".png") || lowered.hasSuffix(".webp")
        if !hasImageExtension && lowered.contains("gog") {
            trimmed += "_product_tile_256.jpg"
        }
        return URL(string: trimmed)
    }
}
