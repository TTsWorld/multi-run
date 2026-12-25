import XCTest
@testable import MultiRunCore

@MainActor
final class LogTests: XCTestCase {
    func testLogRotationRedactionAndPermissions() throws {
        let f = try Fixture(), file = f.root.appendingPathComponent("log")
        defer { Log.configure(file: nil) }
        Log.configure(file: nil); Log.write("不写入")
        XCTAssertFalse(f.fm.fileExists(atPath: file.path))
        try Data(repeating: 65, count: 1_048_576).write(to: file)
        Log.configure(file: file); Log.write("新的日志")
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("1")).count, 1_048_576)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("新的日志"))
        XCTAssertEqual(try f.fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(Log.redact(URL(string: "claude://user:password@callback/first/credential?code=secret#token")!), "claude://callback/first")
    }
}
