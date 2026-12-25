import XCTest
@testable import MultiRunCore

@MainActor
final class OptionalSystemTests: XCTestCase {
    func testRecorderIsJSONLinesAndPrivateAndLogRedacts() throws {
        let f = try Fixture(), recorder = SystemCallRecorder(file: f.root.appendingPathComponent("system-calls.jsonl"))
        recorder.record("example", ["quoted\"", "line\n", "中文"])
        XCTAssertEqual(try recordedEffects(f.root), [RecordedEffect(name: "example", arguments: ["quoted\"", "line\n", "中文"])])
        let mode = try f.fm.attributesOfItem(atPath: f.root.appendingPathComponent("system-calls.jsonl").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertEqual(Log.redact(URL(string: "claude://user:secret@host/login/callback?token=secret#secret")!), "claude://host/login")
        let logs = try f.directory("Logs")
        try f.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: logs.path)
        let file = logs.appendingPathComponent("app.log")
        Log.configure(file: file); defer { Log.configure(file: nil) }
        Log.write(String(repeating: "a", count: 1_048_577)); Log.write("新的记录")
        XCTAssertTrue(f.fm.fileExists(atPath: file.appendingPathExtension("1").path))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("新的记录"))
        XCTAssertEqual((try f.fm.attributesOfItem(atPath: logs.path)[.posixPermissions] as? NSNumber)?.intValue, 0o755)
    }
    func testFactoriesChooseRecordersAndEmptyHomeIsUnset() async throws {
        let f = try Fixture()
        let updater = UpdateServices(paths: f.paths, options: DevelopmentOptions(environment: ["MULTIRUN_HOME": f.root.path], publicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", applicationURL: f.root.appendingPathComponent("absent.app"))).updater(preferences: UpdatePreferences())
        _ = await updater.check(manual: true)
        XCTAssertTrue(try recordedEffects(f.root).contains { $0.name == "update.download" })
        let empty = UpdateServices(paths: MultiRunPaths(support: f.root.appendingPathComponent("ordinary"), profiles: f.paths.profiles, userHome: f.paths.userHome), options: DevelopmentOptions(environment: ["MULTIRUN_HOME": ""], publicKey: "", applicationURL: f.root.appendingPathComponent("absent.app"))).updater(preferences: UpdatePreferences())
        XCTAssertEqual(empty.support.path, f.root.appendingPathComponent("ordinary").path)
    }
}
