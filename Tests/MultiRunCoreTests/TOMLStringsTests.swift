import XCTest
@testable import MultiRunCore

final class TOMLStringsTests: XCTestCase {
    func testReadsAllFourStringKindsAndEscapes() {
        let text = #"""
        a = "tab\t quote\" slash\\ \u4E2D\U0001F600"
        b = 'C:\raw\"'
        c = """
        first
        second "" quoted \
            joined""""
        d = '''
        raw \t '' kept''''
        e = ""
        f = """"""
        """#
        XCTAssertEqual(TOMLStrings.scan(text), ["tab\t quote\" slash\\ 中\u{1F600}", #"C:\raw\""#,
                                                "first\nsecond \"\" quoted joined\"", #"raw \t '' kept'"#, "", ""])
    }

    func testFindsStringsInAnyStructureAndIgnoresComments() {
        let text = """
        # "comment" 'comment'
        inline = { one = "1", deeper = { two = '2' } }  # "tail"
        nested = [ # ] "comment"
          ["3", [ '4 # not a comment' ]],
        ]
        [[array.tables]]
        five = "5"
        [projects."quoted key"]
        six = "6"
        """
        // 键也会被取出来：这里不区分键和值。
        XCTAssertEqual(TOMLStrings.scan(text.replacingOccurrences(of: "\n", with: "\r\n")),
                       ["1", "2", "3", "4 # not a comment", "5", "quoted key", "6"])
    }

    func testSkipsWhatItCannotReadAndKeepsGoing() {
        XCTAssertEqual(TOMLStrings.scan("a = \"open\nb = 'next'\nc = \"\"\"never closed\nd = 'last'"), ["next", "last"])
        XCTAssertEqual(TOMLStrings.scan(#"a = "\q \u12 \UFFFFFFFF""#), [#"\q \u12 \UFFFFFFFF"#])
        XCTAssertEqual(TOMLStrings.scan("[[[ = = 'found'\n\"trailing\\"), ["found"])
    }
}
