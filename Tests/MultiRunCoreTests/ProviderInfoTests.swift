import XCTest
@testable import MultiRunCore

// 分身设置里服务商三项的读法，全部用临时目录里的合成配置文件。
final class ProviderInfoTests: XCTestCase {
    private let secret = "sk-SECRET-1234567890"

    private func read(_ client: ClientKind, _ text: String?) throws -> ProviderInfo {
        let files = try Fixture(), home = try files.directory("home")
        if let text { try Data(text.utf8).write(to: home.appendingPathComponent(client == .claude ? "settings.json" : "config.toml")) }
        return ProviderInfo.read(client: client, home: home)
    }
    private func codex(_ text: String?) throws -> ProviderInfo { try read(.codex, text) }
    private func claude(_ text: String?) throws -> ProviderInfo { try read(.claude, text) }
    private let openAI = ProviderInfo(service: .official, address: .official, key: .notNeeded)
    private let anthropic = ProviderInfo(service: .official, address: .official, key: .notNeeded)

    func testMissingFilesMeanTheDefaults() throws {
        XCTAssertEqual(try codex(nil), openAI)
        XCTAssertEqual(try claude(nil), anthropic)
        XCTAssertEqual(try codex(""), openAI)
        XCTAssertEqual(try claude("{}"), anthropic)
        XCTAssertEqual(ProviderInfo.read(client: .codex, home: URL(fileURLWithPath: "/private/tmp/no-such-\(UUID().uuidString)")), openAI)
    }

    func testCodexCustomProvider() throws {
        let text = """
        # 注释里的 model_provider = "no"
        model = "m"
        model_provider = 'proxy' # 行末注释

        [model_providers.proxy]
        name = "My Proxy"
        "base_url" = "https://user:\(secret)@proxy.example.com:8443/v1?key=\(secret)#\(secret)"
        env_key = "PROXY_API_KEY"
        wire_api = "responses"
        experimental_bearer_token = "\(secret)"
        http_headers = { Authorization = "Bearer \(secret)" }
        """
        let info = try codex(text)
        XCTAssertEqual(info, ProviderInfo(service: .custom("My Proxy"), address: .url("https://proxy.example.com:8443/v1"), key: .variable("PROXY_API_KEY")))
        XCTAssertFalse(String(describing: info).contains("SECRET"))
        XCTAssertEqual(try codex("\u{FEFF}" + text.replacingOccurrences(of: "\n", with: "\r\n")), info)
        // 没写名称、地址和变量名。
        XCTAssertEqual(try codex("model_provider = \"bare\"\n[model_providers.bare]\n"),
                       ProviderInfo(service: .custom("bare"), address: .notSet, key: .notSet))
    }

    func testCodexProfileOverridesTheTopLevelProvider() throws {
        let tables = """
        [profiles."work.v2"]
        model_provider = "b"
        [profiles.plain]
        model = "m"
        [model_providers.a]
        name = "A"
        [model_providers."b"]
        name = "B"
        """
        XCTAssertEqual(try codex("model_provider = \"a\"\nprofile = \"work.v2\"\n" + tables).service, .custom("B"))
        XCTAssertEqual(try codex("model_provider = \"a\"\nprofile = \"plain\"\n" + tables).service, .custom("A"))
        XCTAssertEqual(try codex("model_provider = \"a\"\n" + tables).service, .custom("A"))
    }

    func testCodexBuiltInAndRewrittenOfficialAddress() throws {
        XCTAssertEqual(try codex("openai_base_url = \"https://gateway.example.com/v1?token=\(secret)\"\n"),
                       ProviderInfo(service: .official, address: .url("https://gateway.example.com/v1"), key: .notSet))
        // 内置的 openai 不能用同名的表改写。
        XCTAssertEqual(try codex("[model_providers.openai]\nbase_url = \"https://elsewhere.example.com\"\n"), openAI)
    }

