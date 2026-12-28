import Foundation
import Darwin

public protocol UpdateInstalling: Sendable {
    func extract(_ archive: URL, to directory: URL) async throws
    func verifyCode(at app: URL, team: String?) async throws
    func replace(_ app: URL, with staged: URL) throws
}

public struct SystemUpdateInstaller: UpdateInstalling {
    private let runner: any CommandRunning
    private let checkRequirement: @Sendable (URL, String) throws -> Void

    public init(runner: any CommandRunning,
                checkRequirement: @escaping @Sendable (URL, String) throws -> Void = { try CodeSignature.validate($0, requirement: $1) }) {
        self.runner = runner; self.checkRequirement = checkRequirement
    }
    public func extract(_ archive: URL, to directory: URL) async throws {
        let names = try await runner.run("/usr/bin/zipinfo", ["-1", archive.path])
        try names.requireSuccess(L("检查更新压缩包", "Checking the update archive"))
        let entries = names.output.split(whereSeparator: \.isNewline)
        guard !entries.isEmpty, entries.allSatisfy({ name in
            (name == "MultiRun.app" || name.hasPrefix("MultiRun.app/")) &&
                !name.contains("\\") && !name.split(separator: "/").contains("..")
        }) else {
            throw MultiRunError(L("更新压缩包包含不安全的路径，已停止解压。", "The update archive contains unsafe paths, so it wasn’t unpacked."))
        }
        let types = try await runner.run("/usr/bin/zipinfo", ["-l", archive.path])
        try types.requireSuccess(L("检查更新压缩包类型", "Checking the update archive’s file types"))
        guard !types.output.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("l") }) else {
            throw MultiRunError(L("更新压缩包包含符号链接，已停止解压。", "The update archive contains symbolic links, so it wasn’t unpacked."))
        }
        try await runner.run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])
            .requireSuccess(L("解压更新", "Unpacking the update"))
    }
    public func verifyCode(at app: URL, team: String?) async throws {
        try await runner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            .requireSuccess(L("验证更新代码签名", "Verifying the update’s code signature"))
        if let team { try checkRequirement(app, CodeSignature.requirement(team: team, identifier: "dev.multirun.app")) }
    }
    public func replace(_ app: URL, with staged: URL) throws {
        try FileSafety.require(app, type: S_IFDIR)
        try FileSafety.require(staged, type: S_IFDIR)
        guard renameatx_np(AT_FDCWD, app.path, AT_FDCWD, staged.path, UInt32(RENAME_SWAP)) == 0 else {
            throw MultiRunError(L("无法替换 Multi-run，原来的 App 已保留。请检查目录权限和磁盘空间后重试。", "Couldn’t replace Multi-run. The original app is still in place. Check the folder permissions and your disk space, then try again."))
        }
    }
}

public struct RecordingUpdateInstaller: UpdateInstalling {
    private let recorder: SystemCallRecorder
    private let unpack: @Sendable (URL, URL) throws -> Void
    private let verify: @Sendable (URL, String?) throws -> Void
    private let swap: @Sendable (URL, URL) throws -> Void

    public init(recorder: SystemCallRecorder, unpack: @escaping @Sendable (URL, URL) throws -> Void = { _, _ in },
                verify: @escaping @Sendable (URL, String?) throws -> Void = { _, _ in },
                swap: @escaping @Sendable (URL, URL) throws -> Void = { _, _ in }) {
        self.recorder = recorder; self.unpack = unpack; self.verify = verify; self.swap = swap
    }
    public func extract(_ archive: URL, to directory: URL) async throws {
        recorder.record("update.extract", [archive.path, directory.path])
        try unpack(archive, directory)
    }
    public func verifyCode(at app: URL, team: String?) async throws {
        recorder.record("update.verifyCode", [app.path, team ?? ""])
        try verify(app, team)
    }
    public func replace(_ app: URL, with staged: URL) throws {
        recorder.record("update.replace", [app.path, staged.path])
        try swap(app, staged)
    }
}
