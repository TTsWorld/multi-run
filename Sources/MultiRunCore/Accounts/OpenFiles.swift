import Foundation
import Darwin

public struct OpenFileProcess: Equatable, Sendable {
    public let pid: Int32
    public let name: String
    public init(pid: Int32, name: String) { self.pid = pid; self.name = name }
}

public struct OpenFilesSnapshot {
    public let uid: uid_t
    public let name: String
    public let paths: [String]
    public let executable: URL?
    public init(uid: uid_t, name: String, paths: [String], executable: URL? = nil) { self.uid = uid; self.name = name; self.paths = paths; self.executable = executable }
}

public protocol OpenFilesInspecting {
    func processes(using directory: URL) throws -> [OpenFileProcess]
}

public struct OpenFiles: OpenFilesInspecting {
    private let pids: () throws -> [Int32]
    private let snapshot: (Int32) -> OpenFilesSnapshot?
    private let uid: uid_t

    public init(uid: uid_t = getuid(), pids: @escaping () throws -> [Int32] = OpenFiles.currentPIDs,
                snapshot: @escaping (Int32) -> OpenFilesSnapshot? = OpenFiles.currentSnapshot) {
        self.uid = uid; self.pids = pids; self.snapshot = snapshot
    }

    public func processes(using directory: URL) throws -> [OpenFileProcess] {
        let ownExecutable = snapshot(getpid())?.executable ?? Bundle.main.executableURL
        let ownApp = ownExecutable.flatMap { ApplicationBundle.containing(URL(fileURLWithPath: FileSafety.realPath($0))) }
        let root = FileSafety.realPath(directory)
        let prefix = root == "/" ? "/" : root + "/"
        return try Set(pids()).sorted().compactMap { pid in
            guard pid > 0, pid != getpid(), let value = snapshot(pid), value.uid == uid else { return nil }
            if let ownApp, let executable = value.executable,
               let app = ApplicationBundle.containing(URL(fileURLWithPath: FileSafety.realPath(executable))), FileSafety.samePath(ownApp, app) { return nil }
            guard value.paths.contains(where: { path in
                      let resolved = FileSafety.realPath(URL(fileURLWithPath: path))
                      return resolved == root || resolved.hasPrefix(prefix)
                  }) else { return nil }
            return OpenFileProcess(pid: pid, name: value.name)
        }
    }

    public static func currentPIDs() throws -> [Int32] {
        var capacity = Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0))
        guard capacity > 0 else { throw MultiRunError(L("无法检查正在使用目录的进程，请稍后重试。", "Can’t check which processes are using the folder. Try again in a moment.")) }
        while true {
            var pids = [Int32](repeating: 0, count: capacity / MemoryLayout<Int32>.stride + 64)
            let bytes = pids.count * MemoryLayout<Int32>.stride
            let count = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(bytes))
            guard count > 0 else { throw MultiRunError(L("无法检查正在使用目录的进程，请稍后重试。", "Can’t check which processes are using the folder. Try again in a moment.")) }
            if count < bytes { return Array(pids.prefix(Int(count) / MemoryLayout<Int32>.stride)) }
            capacity = bytes * 2
        }
    }

    public static func currentSnapshot(_ pid: Int32) -> OpenFilesSnapshot? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) == MemoryLayout.size(ofValue: info),
              info.pbi_uid == getuid() else { return nil }
        var name = [CChar](repeating: 0, count: 1024)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
        func path<T>(_ tuple: inout T) -> String {
            withUnsafePointer(to: &tuple) { $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) } }
        }
        var paths: [String] = []
        var executable = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let program = proc_pidpath(pid, &executable, UInt32(executable.count)) > 0 ? String(cString: executable) : nil
        if let program { paths.append(program) }
        var cwd = proc_vnodepathinfo()
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &cwd, Int32(MemoryLayout.size(ofValue: cwd))) == MemoryLayout.size(ofValue: cwd) {
            let value = path(&cwd.pvi_cdir.vip_path)
            if !value.isEmpty { paths.append(value) }
        }
        var capacity = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
        while capacity > 0 {
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity / MemoryLayout<proc_fdinfo>.stride + 32)
            let bytes = fds.count * MemoryLayout<proc_fdinfo>.stride
            let count = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(bytes))
            if count >= bytes { capacity = bytes * 2; continue }
            for fd in fds.prefix(max(0, Int(count)) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
                var node = vnode_fdinfowithpath()
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &node, Int32(MemoryLayout.size(ofValue: node))) == MemoryLayout.size(ofValue: node) else { continue }
                let value = path(&node.pvip.vip_path)
                if !value.isEmpty { paths.append(value) }
            }
            break
        }
        // 进程可在任何一次 libproc 调用间退出，最后再核实身份，避免拼出两代进程。
        var end = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &end, Int32(MemoryLayout.size(ofValue: end))) == MemoryLayout.size(ofValue: end),
              end.pbi_start_tvsec == info.pbi_start_tvsec, end.pbi_start_tvusec == info.pbi_start_tvusec,
              end.pbi_uid == info.pbi_uid else { return nil }
        return OpenFilesSnapshot(uid: info.pbi_uid, name: String(cString: name), paths: paths, executable: program.map { URL(fileURLWithPath: $0) })
    }
}
