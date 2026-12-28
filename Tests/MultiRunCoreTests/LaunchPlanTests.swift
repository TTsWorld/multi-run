import Darwin
import XCTest
@testable import MultiRunCore

final class LaunchPlanTests: XCTestCase {
    func testTwoClientsTimesThreeOriginsLaunchArgumentsAndEnvironment() throws {
        let f = try Fixture(), store = f.store
        let app = f.root.appendingPathComponent("Client.app")
        for client in ClientKind.allCases {
            let managed = try store.create(client: client, name: "自建")
            let external = try f.directory("external-\(client.rawValue)")
            let home = try f.directory("home-\(client.rawValue)")
            let imported = try store.importProfile(client: client, name: "导入", data: external, home: home)
            for p in [Profile.system(client), managed, imported] {
                let paths = store.directories(for: p)
                let plan = try LaunchPlan(profile: p, applicationURL: app, directories: paths)
                XCTAssertEqual(plan.applicationURL, app)
                if p.origin == .system {
                    XCTAssertEqual(plan.arguments, []); XCTAssertEqual(plan.environment, [:])
                } else {
                    XCTAssertEqual(plan.arguments, ["--user-data-dir=\(paths.data!.path)"])
                    XCTAssertEqual(plan.environment, client == .claude ? ["CLAUDE_CONFIG_DIR": paths.home!.path]
                                   : ["CODEX_HOME": paths.home!.path, "CODEX_SQLITE_HOME": paths.home!.path, "CODEX_ELECTRON_USER_DATA_PATH": paths.data!.path])
                }
            }
        }
    }

    func testImportedNilHomeDoesNotPassDefaultHomeAndTerminalIsUnavailable() throws {
        let f = try Fixture(), store = f.store
        for client in ClientKind.allCases {
            let data = try f.directory("external-\(client.rawValue)")
            if client == .codex {
                XCTAssertThrowsError(try store.importProfile(client: client, name: "导入", data: data))
                continue
            }
            let p = try store.importProfile(client: client, name: "导入", data: data)
            let directories = store.directories(for: p)
            let plan = try LaunchPlan(profile: p, applicationURL: f.root, directories: directories)
            XCTAssertNil(plan.environment[ClientSpec(client).homeVariable])
            XCTAssertThrowsError(try TerminalSession.script(profile: p, directories: directories))
        }
    }


}
