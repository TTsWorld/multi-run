import Foundation

func directoryInUseError(_ users: [OpenFileProcess] = []) -> MultiRunError {
    let names = users.isEmpty ? L("其他程序", "another app") : users.map { L("\($0.name)（\($0.pid)）", "\($0.name) (\($0.pid))") }.joined(separator: L("、", ", "))
    return MultiRunError(L("目录正在被 \(names)使用。请关闭相关程序和终端后重试；如果刚退出客户端，它的后台任务可能还没结束，请稍等片刻再试。", "The folder is in use by \(names). Close related apps and Terminal windows, then try again. If you just quit the client, its background tasks may still be running, so wait a moment first."))
}

public extension OpenFilesInspecting {
    func requireUnused(_ directory: URL) throws {
        let users = try processes(using: directory)
        guard users.isEmpty else {
            throw directoryInUseError(users)
        }
    }
}
