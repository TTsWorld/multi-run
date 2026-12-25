import Foundation

public protocol TrashSystem: AnyObject {
    func moveToTrash(_ url: URL) throws -> URL
}

public final class SystemTrash: TrashSystem {
    public init() {}
    public func moveToTrash(_ url: URL) throws -> URL {
        var destination: NSURL?
        do { try FileManager.default.trashItem(at: url, resultingItemURL: &destination) }
        catch { throw MultiRunError(L("无法移到废纸篓：\(url.path)。请检查目录权限和磁盘空间后重试。", "Couldn’t move to the Trash: \(url.path). Check the folder permissions and your disk space, then try again.")) }
        guard let result = destination as URL? else { throw MultiRunError(L("系统未返回废纸篓位置，请检查目录是否仍在原处。", "macOS didn’t report where the item went in the Trash. Check whether the folder is still in its original place.")) }
        return result
    }
}

public final class RecordingTrash: TrashSystem {
    private let directory: URL
    private let recorder: SystemCallRecorder
    public init(directory: URL, recorder: SystemCallRecorder) { self.directory = directory; self.recorder = recorder }
    public func moveToTrash(_ url: URL) throws -> URL {
        recorder.record("trash", [url.path])
        try FileSafety.privateDirectory(directory)
        let destination = directory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}
