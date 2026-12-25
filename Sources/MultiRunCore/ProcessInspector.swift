// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation
import Darwin

public enum ProcessInspector {
    public static func identity(pid: pid_t) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.stride, info.kp_proc.p_pid == pid else { return nil }
        let time = info.kp_proc.p_starttime
        return ProcessIdentity(pid: pid, startedAt: Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000))
    }

    public static func arguments(pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &bytes, &size, nil, 0) == 0 else { return nil }
        return parseArguments(Data(bytes.prefix(size)))
    }

    public static func parseArguments(_ data: Data) -> [String]? {
        let bytes = [UInt8](data)
        guard bytes.count > 4 else { return nil }
        let argc = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 0, argc <= bytes.count, argc < 100_000 else { return nil }
        var cursor = MemoryLayout<Int32>.size
        func string() -> String? {
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
            guard cursor < bytes.count, let result = String(bytes: bytes[start..<cursor], encoding: .utf8) else { return nil }
            cursor += 1
            return result
        }
        guard string() != nil else { return nil }
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }
        var result: [String] = []
        for _ in 0..<argc {
            guard let argument = string() else { return nil }
            result.append(argument)
        }
        return result
    }
}
