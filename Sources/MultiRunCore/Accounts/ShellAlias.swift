// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

public enum ShellAlias {
    public static func name(client: ClientKind, displayName: String, desktop: Bool) -> String {
        let slug = displayName.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return (desktop ? "open-" : "") + client.rawValue + "-" + (slug.isEmpty ? L("分身", "profile") : slug)
    }
    public static func open(profile: Profile, application: URL, directories: ProfileDirectories) throws -> String {
        let plan = try LaunchPlan(profile: profile, applicationURL: application, directories: directories)
        let clean = profile.origin == .system ? "" : cleanEnvironment(TerminalSession.accountVariables) + " "
        return alias(name(client: profile.client, displayName: profile.name, desktop: true),
                     clean + openCommand("open", application: plan.applicationURL, arguments: plan.arguments, environment: plan.environment))
    }
    public static func terminal(profile: Profile, directories: ProfileDirectories, application: URL? = nil) throws -> String {
        let values = try TerminalSession.environment(profile: profile, directories: directories, base: [:])
        var parts = profile.origin == .system ? [] : [cleanEnvironment(TerminalSession.accountVariables)]
        parts += values.keys.sorted().map { SystemCommands.quote($0 + "=" + values[$0]!) }
        if profile.client == .codex, let application {
            parts.append("\"$(command -v codex 2>/dev/null || printf '%s' \(SystemCommands.quote(TerminalSession.codexFallback(in: application).path)))\"")
        } else { parts.append(ClientSpec(profile.client).command) }
        return alias(name(client: profile.client, displayName: profile.name, desktop: false), parts.joined(separator: " "))
    }
    static func cleanEnvironment(_ variables: [String]) -> String { "/usr/bin/env " + variables.map { "-u " + SystemCommands.quote($0) }.joined(separator: " ") }
    static func alias(_ name: String, _ command: String) -> String { "alias " + SystemCommands.quote(name + "=" + command) }
    static func openCommand(_ command: String, application: URL, arguments: [String], environment: [String: String]) -> String {
        var parts = [SystemCommands.quote(command), "-n", "-a", SystemCommands.quote(application.path)]
        for key in environment.keys.sorted() { parts += ["--env", SystemCommands.quote(key + "=" + environment[key]!)] }
        if !arguments.isEmpty { parts += ["--args"] + arguments.map(SystemCommands.quote) }
        return parts.joined(separator: " ")
    }
}