    func testCodexDottedKeysAndInlineTables() throws {
        let expected = ProviderInfo(service: .custom("X"), address: .url("https://x.example.com"), key: .variable("X_KEY"))
        XCTAssertEqual(try codex("""
        model_provider = "x"
        model_providers.x.name = "X"
        model_providers . "x" . base_url = "https://x.example.com"
        model_providers.x.env_key = "X_KEY"
        model_providers.x.wire_api = "chat"
        """), expected)
        XCTAssertEqual(try codex("""
        model_provider = "x"
        model_providers = { x = { name = "X", base_url = "https://x.example.com", env_key = "X_KEY", wire_api = "chat" } }
        """), expected)
        XCTAssertEqual(try codex("""
        model_provider = "x"
        [model_providers]
        x = { name = "X", base_url = 'https://x.example.com', env_key = "X_KEY", wire_api = "chat" }
        """), expected)
    }

    func testCodexSkipsMultilineStringsArraysAndArrayTables() throws {
        XCTAssertEqual(try codex("""
        instructions = \"\"\"
        model_provider = "fake"
        [model_providers.fake]
        \"\"\"
        other = '''
        openai_base_url = "https://fake.example.com"
        '''
        notify = [
          "a", # ]
          ["model_provider = 'x'", { model_provider = "y" }],
        ]
        number = 1_000
        when = 1979-05-27 07:32:00
        enabled = true

        [[skills.config]]
        model_provider = "z"
        """), openAI)
    }

    func testCodexKeyThatLooksLikeASecretIsNeverShown() throws {
        let info = try codex("model_provider = \"x\"\n[model_providers.x]\nenv_key = \"\(secret)\"\n")
        XCTAssertEqual(info.key, .unreadable)
        XCTAssertFalse(String(describing: info).contains("SECRET"))
    }

    func testAddressWithoutAHostIsNotShown() throws {
        // 没写协议时会把用户名当成协议，密码留在路径里。
        for address in ["user:\(secret)@host/v1", "\(secret)", "http://", "not a url"] {
            XCTAssertEqual(ProviderInfo.sanitized(address), .unreadable, address)
        }
        XCTAssertEqual(ProviderInfo.sanitized(" http://localhost:11434/v1 "), .url("http://localhost:11434/v1"))
    }

    func testBrokenCodexFilesAreUnreadable() throws {
        for text in ["model_provider = ", "model_provider = openai", "[model_providers.x\nname = \"X\"", "model_provider = \"a", "a = 1 b = 2",
                     "model_provider = \"a\"\nmodel_provider = \"b\"", "x = [1, 2", "x = { a = 1", "s = \"\"\"\nnever closed", "model_provider = 3",
                     "profile = \"p\"\nprofiles = 1", "model_provider = \"x\"\nmodel_providers = 1", "model_provider = \"x\"\n[model_providers.x]\nbase_url = [\"a\"]",
                     "x = " + String(repeating: "[", count: 5000)] {
            XCTAssertEqual(try codex(text), .unreadable, String(text.prefix(60)))
        }
    }

    func testHugeOrSpecialFilesAreUnreadable() throws {
        XCTAssertEqual(try codex(String(repeating: "# filler\n", count: 120_000)), .unreadable)
        XCTAssertEqual(try claude("{\"a\":\"" + String(repeating: "x", count: 1 << 20) + "\"}"), .unreadable)
        let files = try Fixture(), home = try files.directory("home")
        _ = try files.directory("home/settings.json")
        XCTAssertEqual(ProviderInfo.read(client: .claude, home: home), .unreadable)
        XCTAssertEqual(mkfifo(home.appendingPathComponent("config.toml").path, 0o600), 0)
        XCTAssertEqual(ProviderInfo.read(client: .codex, home: home), .unreadable)
        // 链接到普通文件的照常读。
        let linked = try files.directory("linked"), target = files.root.appendingPathComponent("dotfile.toml")
        try Data("openai_base_url = \"https://linked.example.com\"".utf8).write(to: target)
        try files.fm.createSymbolicLink(at: linked.appendingPathComponent("config.toml"), withDestinationURL: target)
        XCTAssertEqual(ProviderInfo.read(client: .codex, home: linked).address, .url("https://linked.example.com"))
    }

