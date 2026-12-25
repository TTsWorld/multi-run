import XCTest
@testable import MultiRunApp
@testable import MultiRunCore

@MainActor
final class MultiRunLinkTests: XCTestCase {
    func testOpenLinksOnlyUseCompleteIDsEvenWhenNamesAndNumbersConflict() throws {
        let target = Profile(client: .codex, origin: .managed, name: "目标")
        let sameNameAsID = Profile(client: .claude, origin: .managed, name: target.id.uuidString)
        let numeric = Profile(client: .claude, origin: .managed, name: "1")
        let profiles = [sameNameAsID, numeric, target]
        for id in [target.id.uuidString, target.id.uuidString.lowercased()] {
            XCTAssertEqual(MultiRunLink.parse(URL(string: "multirun://open?profile=" + id)!, profiles: profiles), .open(target.id))
        }
        for text in ["1", "claude/default", target.name, String(target.id.uuidString.prefix(8))] {
            let url = URL(string: "multirun://open?profile=" + text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)!
            XCTAssertNil(MultiRunLink.parse(url, profiles: profiles))
        }
    }
    func testURLsOnlyAllowOpenAndShowAndNeverAcceptMutatingCommands() throws {
        let p = Profile.system(.claude)
        XCTAssertEqual(MultiRunLink.parse(URL(string: "multirun://open?profile=\(p.id)")!, profiles: [p]), .open(p.id))
        XCTAssertEqual(MultiRunLink.parse(URL(string: "multirun://show")!, profiles: []), .show)
        for value in ["multirun://quit?profile=\(p.id)", "multirun://login?profile=\(p.id)", "multirun://delete?profile=\(p.id)", "multirun://update",
                      "multirun://open?profile=\(UUID())", "multirun://open?profile=\(p.id)&profile=\(p.id)", "multirun://open?profile=\(p.id)&extra=1",
                      "multirun://show?anything=1", "multirun://show/extra", "multirun://user:secret@show", "multirun://show#secret", "claude://show"] {
            XCTAssertNil(MultiRunLink.parse(URL(string: value)!, profiles: [p]), value)
        }
        XCTAssertEqual(Set(ManagerCommand.allCases.map(\.rawValue)), ["login", "update", "show"])
    }
}
