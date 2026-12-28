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

    static func argumentData(pid: pid_t) -> Data? {
        guard pid > 0 else { return nil }
        var maxSize: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var limit: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limit, 2, &maxSize, &size, nil, 0) == 0, maxSize > 0 else { return nil }
        var data = Data(count: Int(maxSize))
        size = data.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        let status = data.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard status == 0, size <= data.count else { return nil }
        return data.prefix(size)
    }

    public static func arguments(pid: pid_t) -> [String]? {
        argumentData(pid: pid).flatMap(parseArguments)
    }

    // 环境解析也必须先完整越过 argv。
    static func splitArguments(_ data: Data) -> (arguments: [String], environmentOffset: Int)? {
        let bytes = Array(data)
        let header = MemoryLayout<Int32>.size
        guard bytes.count > header else { return nil }
        let argc = data.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 0, argc < 100_000, argc < bytes.count,
              let executableEnd = bytes[header...].firstIndex(of: 0), executableEnd > header,
              String(bytes: bytes[header..<executableEnd], encoding: .utf8) != nil else { return nil }
        var index = executableEnd + 1
        while index < bytes.count && bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        for _ in 0..<argc {
            guard index < bytes.count, let end = bytes[index...].firstIndex(of: 0),
                  let argument = String(bytes: bytes[index..<end], encoding: .utf8) else { return nil }
            arguments.append(argument)
            index = end + 1
        }
        return (arguments, index)
    }

    public static func parseArguments(_ data: Data) -> [String]? {
        splitArguments(data)?.arguments
    }
}
