import Darwin
import Foundation

/// Shared HTTPS and host-allowlist validation for remote media URLs and redirect hops.
/// Requires `https`, forbids embedded credentials and non-default ports, and rejects
/// loopback, link-local, private IP literals, and `.local` / single-label hostnames.
public enum RemoteMediaURL {
    /// Whether `url` uses HTTPS on port 443 (or default), has no userinfo, and targets a public host.
    public static func isPublicHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = normalizedHost(url) else {
            return false
        }
        return isPublicHost(host)
    }

    /// Whether `url` is a public HTTPS URL whose host matches one of `allowedDomains` or `exactHosts`.
    /// When both lists are empty, this is equivalent to `isPublicHTTPS(_:)`.
    public static func isTrusted(_ url: URL, allowedDomains: [String] = [], exactHosts: [String] = []) -> Bool {
        guard isPublicHTTPS(url), let host = normalizedHost(url) else { return false }
        if allowedDomains.isEmpty && exactHosts.isEmpty { return true }
        if exactHosts.contains(where: { $0.lowercased() == host }) { return true }
        return allowedDomains.contains { matchesDomain(host, $0) }
    }

    /// Trusted Steam CDN domains for Steam poster, hero, header, and logo URLs.
    public static let steamCDNDomains = ["steamstatic.com", "steamusercontent.com"]

    /// Whether `url` is a public HTTPS URL hosted on Steam's trusted CDN domains.
    public static func isSteamCDN(_ url: URL) -> Bool {
        isTrusted(url, allowedDomains: steamCDNDomains)
    }

    /// Whether `host` equals `domain` or is a strict subdomain of `domain`.
    public static func matchesDomain(_ host: String, _ domain: String) -> Bool {
        let normalizedDomain = domain.lowercased()
        guard !normalizedDomain.isEmpty, !host.hasPrefix(".") else { return false }
        return host == normalizedDomain || host.hasSuffix(".\(normalizedDomain)")
    }

    /// Lowercased host with any single trailing DNS dot and IPv6 brackets removed, or nil if invalid.
    static func normalizedHost(_ url: URL) -> String? {
        guard var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host.hasSuffix(".") {
            host = String(host.dropLast())
        }
        guard !host.isEmpty,
              !host.hasPrefix("."),
              !host.contains(".."),
              !host.contains("%"),
              !host.contains(where: \.isWhitespace) else {
            return nil
        }
        return host
    }

    private static func isPublicHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost")
            || host == "local" || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") {
            return false
        }

        // Strict dotted-quad IPv4 literal.
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            return !isNonPublicIPv4(UInt32(bigEndian: addr4.s_addr))
        }

        // IPv6 literal (or malformed colon host).
        if host.contains(":") {
            var addr6 = in6_addr()
            guard inet_pton(AF_INET6, host, &addr6) == 1 else { return false }
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            return !isNonPublicIPv6(bytes)
        }

        // Legacy IPv4 literal forms (octal, hex, decimal integer, short dotted forms like 127.1).
        if inet_aton(host, &addr4) != 0 {
            return !isNonPublicIPv4(UInt32(bigEndian: addr4.s_addr))
        }

        // Require a multi-label public DNS name.
        return host.contains(".")
    }

    private static func isNonPublicIPv4(_ ip: UInt32) -> Bool {
        // 0.0.0.0/8 (unspecified / current network)
        if (ip & 0xFF00_0000) == 0x0000_0000 { return true }
        // 10.0.0.0/8 (RFC 1918 private)
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return true }
        // 100.64.0.0/10 (RFC 6598 CGNAT)
        if (ip & 0xFFC0_0000) == 0x6440_0000 { return true }
        // 127.0.0.0/8 (loopback)
        if (ip & 0xFF00_0000) == 0x7F00_0000 { return true }
        // 169.254.0.0/16 (link-local / cloud metadata)
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return true }
        // 172.16.0.0/12 (RFC 1918 private)
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true }
        // 192.0.0.0/24 (IETF protocol assignments)
        if (ip & 0xFFFF_FF00) == 0xC000_0000 { return true }
        // 192.168.0.0/16 (RFC 1918 private)
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true }
        // 198.18.0.0/15 (benchmarking)
        if (ip & 0xFFFE_0000) == 0xC612_0000 { return true }
        // 224.0.0.0/4 (multicast) and 240.0.0.0/4 (reserved / broadcast)
        if (ip & 0xE000_0000) == 0xE000_0000 { return true }
        return false
    }

    private static func isNonPublicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        // Unspecified (::) and loopback (::1)
        if bytes[0 ..< 15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) { return true }
        // IPv4-mapped (::ffff:0:0/96)
        if bytes[0 ..< 10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let ip4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isNonPublicIPv4(ip4)
        }
        // IPv4-compatible (::/96, deprecated)
        if bytes[0 ..< 12].allSatisfy({ $0 == 0 }) { return true }
        // Unique Local Addresses (fc00::/7)
        if (bytes[0] & 0xFE) == 0xFC { return true }
        // Link-local (fe80::/10) and deprecated site-local (fec0::/10)
        if bytes[0] == 0xFE && ((bytes[1] & 0xC0) == 0x80 || (bytes[1] & 0xC0) == 0xC0) { return true }
        // Multicast (ff00::/8)
        if bytes[0] == 0xFF { return true }
        return false
    }
}
