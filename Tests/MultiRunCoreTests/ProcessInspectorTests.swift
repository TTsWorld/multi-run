import AppKit
import Combine
import Darwin
import ImageIO
import XCTest
@testable import MultiRunCore

@MainActor
final class ProcessInspectorTests: XCTestCase {
    func testSnapshotOfOwnProcessUsesKernelStartTime() throws {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        XCTAssertEqual(sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0), 0)
        let time = info.kp_proc.p_starttime
        let expected = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
        XCTAssertEqual(ProcessInspector.identity(pid: getpid())?.startedAt, expected)
        let snapshot = SystemInstanceWorkspace.snapshot(.current)
        if snapshot.identity.pid == getpid() { XCTAssertEqual(snapshot.identity.startedAt, expected) }
    }

    func testProcessInspectorReadsOwnArgumentsAndRejectsTruncatedBuffers() throws {
        XCTAssertEqual(ProcessInspector.arguments(pid: getpid()), CommandLine.arguments)
        var bytes = withUnsafeBytes(of: Int32(3)) { Data($0) }
        bytes.append(Data("/bin/fake\0\0/bin/fake\0\0--last\0ENV_SECRET=not-an-argument\0".utf8))
        XCTAssertEqual(ProcessInspector.parseArguments(bytes), ["/bin/fake", "", "--last"])
        var complete = withUnsafeBytes(of: Int32(2)) { Data($0) }
        complete.append(Data("/bin/fake\0\0/bin/fake\0--user-data-dir=/x\0".utf8))
        for length in 0..<complete.count { XCTAssertNil(ProcessInspector.parseArguments(complete.prefix(length)), "截断长度 \(length)") }
        XCTAssertEqual(ProcessInspector.parseArguments(complete), ["/bin/fake", "--user-data-dir=/x"])
        var invalidUTF8 = withUnsafeBytes(of: Int32(1)) { Data($0) }
        invalidUTF8.append(contentsOf: [47, 120, 0, 47, 255, 0])
        XCTAssertNil(ProcessInspector.parseArguments(invalidUTF8))
        XCTAssertNil(ProcessInspector.arguments(pid: -1))
    }
}
