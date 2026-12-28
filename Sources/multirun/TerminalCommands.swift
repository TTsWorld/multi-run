import Foundation
import MultiRunCore
import Darwin

extension CLICommands {
    func path(_ args: [String]) throws {
        guard args.count == 1 || (args.count == 2 && args[1] == "--home") else { throw Self.usage }
        let directories = store.actualDirectories(for: try profile(args[0]))
        guard let url = args.count == 2 ? directories.home : directories.data else {
            throw MultiRunError(L("这个导入的分身没有独立的设置目录，请在原来的工具里打开。", "This imported profile has no settings folder of its own. Open it in the original tool."))
        }
        output(url.path)
    }
    func env(_ args: [String]) throws {
        guard args.count == 1 else { throw Self.usage }
        let selected = try profile(args[0])
        let values = try TerminalSession.environment(profile: selected, directories: store.directories(for: selected), base: [:])
        if selected.origin != .system { output("unset " + TerminalSession.accountVariables.joined(separator: " ")) }
        for key in values.keys.sorted() {
            guard key.range(of: "^[A-Za-z_][A-Za-z_0-9]*$", options: .regularExpression) != nil else { continue }
            output("export \(key)=\(SystemCommands.quote(values[key]!))")
        }
    }
    func code(_ args: [String]) throws {
        guard let selector = args.first else { throw Self.usage }
        let selected = try profile(selector)
        try store.validateForLaunch(selected)
        let values = try TerminalSession.environment(profile: selected, directories: store.directories(for: selected), base: environment)
        if selected.client == .codex {
            for message in try controller.reconcileForTerminal(selected) { diagnostic(message) }
        }
        let executable = try TerminalSession.executable(client: selected.client, environment: values, application: locator.find(selected.client)?.url)
        try execute(executable, Array(args.dropFirst()), values)
    }
    func version(_ args: [String]) throws {
        guard args.isEmpty else { throw Self.usage }
        output(ApplicationBundle.version(at: target))
    }
    static func exec(_ file: URL, arguments: [String], environment: [String: String]) throws {
        var argv = ([file.path] + arguments).map { strdup($0) } + [nil]
        var envp = environment.keys.sorted().map { strdup($0 + "=" + environment[$0]!) } + [nil]
        defer { for value in argv { free(value) }; for value in envp { free(value) } }
        _ = argv.withUnsafeMutableBufferPointer { argv in envp.withUnsafeMutableBufferPointer { envp in execve(file.path, argv.baseAddress!, envp.baseAddress!) } }
        throw MultiRunError(L("无法运行 \(file.path)：\(String(cString: strerror(errno)))。请检查命令行工具的权限。", "Couldn’t run \(file.path): \(String(cString: strerror(errno))). Check the command line tool’s permissions."))
    }
}
