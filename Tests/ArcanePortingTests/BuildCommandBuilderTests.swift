@testable import ArcanePorting
@testable import NXLibraryCore
import XCTest

final class BuildCommandBuilderTests: XCTestCase {
    func testExtractedInputOmitsKeysAndNamesSelectedTitleAndVersion() {
        let repo = URL(fileURLWithPath: "/tmp/engine")
        let command = BuildCommandBuilder.make(repo: repo,
                                               toolchain: EngineToolchain.resolve(runtime: nil, repo: repo),
                                               workspace: URL(fileURLWithPath: "/tmp/dump"), keys: nil,
                                               output: URL(fileURLWithPath: "/tmp/Game.app"),
                                               developerDir: URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer"),
                                               titleId: "0400000000000000", packageVersion: "v65536")
        XCTAssertFalse(command.arguments.contains("-k"))
        XCTAssertTrue(command.arguments.contains("--title-id"))
        XCTAssertTrue(command.arguments.contains("0400000000000000"))
        XCTAssertTrue(command.arguments.contains("-p"))
        XCTAssertTrue(command.arguments.contains("v65536"))
    }
    func testEachGameSuppliesItsBuildLanguageAndAutoAddsNoOverride() throws {
        let repo = URL(fileURLWithPath: "/tmp/repo")
        for language in ["it", "ja", "auto"] {
            let config = GameRuntimeConfig(language: language)
            let command = BuildCommandBuilder.make(repo: repo,
                                                   toolchain: EngineToolchain.resolve(runtime: nil, repo: repo),
                                                   workspace: URL(fileURLWithPath: "/tmp/work"), keys: URL(fileURLWithPath: "/tmp/prod.keys"),
                                                   output: URL(fileURLWithPath: "/tmp/Game.app"),
                                                   developerDir: URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer"),
                                                   language: config.languageForBuild)
            if language == "auto" {
                XCTAssertFalse(command.arguments.contains("-l"))
            } else {
                let flag = try XCTUnwrap(command.arguments.firstIndex(of: "-l"))
                XCTAssertEqual(command.arguments[flag + 1], language)
            }
        }
    }

    func testMacOnlyJSONCommand() {
        let repo = URL(fileURLWithPath: "/tmp/repo")
        let cmd = BuildCommandBuilder.make(
            repo: repo, toolchain: EngineToolchain.resolve(runtime: nil, repo: repo),
            workspace: URL(fileURLWithPath: "/tmp/work"),
            keys: URL(fileURLWithPath: "/tmp/prod.keys"),
            output: URL(fileURLWithPath: "/tmp/Game.app"),
            developerDir: URL(fileURLWithPath: "/Applications/Xcode-beta.app/Contents/Developer")
        )
        XCTAssertTrue(cmd.arguments.contains("--platform"))
        XCTAssertTrue(cmd.arguments.contains("mac-app"))
        XCTAssertTrue(cmd.arguments.contains("--progress"))
        XCTAssertTrue(cmd.arguments.contains("json"))
        XCTAssertFalse(cmd.arguments.contains("--show-fps"))
        XCTAssertFalse(cmd.arguments.contains("--allow-other-metal"))
        XCTAssertTrue(cmd.environment["DEVELOPER_DIR"]?.contains("Xcode-beta") == true)
    }

    func testUntestedToolchainOverrideReachesTheEngine() {
        let repo = URL(fileURLWithPath: "/tmp/repo")
        let cmd = BuildCommandBuilder.make(
            repo: repo,
            toolchain: EngineToolchain.resolve(runtime: nil, repo: repo),
            workspace: URL(fileURLWithPath: "/tmp/work"),
            keys: URL(fileURLWithPath: "/tmp/prod.keys"),
            output: URL(fileURLWithPath: "/tmp/Game.app"),
            developerDir: URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer"),
            allowUntestedToolchain: true
        )
        XCTAssertTrue(cmd.arguments.contains("--allow-other-metal"))
    }

    func testMotionAndRomfsFlags() {
        let repo = URL(fileURLWithPath: "/tmp/repo")
        let cmd = BuildCommandBuilder.make(
            repo: repo,
            toolchain: EngineToolchain.resolve(runtime: nil, repo: repo),
            workspace: URL(fileURLWithPath: "/tmp/work"),
            keys: URL(fileURLWithPath: "/tmp/prod.keys"),
            output: URL(fileURLWithPath: "/tmp/Game.app"),
            developerDir: URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer"),
            motion: true,
            romfsMode: "separate"
        )
        XCTAssertTrue(cmd.arguments.contains("--motion"))
        XCTAssertTrue(cmd.arguments.contains("--romfs"))
        XCTAssertTrue(cmd.arguments.contains("separate"))
    }

    func testBuildCommandUsesToolchain() {
        let repo = URL(fileURLWithPath: "/tmp/repo")
        let runtime = BundledRuntime(root: URL(fileURLWithPath: "/App/Contents/Resources/Runtime"))
        let toolchain = EngineToolchain.resolve(runtime: runtime, repo: repo)
        let cmd = BuildCommandBuilder.make(
            repo: repo, toolchain: toolchain,
            workspace: URL(fileURLWithPath: "/tmp/work"),
            keys: URL(fileURLWithPath: "/tmp/prod.keys"),
            output: URL(fileURLWithPath: "/tmp/Game.app"),
            developerDir: URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer")
        )
        XCTAssertEqual(cmd.executable, toolchain.python)
        XCTAssertTrue(cmd.environment["PATH"]?.hasPrefix("/App/Contents/Resources/Runtime/bin:") == true)
        XCTAssertEqual(cmd.environment["PYTHONNOUSERSITE"], "1")
        XCTAssertEqual(cmd.environment["PYTHONUNBUFFERED"], "1")
    }
}
