import XCTest
@testable import NXLibraryCore

final class RemoteMediaURLTests: XCTestCase {
    func testAcceptsPublicHTTPSURLs() {
        XCTAssertTrue(RemoteMediaURL.isPublicHTTPS(URL(string: "https://example.com/image.png")!))
        XCTAssertTrue(RemoteMediaURL.isPublicHTTPS(URL(string: "HTTPS://CDN.EXAMPLE.COM:443/path/to/art.jpg")!))
        XCTAssertTrue(RemoteMediaURL.isPublicHTTPS(URL(string: "https://upload.wikimedia.org/logo.png")!))
    }

    func testRejectsNonHTTPSCredentialsAndNonDefaultPorts() {
        let rejected = [
            "http://example.com/image.png",
            "file:///etc/passwd",
            "ftp://example.com/image.png",
            "https://user@example.com/image.png",
            "https://user:pass@example.com/image.png",
            "https://example.com:8443/image.png",
            "https://example.com:80/image.png",
            "https://example.com:8080/image.png",
        ]
        for raw in rejected {
            let url = URL(string: raw)!
            XCTAssertFalse(RemoteMediaURL.isPublicHTTPS(url), "Expected rejection for \(raw)")
        }
    }

    func testRejectsLoopbackPrivateLinkLocalAndLocalHostnames() {
        let rejected = [
            "https://localhost/a.png",
            "https://sub.localhost/a.png",
            "https://printer.local/a.png",
            "https://service.internal/a.png",
            "https://intranet/a.png",
            "https://127.0.0.1/a.png",
            "https://127.0.0.1:443/a.png",
            "https://127.1/a.png",
            "https://2130706433/a.png",
            "https://0.0.0.0/a.png",
            "https://10.0.0.1/a.png",
            "https://100.64.0.1/a.png",
            "https://169.254.169.254/latest/meta-data",
            "https://172.16.0.1/a.png",
            "https://172.31.255.254/a.png",
            "https://192.168.1.1/a.png",
            "https://[::1]/a.png",
            "https://[::]/a.png",
            "https://[fe80::1]/a.png",
            "https://[fc00::1]/a.png",
            "https://[fd12:3456:789a::1]/a.png",
            "https://[::ffff:127.0.0.1]/a.png",
            "https://[::ffff:10.0.0.1]/a.png",
        ]
        for raw in rejected {
            if let url = URL(string: raw) {
                XCTAssertFalse(RemoteMediaURL.isPublicHTTPS(url), "Expected rejection for \(raw)")
            }
        }
    }

    func testDomainAndExactHostAllowlists() {
        let wallhaven = URL(string: "https://w.wallhaven.cc/full/qr/wallhaven-qrppoq.png")!
        let spoofed = URL(string: "https://evilwallhaven.cc/full/qr/wallhaven-qrppoq.png")!
        let exact = URL(string: "https://danbooru.donmai.us/posts/1")!
        let sub = URL(string: "https://cdn.donmai.us/original/1.jpg")!

        XCTAssertTrue(RemoteMediaURL.isTrusted(wallhaven, allowedDomains: ["wallhaven.cc"]))
        XCTAssertFalse(RemoteMediaURL.isTrusted(spoofed, allowedDomains: ["wallhaven.cc"]))
        XCTAssertTrue(RemoteMediaURL.isTrusted(exact, exactHosts: ["danbooru.donmai.us"]))
        XCTAssertFalse(RemoteMediaURL.isTrusted(sub, exactHosts: ["danbooru.donmai.us"]))
        XCTAssertTrue(RemoteMediaURL.isTrusted(sub, allowedDomains: ["donmai.us"]))
    }

    func testSteamCDNAllowlist() {
        XCTAssertTrue(RemoteMediaURL.isSteamCDN(URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/440/header.jpg")!))
        XCTAssertTrue(RemoteMediaURL.isSteamCDN(URL(string: "https://cdn.steamusercontent.com/ugc/123/art.png")!))
        XCTAssertFalse(RemoteMediaURL.isSteamCDN(URL(string: "http://shared.fastly.steamstatic.com/header.jpg")!))
        XCTAssertFalse(RemoteMediaURL.isSteamCDN(URL(string: "https://evilsteamstatic.com/header.jpg")!))
        XCTAssertFalse(RemoteMediaURL.isSteamCDN(URL(string: "https://127.0.0.1/header.jpg")!))
        XCTAssertFalse(RemoteMediaURL.isSteamCDN(URL(string: "https://169.254.169.254/latest/meta-data")!))
    }
}
