import XCTest

// 界面文字两种语言都要有。中文里叫"分身"，英文里叫 Profile；"配置"、configuration 是内部叫法，account 只指登录的账号。
final class WordingTests: XCTestCase {
    // 中文以外只有语言自己的名字可以直接写；英文里只有别的应用的名字可以带汉字。
    private static let outside: Set<String> = ["简体中文"]
    private static let otherApplication = "Codex 多开助手"
    private static let realAccounts = ["default account", "usual account", "claude account", "codex account", "same account",
                                       "an account", "another account", "own account", "this account", "\\() account"]

    static func violations(in source: String) -> [String] {
        SourceStrings(source).literals.compactMap { literal in
            let text = literal.text
            var chinese: String { text.replacingOccurrences(of: "配置文件", with: "") }
            if literal.side == .english {
                var rest = text.lowercased().replacingOccurrences(of: "configuration file", with: "")
                for phrase in realAccounts { rest = rest.replacingOccurrences(of: phrase, with: "") }
                if containsChinese(text.replacingOccurrences(of: otherApplication, with: "")) { return "\(literal.line) 英文里有汉字：\(text)" }
                if rest.contains("configuration") || rest.contains("account") { return "\(literal.line) 英文叫法：\(text)" }
                // 英文用弯引号和省略号。
                if text.range(of: "[A-Za-z]'[A-Za-z]|\\\\\"|\\.\\.\\.", options: .regularExpression) != nil { return "\(literal.line) 英文标点：\(text)" }
            }
            guard containsChinese(text) else { return nil }
            if literal.side == .neither && !outside.contains(text) { return "\(literal.line) 没有放进 L：\(text)" }
            if literal.side == .chinese && ["配置", "新建账号", "删除账号"].contains(where: chinese.contains) { return "\(literal.line) 中文叫法：\(text)" }
            return nil
        }
    }
    // 汉字和全角标点。
    static func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3000...0x303F).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
    }

    func testScanTellsTheTwoSidesApart() {
        let scanned = SourceStrings(##"""
        // L("注释", "comment")
        let a = L("打开 \(count) 个（\(flag ? "是" : "否")）", "Open \(count), \(names.joined(separator: ", "))")
        let b = show("外面", L(x ? "甲" : "乙",
                             "B"), raw: #"原样 \n"#)
        let c = L("""
            多行
            """, """
            lines
            """, in: .chinese)
        """##)
        XCTAssertEqual(scanned.literals.filter { $0.side == .chinese }.map(\.text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                       ["是", "否", "打开 \\() 个（\\()）", "甲", "乙", "多行"])
        XCTAssertEqual(scanned.literals.filter { $0.side == .neither }.map(\.text), ["外面", "原样 \\n"])
        XCTAssertEqual(scanned.calls.map(\.line), [2, 3, 5])
        XCTAssertEqual(scanned.calls[1].english, "\"B\"")
    }

    func testScanCatchesMissingTranslationsAndForbiddenWords() {
        let found = Self.violations(in: """
        let a = "没有翻译"
        let b = L("请修正配置后重试", "Fix the configuration and try again")
        let c = L("新建账号", "New Account")
        let d = L("删除分身", "删除 Profile")
        let e = L("这个账号的配置文件", "The configuration file of your Claude account")
        let f = "简体中文" + L("来自 Codex 多开助手", "From Codex 多开助手")
        let g = L("打不开", "Couldn't open...")
        let h = "、"
        """)
        XCTAssertEqual(found.map { String($0.prefix { $0 != " " }) }, ["1", "2", "2", "3", "3", "4", "7", "8"], found.joined(separator: "\n"))
    }

    func testEverySourceStringHasBothLanguagesAndUsesTheUserFacingWords() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        var calls = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertEqual(Self.violations(in: text), [], file.lastPathComponent)
            calls += SourceStrings(text).calls.count
        }
        XCTAssertGreaterThan(calls, 400)
    }
}
