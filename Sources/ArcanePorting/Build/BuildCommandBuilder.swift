import Foundation
import NXLibraryCore

public enum BuildCommandBuilder {
    public static func make(
        repo: URL,
        toolchain: EngineToolchain,
        workspace: URL,
        keys: URL?,
        output: URL,
        developerDir: URL,
        appName: String? = nil,
        bundleId: String? = nil,
        language: String? = nil,
        gpu: String? = nil,
        envFile: URL? = nil,
        motion: Bool? = nil,
        romfsMode: String? = nil,
        titleId: String? = nil,
        programIndex: Int? = nil,
        packageVersion: String? = nil,
        allowUntestedToolchain: Bool = false,
        extraArguments: [String] = []
    ) -> BuildCommand {
        var args = [
            repo.appendingPathComponent("scripts/build_ipa_from_nsp.py").path,
            workspace.path,
            "--platform", "mac-app",
            "--progress", "json",
            "-o", output.path,
            "--keep-extracted"
        ]
        if let keys { args += ["-k", keys.path] }
        if let titleId { args += ["--title-id", titleId] }
        if let programIndex { args += ["--program", String(programIndex)] }
        if let packageVersion { args += ["-p", packageVersion] }
        if let appName, !appName.isEmpty { args += ["--app-name", appName] }
        if let bundleId, !bundleId.isEmpty { args += ["--bundle-id", bundleId] }
        if let language, !language.isEmpty { args += ["-l", language] }
        if let gpu, !gpu.isEmpty { args += ["--gpu", gpu] }
        if let envFile { args += ["--env-file", envFile.path] }
        if let motion { args.append(motion ? "--motion" : "--no-motion") }
        if let romfsMode, !romfsMode.isEmpty { args += ["--romfs", romfsMode] }
        // Since nxnative 4f24ce6 the engine itself refuses a non-certified
        // Metal compiler unless this flag is present. Keep it tied to the
        // app's explicit, persisted override.
        if allowUntestedToolchain { args.append("--allow-other-metal") }
        args += extraArguments

        var env = toolchain.environment(base: ProcessInfo.processInfo.environment, developerDir: developerDir)
        env["PYTHONUNBUFFERED"] = "1"
        return BuildCommand(executable: toolchain.python, arguments: args,
                            environment: env, workingDirectory: repo)
    }
}
