import XCTest
@testable import NXLibraryCore

final class GamePortCopyAndStorefrontTests: XCTestCase {
    func testPerformanceToggleTitlesMatchPlainLanguageVocabulary() {
        XCTAssertEqual(GamePortCopy.performanceCoresTitle, "Performance cores")
        XCTAssertEqual(GamePortCopy.metalFXTitle, "MetalFX upscaling")
        XCTAssertEqual(GamePortCopy.x87AccelerationTitle, "x87 acceleration")
        XCTAssertEqual(GamePortCopy.metalHUDTitle, "Metal HUD")
    }

    func testRendererNamesMapAllKnownRenderers() {
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "dxmt"), "DXMT")
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "dxvk"), "DXVK")
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "d3dmetal"), "D3DMetal")
        XCTAssertEqual(GamePortCopy.rendererName(forRawValue: "wined3d"), "WineD3D")
    }

    func testExecutionRunnerNamesAvoidRawValuesAndBinaryNames() {
        let english = AppLocale(language: .english, region: "US")
        let rosetta = GamePortCopy.executionRunnerName(forRawValue: "rosetta", context: english)
        let aarchx = GamePortCopy.executionRunnerName(forRawValue: "aarchx", context: english)
        let aarchxFEX = GamePortCopy.executionRunnerName(forRawValue: "aarchx-fex", context: english)

        XCTAssertEqual(rosetta, "Rosetta 2")
        XCTAssertEqual(aarchx, "Experimental translator")
        XCTAssertEqual(aarchxFEX, "Experimental translator (Alternate)")
        for name in [rosetta, aarchx, aarchxFEX] {
            XCTAssertFalse(name.localizedCaseInsensitiveContains("aarchx"))
            XCTAssertFalse(name.localizedCaseInsensitiveContains("fex"))
        }
    }

    func testHumanizedEngineIDHandlesSlugsAndEmptyInput() {
        let english = AppLocale(language: .english, region: "US")
        XCTAssertEqual(GamePortCopy.humanizedEngineID("wine-11.21-crossover", context: english), "Wine 11.21 CrossOver")
        XCTAssertEqual(GamePortCopy.humanizedEngineID("crossover-system", context: english), "CrossOver")
        XCTAssertEqual(GamePortCopy.humanizedEngineID("   ", context: english), "Windows Engine")
    }

    func testGamePortSettingsSectionSubtitleContainsNoInternalBinaryNames() {
        let subtitle = SettingsSection.gamePort.subtitle
        for forbidden in ["x87sidecar", "AArchX", "External APFS SSD", "legendary", "gogdl", "DepotDownloader"] {
            XCTAssertFalse(
                subtitle.localizedCaseInsensitiveContains(forbidden),
                "SettingsSection.gamePort subtitle should not expose \(forbidden)"
            )
        }
    }

    func testStoreAuthParserExtractsGOGCodeFromFullRedirectURL() {
        let url = "https://embed.gog.com/on_login_success?origin=client&code=gog_code_987654"
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: url, store: .gog),
            "gog_code_987654"
        )
    }

    func testStoreAuthParserExtractsEpicAuthorizationCodeFromJSON() {
        let payload = """
        {"redirectUrl":null,"authorizationCode":"epic_auth_12345","exchangeCode":null,"sid":null}
        """
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: payload, store: .epic),
            "epic_auth_12345"
        )
    }

    func testStoreAuthParserExtractsCodeFromFragmentAndQueryString() {
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: "https://example.com/cb#code=frag_42", store: .gog),
            "frag_42"
        )
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: "origin=client&code=query_99", store: .gog),
            "query_99"
        )
        XCTAssertEqual(
            GamePortStoreAuthParser.extractCode(from: "plain_token_abc", store: .epic),
            "plain_token_abc"
        )
    }

    func testStoreAuthParserRejectsURLWithoutCodeAndNullJSON() {
        XCTAssertNil(
            GamePortStoreAuthParser.extractCode(from: "https://embed.gog.com/on_login_success?origin=client", store: .gog)
        )
        XCTAssertNil(
            GamePortStoreAuthParser.extractCode(from: #"{"authorizationCode":null}"#, store: .epic)
        )
        XCTAssertNil(
            GamePortStoreAuthParser.extractCode(from: "   ", store: .epic)
        )
    }

    func testGOGAuthTokenReaderReadsNestedAndTopLevelTokens() {
        let nestedJSON = Data(#"{"46899977096215655":{"access_token":"tok_nested_123","refresh_token":"ref"}}"#.utf8)
        XCTAssertEqual(GOGAuthTokenReader.accessToken(from: nestedJSON), "tok_nested_123")

        let topLevelJSON = Data(#"{"access_token":"tok_top_456"}"#.utf8)
        XCTAssertEqual(GOGAuthTokenReader.accessToken(from: topLevelJSON), "tok_top_456")

        let emptyJSON = Data("{}".utf8)
        XCTAssertNil(GOGAuthTokenReader.accessToken(from: emptyJSON))
    }

    func testGOGLibraryParserParsesProductsAndFiltersByTitle() throws {
        let json = Data("""
        {
          "totalPages": 2,
          "products": [
            {
              "id": 1207658924,
              "title": "The Witcher 3: Wild Hunt",
              "image": "//images-1.gog.com/witcher3",
              "worksOn": { "Windows": true, "Mac": false, "Linux": false }
            },
            {
              "id": "1441974651",
              "title": "Cyberpunk 2077",
              "image": "https://images-2.gog.com/cp2077.jpg",
              "worksOn": { "Windows": true, "Mac": false }
            },
            {
              "id": 99999,
              "title": "Mac Only Title",
              "image": "",
              "worksOn": { "Windows": false, "Mac": true }
            }
          ]
        }
        """.utf8)

        let page = try XCTUnwrap(GOGLibraryParser.parseFilteredProducts(json))
        XCTAssertEqual(page.totalPages, 2)
        XCTAssertEqual(page.entries.count, 3)

        let windowsOnly = page.entries.filter(\.supportsWindows)
        XCTAssertEqual(windowsOnly.map(\.id), ["1207658924", "1441974651"])
        XCTAssertEqual(windowsOnly[0].artworkURL?.absoluteString, "https://images-1.gog.com/witcher3_product_tile_256.jpg")
        XCTAssertEqual(windowsOnly[1].artworkURL?.absoluteString, "https://images-2.gog.com/cp2077.jpg")

        let filtered = GOGLibraryParser.filter(windowsOnly, query: "witcher")
        XCTAssertEqual(filtered.map(\.title), ["The Witcher 3: Wild Hunt"])

        let byID = GOGLibraryParser.filter(windowsOnly, query: "1441974651")
        XCTAssertEqual(byID.map(\.title), ["Cyberpunk 2077"])
    }
}
