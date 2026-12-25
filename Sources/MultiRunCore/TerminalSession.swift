// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

public enum TerminalSession {

    public static let accountVariables = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                                          "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
                                          "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_API_KEY", "OPENAI_BASE_URL"]

    public static func environment(profile: Profile, directories: ProfileDirectories, base: [String: String]) throws -> [String: String] {
        guard profile.origin != .imported || directories.home != nil || profile.group != nil else {
            throw MultiRunError(L("这个导入的分身没有独立的终端目录，请在原来的工具里打开。", "This imported profile has no Terminal folder of its own. Open it in the original tool."))
        }
        guard profile.origin != .system else { return base }
        var result = base
        for key in accountVariables { result[key] = nil }
        if let home = directories.home {
            result[ClientSpec(profile.client).homeVariable] = home.path
            if profile.client == .codex { result["CODEX_SQLITE_HOME"] = home.path }
        }
        return result
    }

    public static func codexFallback(in application: URL) -> URL {
        application.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
    }

    public static func executable(client: ClientKind, environment: [String: String], application: URL?) throws -> URL {
        for path in (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":", omittingEmptySubsequences: false) {
            let file = URL(fileURLWithPath: path.isEmpty ? FileManager.default.currentDirectoryPath : String(path)).appendingPathComponent(ClientSpec(client).command)
            if FileManager.default.isExecutableFile(atPath: file.path) { return file }
        }
        if client == .codex, let application {
            let file = codexFallback(in: application)
            if FileManager.default.isExecutableFile(atPath: file.path) { return file }
        }
        throw MultiRunError(L("没有找到 \(ClientSpec(client).command) 命令，请安装命令行工具或检查 PATH。", "The \(ClientSpec(client).command) command wasn’t found. Install the command line tool or check your PATH."))
    }

    public static func script(profile: Profile, directories: ProfileDirectories, application: URL? = nil) throws -> String {
        guard profile.origin != .imported || directories.home != nil || profile.group != nil else {
            throw MultiRunError(L("这个导入的分身没有独立的终端目录，无法在终端打开；请在原来的工具里打开。", "This imported profile has no Terminal folder of its own, so it can’t open in Terminal. Open it in the original tool."))
        }
        var lines = ["#!/bin/zsh"]
        if profile.origin != .system {
            lines.append("unset " + accountVariables.joined(separator: " "))
        }
        if let home = directories.home, profile.origin != .system {
            lines.append("export \(ClientSpec(profile.client).homeVariable)=\(SystemCommands.quote(home.path))")
            if profile.client == .codex { lines.append("export CODEX_SQLITE_HOME=\(SystemCommands.quote(home.path))") }
        }
        var command = ClientSpec(profile.client).command
        if profile.client == .codex, let application {
            let fallback = codexFallback(in: application).path
            command = "if command -v codex >/dev/null 2>&1; then codex; else " + SystemCommands.quote(fallback) + "; fi"
        }
        lines += ["cd ~", command, "client_status=$?",
                  "print -r -- \(SystemCommands.quote(L("要继续使用这个账号，请从 Multi-run 重新打开", "To keep using this account, reopen it from Multi-run.")))", "exit \"$client_status\""]
        return lines.joined(separator: "\n") + "\n"
    }

    public static func write(profile: Profile, store: ProfileStore, directory: URL, application: URL? = nil) throws -> URL {
        try store.validateForLaunch(profile)
        try FileSafety.privateDirectory(directory)
        let url = directory.appendingPathComponent("MultiRun-\(profile.id.uuidString).command")
        try FileSafety.atomicWrite(Data(try script(profile: profile, directories: store.directories(for: profile), application: application).utf8), to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}