    func testReadingNeverChangesTheFolderOrOpensCredentials() throws {
        let files = try Fixture(), home = try files.directory("home")
        try Data("model_provider = \"openai\"".utf8).write(to: home.appendingPathComponent("config.toml"))
        try Data("{}".utf8).write(to: home.appendingPathComponent("settings.json"))
        for name in ["auth.json", ".credentials.json"] {
            let file = home.appendingPathComponent(name)
            try Data(secret.utf8).write(to: file)
        }
        let before = try tree(home)
        XCTAssertEqual(ProviderInfo.read(client: .codex, home: home), openAI)
        XCTAssertEqual(ProviderInfo.read(client: .claude, home: home), anthropic)
        XCTAssertEqual(try tree(home), before)
    }

    func testClaudeProviders() throws {
        XCTAssertEqual(try claude(#"{"env":{"ANTHROPIC_BASE_URL":"https://me:\#(secret)@relay.example.com/api?k=\#(secret)","ANTHROPIC_AUTH_TOKEN":"\#(secret)","ANTHROPIC_API_KEY":"\#(secret)"}}"#),
                       ProviderInfo(service: .custom(nil), address: .url("https://relay.example.com/api"), key: .variable("ANTHROPIC_AUTH_TOKEN")))
        XCTAssertEqual(try claude(#"{"env":{"ANTHROPIC_API_KEY":"\#(secret)","ANTHROPIC_AUTH_TOKEN":""}}"#),
                       ProviderInfo(service: .official, address: .official, key: .variable("ANTHROPIC_API_KEY")))
        XCTAssertEqual(try claude(#"{"apiKeyHelper":"/bin/echo \#(secret)"}"#),
                       ProviderInfo(service: .official, address: .official, key: .variable("apiKeyHelper")))
        XCTAssertEqual(try claude(#"{"env":{"ANTHROPIC_BASE_URL":"https://relay.example.com"}}"#),
                       ProviderInfo(service: .custom(nil), address: .url("https://relay.example.com"), key: .notSet))
        XCTAssertEqual(try claude(#"{"env":{"CLAUDE_CODE_USE_BEDROCK":"1","ANTHROPIC_BASE_URL":"https://ignored.example.com"}}"#),
                       ProviderInfo(service: .bedrock, address: .official, key: .notSet))
        XCTAssertEqual(try claude(#"{"env":{"CLAUDE_CODE_USE_VERTEX":true,"ANTHROPIC_VERTEX_BASE_URL":"https://vertex.example.com"}}"#),
                       ProviderInfo(service: .vertex, address: .url("https://vertex.example.com"), key: .notSet))
        XCTAssertEqual(try claude(#"{"env":{"CLAUDE_CODE_USE_BEDROCK":"0","CLAUDE_CODE_USE_VERTEX":"false","ANTHROPIC_BASE_URL":""}}"#), anthropic)
    }

    func testSecretsNeverAppearInClaudeResults() throws {
        let info = try claude(#"{"apiKeyHelper":"echo \#(secret)","env":{"ANTHROPIC_AUTH_TOKEN":"\#(secret)","ANTHROPIC_BASE_URL":"https://\#(secret)@relay.example.com"}}"#)
        XCTAssertFalse(String(describing: info).contains("SECRET"))
    }

    func testBrokenClaudeFilesAreUnreadable() throws {
        for text in ["{", "[]", "", #"{"env":"x"}"#, "// 注释\n{}"] {
            XCTAssertEqual(try claude(text), .unreadable, text)
        }
    }
}
