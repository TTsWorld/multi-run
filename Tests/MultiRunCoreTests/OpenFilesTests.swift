import XCTest
@testable import MultiRunCore

final class OpenFilesTests: XCTestCase {
    func testOccupancyMessageNamesProcessesAndExplainsLingeringClientBackgroundTasks() throws {
        let f = try Fixture(), root = try f.directory("data")
        let snapshots: [Int32: OpenFilesSnapshot] = [
            77: .init(uid: 123, name: "git", paths: [root.path]),
            78: .init(uid: 123, name: "browser_crashpad_handler", paths: [root.path])
        ]
        let inspector = OpenFiles(uid: 123, pids: { [77, 78] }, snapshot: { snapshots[$0] })
        XCTAssertThrowsError(try inspector.requireUnused(root)) { error in
            XCTAssertEqual(error.localizedDescription, "目录正在被 git（77）、browser_crashpad_handler（78）使用。请关闭相关程序和终端后重试；如果刚退出客户端，它的后台任务可能还没结束，请稍等片刻再试。")
        }
    }
    func testCurrentUserFilesWorkingDirectoryBoundaryAliasesAndExitingProcess() throws {
        let f = try Fixture(), root = try f.directory("account"), link = f.root.appendingPathComponent("alias")
        try f.fm.createSymbolicLink(atPath: link.path, withDestinationPath: root.path)
        let snapshots: [Int32: OpenFilesSnapshot] = [
            1: .init(uid: 123, name: "打开文件", paths: [root.path + "/deep/file"]),
            2: .init(uid: 123, name: "当前目录", paths: [root.path]),
            3: .init(uid: 123, name: "其他账号", paths: [root.path + "-other/file"]),
            4: .init(uid: 456, name: "其他用户", paths: [root.path + "/file"]),
            6: .init(uid: 123, name: "链接", paths: [link.path + "/file"])
        ]
        let scanner = OpenFiles(uid: 123, pids: { [1, 2, 2, 3, 4, 5, 6, 0] }, snapshot: { snapshots[$0] })
        XCTAssertEqual(try scanner.processes(using: root), [.init(pid: 1, name: "打开文件"), .init(pid: 2, name: "当前目录"), .init(pid: 6, name: "链接")])
    }
    func testFailedEnumerationIsNotReportedAsUnusedDirectory() {
        let scanner = OpenFiles(pids: { throw MultiRunError("检查失败") }, snapshot: { _ in nil })
        XCTAssertThrowsError(try scanner.processes(using: URL(fileURLWithPath: "/synthetic")))
    }
}


extension OpenFilesTests {
    func testOwnProcessAndMainOrCLIInTheSameAppAreExcludedButClientCopiesRemain() throws {
        let f = try Fixture(), root = try f.directory("data"), app = try f.app("MultiRun"), client = try f.app("ClientCopy")
        let own = app.appendingPathComponent("Contents/MacOS/fake"), cli = app.appendingPathComponent("Contents/Helpers/multirun")
        let copy = client.appendingPathComponent("Contents/MacOS/fake"), outside = f.root.appendingPathComponent("MultiRun-old.app/Contents/MacOS/MultiRun")
        for (current, peer) in [(own, cli), (cli, own)] {
            let snapshots: [Int32: OpenFilesSnapshot] = [
                getpid(): .init(uid: 123, name: "自己", paths: [root.path], executable: current),
                101: .init(uid: 123, name: "同包", paths: [root.path], executable: peer),
                102: .init(uid: 123, name: "客户端副本", paths: [root.path], executable: copy),
                103: .init(uid: 123, name: "另一个 App", paths: [root.path], executable: outside),
                104: .init(uid: 123, name: "未知程序", paths: [root.path])
            ]
            let scanner = OpenFiles(uid: 123, pids: { Array(snapshots.keys) }, snapshot: { snapshots[$0] })
            XCTAssertEqual(try scanner.processes(using: root).map(\.pid), [102, 103, 104])
        }
    }
    func testCommandsOutsideAnAppAreNotGroupedTogetherAndOwnPIDIsAlwaysExcluded() throws {
        let f = try Fixture(), root = try f.directory("data")
        let snapshots: [Int32: OpenFilesSnapshot] = [
            getpid(): .init(uid: 123, name: "自己", paths: [root.path], executable: f.root.appendingPathComponent("bin/multirun")),
            101: .init(uid: 123, name: "其他命令", paths: [root.path], executable: f.root.appendingPathComponent("bin/editor"))
        ]
        let scanner = OpenFiles(uid: 123, pids: { Array(snapshots.keys) }, snapshot: { snapshots[$0] })
        XCTAssertEqual(try scanner.processes(using: root).map(\.pid), [101])
    }
}
