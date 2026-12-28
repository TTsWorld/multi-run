import XCTest
@testable import MultiRunCore

@MainActor
final class SystemCallRecorderTests: XCTestCase {
    func testRecorderAppendsCompleteJSONRowsAcrossConcurrentWriters() throws {
        let f = try Fixture(), file = f.paths.systemCalls
        DispatchQueue.concurrentPerform(iterations: 40) { i in SystemCallRecorder(file: file).record("测试", [String(i), "带引号\"和换行\n"]) }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 40)
        var numbers: Set<String> = []
        for line in lines {
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            XCTAssertEqual(Set(row.keys), ["time", "name", "arguments"])
            numbers.insert(try XCTUnwrap((row["arguments"] as? [String])?.first))
        }
        XCTAssertEqual(numbers.count, 40)
        XCTAssertEqual(try f.fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }
}
