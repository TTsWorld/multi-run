import XCTest
@testable import MultiRunCore

final class ProfileSelectorTests: XCTestCase {
    func testSelectorQualifiedUniqueNameIDPrefixAndDefaults() throws {
        let a = Profile(id: UUID(uuidString: "12345678-1111-1111-1111-111111111111")!, client: .claude, origin: .imported, name: "工作", importedData: "/tmp/a")
        let b = Profile(id: UUID(uuidString: "98765432-1111-1111-1111-111111111111")!, client: .codex, origin: .imported, name: "工作", importedData: "/tmp/b")
        let c = Profile(client: .codex, origin: .imported, name: "个人", importedData: "/tmp/c")
        let profiles = [Profile.system(.claude), .system(.codex), a, b, c]
        XCTAssertEqual(try ProfileSelector.match("claude/工作", in: profiles), a)
        XCTAssertEqual(try ProfileSelector.match("codex/工作", in: profiles), b)
        XCTAssertEqual(try ProfileSelector.match("个人", in: profiles), c)
        XCTAssertEqual(try ProfileSelector.match("12345678-", in: profiles), a)
        XCTAssertEqual(try ProfileSelector.match(a.id.uuidString, in: profiles), a)
        XCTAssertEqual(try ProfileSelector.match("claude/default", in: profiles), .system(.claude))
        XCTAssertEqual(try ProfileSelector.match("codex/default", in: profiles), .system(.codex))
        XCTAssertThrowsError(try ProfileSelector.match("工作", in: profiles)) { error in
            XCTAssertTrue(error.localizedDescription.contains("claude/工作")); XCTAssertTrue(error.localizedDescription.contains("codex/工作"))
        }
        XCTAssertThrowsError(try ProfileSelector.match("默认", in: profiles))
        XCTAssertThrowsError(try ProfileSelector.match("0000", in: profiles))
        XCTAssertThrowsError(try ProfileSelector.match("", in: profiles))
        XCTAssertThrowsError(try ProfileSelector.match("不在列表", in: profiles))
        let namedLikeID = Profile(client: .codex, origin: .imported, name: "12345678", importedData: "/tmp/d")
        XCTAssertEqual(try ProfileSelector.match("12345678", in: profiles + [namedLikeID]), namedLikeID)
    }
}

extension ProfileSelectorTests {
    func testNumbersFollowTheListedOrderAfterExactNamesAndBeforePrefixes() throws {
        let claude = Profile(id: UUID(uuidString: "33333333-1111-1111-1111-111111111111")!, client: .claude, origin: .managed, name: "3 个项目")
        let numberedName = Profile(client: .claude, origin: .managed, name: "2")
        let codex = Profile(client: .codex, origin: .managed, name: "42 个项目")
        let profiles = Profile.panelOrder([codex, claude, numberedName], groups: [])
        XCTAssertEqual(try ProfileSelector.match("1", in: profiles), claude)
        XCTAssertEqual(try ProfileSelector.match("2", in: profiles), numberedName)
        XCTAssertEqual(try ProfileSelector.match("3", in: profiles), codex)
        XCTAssertEqual(try ProfileSelector.match("42", in: profiles), codex)
        let exactNumber = Profile(client: .codex, origin: .managed, name: "1")
        XCTAssertEqual(try ProfileSelector.match("1", in: profiles + [exactNumber]), exactNumber)
    }
    func testNamePrefixesBeatIDPrefixesAndAmbiguityStaysWithinTheWinningLevel() throws {
        let first = Profile(id: UUID(uuidString: "DDDDDDDD-1111-1111-1111-111111111111")!, client: .claude, origin: .managed, name: "Cafe 工作")
        let idMatch = Profile(id: UUID(uuidString: "CAFEAAAA-1111-1111-1111-111111111111")!, client: .codex, origin: .managed, name: "其他")
        XCTAssertEqual(try ProfileSelector.match("cAfE", in: [idMatch, first]), first)
        let second = Profile(client: .codex, origin: .managed, name: "Cafe 个人")
        XCTAssertThrowsError(try ProfileSelector.match("cafe", in: [idMatch, first, second])) { error in
            XCTAssertTrue(error.localizedDescription.contains(first.qualifiedName))
            XCTAssertTrue(error.localizedDescription.contains(second.qualifiedName))
            XCTAssertFalse(error.localizedDescription.contains(idMatch.qualifiedName))
        }
        XCTAssertEqual(try ProfileSelector.match("CAFEAAA", in: [idMatch, first, second]), idMatch)
    }
    func testEachMatchingLevelWinsBeforeNameOrIDConflicts() throws {
        let named = Profile(id: UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!, client: .claude, origin: .imported, name: "C", importedData: "/synthetic/named")
        let prefixed = Profile(id: UUID(uuidString: "CCCCCCCC-1111-1111-1111-111111111111")!, client: .codex, origin: .imported, name: "其他", importedData: "/synthetic/id")
        let fullAsName = Profile(id: UUID(uuidString: "BBBBBBBB-1111-1111-1111-111111111111")!, client: .codex, origin: .imported, name: "claude/C", importedData: "/synthetic/full")
        XCTAssertEqual(try ProfileSelector.match("C", in: [prefixed, named, fullAsName]), named)
        XCTAssertEqual(try ProfileSelector.match("claude/C", in: [prefixed, named, fullAsName]), named)
        let sameName = Profile(client: .codex, origin: .imported, name: "c", importedData: "/synthetic/same")
        XCTAssertThrowsError(try ProfileSelector.match("C", in: [prefixed, named, sameName]))
        XCTAssertEqual(try ProfileSelector.match("CCCC", in: [prefixed, named]), prefixed)
    }
}

extension ProfileSelectorTests {
    func testOutOfRangeNumbersNeverMatchIDPrefixes() {
        let nine = Profile(id: UUID(uuidString: "90000000-1111-1111-1111-111111111111")!, client: .codex, origin: .managed, name: "工作")
        let profiles = [Profile.system(.claude), .system(.codex), nine]
        for exact in [false, true] {
            XCTAssertThrowsError(try ProfileSelector.match("9", in: profiles, exact: exact)) { error in
                XCTAssertEqual(error.localizedDescription, "没有序号 9，现在的序号是 1 到 3。")
            }
        }
    }
}
