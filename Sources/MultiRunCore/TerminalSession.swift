import Foundation
import Darwin

public enum TerminalSession {
    public static let accountVariables = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                                          "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
                                          "CODEX_HOME", "CODEX_SQLITE_HOME", "CODEX_ELECTRON_USER_DATA_PATH", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_API_KEY", "OPENAI_BASE_URL"]

    public static func environment(profile: Profile, directories: ProfileDirectories, base: [String: String]) throws -> [String: String] {
        guard profile.origin != .system else { return base }
        guard profile.origin != .imported || directories.home != nil || profile.group != nil else {
            throw MultiRunError(L("这个导入的分身没有独立的终端目录，请在原来的工具里打开。", "This imported profile has no Terminal folder of its own. Open it in the original tool."))
        }
        var result = base
        for key in accountVariables { result.removeValue(forKey: key) }
        if let home = directories.home {
            result[ClientSpec(profile.client).homeVariable] = home.path
            if profile.client == .codex { result["CODEX_SQLITE_HOME"] = home.path }
        }
        return result
    }

    public static func codexFallback(in application: URL) -> URL {
        application.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
    }

    private static func missingCommand(_ client: ClientKind) -> String {
        let command = ClientSpec(client).command
        return L("没有找到 \(command) 命令，请安装命令行工具或检查 PATH。", "The \(command) command wasn’t found. Install the command line tool or check your PATH.")
    }

    public static func executable(client: ClientKind, environment: [String: String], application: URL?) throws -> URL {
        let fm = FileManager.default
        func usable(_ file: URL) -> Bool {
            var directory: ObjCBool = false
            return fm.fileExists(atPath: file.path, isDirectory: &directory) && !directory.boolValue && fm.isExecutableFile(atPath: file.path)
        }
        for entry in (environment["PATH"] ?? "/usr/bin:/bin").components(separatedBy: ":") {
            let folder = URL(fileURLWithPath: entry.isEmpty ? fm.currentDirectoryPath : entry, isDirectory: true)
            let file = folder.appendingPathComponent(ClientSpec(client).command)
            if usable(file) { return file }
        }
        if client == .codex, let application {
            let file = codexFallback(in: application)
            if usable(file) { return file }
        }
        throw MultiRunError(missingCommand(client))
    }

    public static func script(profile: Profile, directories: ProfileDirectories, application: URL? = nil) throws -> String {
        guard profile.origin != .imported || directories.home != nil || profile.group != nil else {
            throw MultiRunError(L("这个导入的分身没有独立的终端目录，无法在终端打开；请在原来的工具里打开。", "This imported profile has no Terminal folder of its own, so it can’t open in Terminal. Open it in the original tool."))
        }
        let values = try environment(profile: profile, directories: directories, base: [:])
        let quote = SystemCommands.quote
        let command = ClientSpec(profile.client).command
        var lines = ["#!/bin/zsh", "cd ~ || exit 1"]
        if profile.origin != .system { lines.append("unset " + accountVariables.joined(separator: " ")) }
        for key in values.keys.sorted() { lines.append("export \(key)=\(quote(values[key]!))") }
        lines += ["if command -v \(command) >/dev/null 2>&1; then", command]
        if profile.client == .codex, let application {
            let fallback = quote(codexFallback(in: application).path)
            lines += ["elif [ -f \(fallback) ] && [ -x \(fallback) ]; then", fallback]
        }
        lines += ["else", "printf '%s\\n' \(quote(missingCommand(profile.client))) >&2", "false", "fi", "status_code=$?",
                  "printf '\\n%s\\n' \(quote(L("要继续使用这个账号，请从 Multi-run 重新打开", "To keep using this account, reopen it from Multi-run.")))", "exit $status_code"]
        return lines.joined(separator: "\n") + "\n"
    }

    public static func write(profile: Profile, store: ProfileStore, directory: URL, application: URL? = nil) throws -> URL {
        try store.validateForLaunch(profile)
        let content = try script(profile: profile, directories: store.directories(for: profile), application: application)
        try FileSafety.privateDirectory(directory)
        let file = directory.appendingPathComponent("MultiRun-\(profile.id.uuidString).command")
        if try FileSafety.exists(file) { try FileSafety.require(file, type: S_IFREG) }
        let staged = directory.appendingPathComponent(".\(UUID().uuidString).command")
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileSafety.atomicWrite(Data(content.utf8), to: staged)
        guard chmod(staged.path, 0o700) == 0 else {
            throw MultiRunError(L("无法限制文件权限，请检查目录权限后重试。", "Couldn’t restrict the file’s permissions. Check the folder permissions and try again."))
        }
        guard rename(staged.path, file.path) == 0 else {
            throw MultiRunError(L("无法保存 \(file.path)。请检查目录权限和磁盘空间。", "Couldn’t save \(file.path). Check the folder permissions and your disk space."))
        }
        return file
    }
}
