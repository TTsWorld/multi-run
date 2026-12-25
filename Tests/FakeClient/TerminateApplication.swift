import AppKit
import Darwin

@main
struct TerminateApplication {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, let pid = pid_t(arguments[1]), pid > 1 else { fail() }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let expected = URL(fileURLWithPath: arguments[2]).resolvingSymlinksInPath()
        // 只能退出同一个测试脚本直接启动的子进程，并再次核对可执行文件路径。
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.stride, info.kp_proc.p_pid == pid, info.kp_eproc.e_ppid == getppid(),
              let application = NSRunningApplication(processIdentifier: pid),
              application.executableURL?.resolvingSymlinksInPath() == expected,
              application.terminate() else { fail() }
    }

    private static func fail() -> Never {
        FileHandle.standardError.write(Data("无法确认测试子进程或客户端拒绝正常退出。\n".utf8))
        exit(1)
    }
}
