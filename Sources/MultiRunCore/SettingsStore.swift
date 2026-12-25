import Foundation
import Combine
import Darwin

@MainActor
public final class SettingsStore: ObservableObject {
    public let paths: MultiRunPaths
    @Published public private(set) var settings = AppSettings()
    @Published public private(set) var notice: String?
    public private(set) var hasValidSettings = false
    public var onChange: ((AppSettings) -> Void)?
    public var isWritable: Bool { notice == nil }
    private let write: (Data, URL) throws -> Void

    public init(paths: MultiRunPaths, write: ((Data, URL) throws -> Void)? = nil) {
        self.paths = paths
        self.write = write ?? { try FileSafety.atomicWrite($0, to: $1) }
        reload()
    }

    nonisolated public static func read(paths: MultiRunPaths) throws -> AppSettings {
        do {
            if try FileSafety.exists(paths.support) { try FileSafety.require(paths.support, type: S_IFDIR) }
            guard try FileSafety.exists(paths.settings) else { return AppSettings() }
            try FileSafety.require(paths.settings, type: S_IFREG)
            return try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: paths.settings))
        } catch {
            throw MultiRunError(L("设置无法读取：\(paths.settings.path)。原文件未被覆盖，已停止写入；已有有效设置会继续使用，没有时暂停对分身的自动操作。请恢复有效文件后重试。", "Can’t read settings: \(paths.settings.path). The file is unchanged and nothing will be written. Settings already loaded stay in use; without them, automatic actions are paused. Restore a valid file and try again."))
        }
    }

    public func reload() {
        do {
            let loaded = try Self.read(paths: paths)
            publish(loaded)
        } catch {
            if notice != error.localizedDescription { notice = error.localizedDescription }
        }
    }

    public func update(_ change: (inout AppSettings) -> Void) throws {
        do {
            let loaded = try saveChange(change)
            publish(loaded)
        } catch {
            reload()
            throw error
        }
    }
    private func saveChange(_ change: (inout AppSettings) -> Void) throws -> AppSettings {
        _ = try Self.read(paths: paths)
        try FileSafety.privateDirectory(paths.support)
        let lock = try FileLock(url: paths.support.appendingPathComponent("settings.lock"), wait: true)
        return try withExtendedLifetime(lock) {
            var loaded = try Self.read(paths: paths)
            change(&loaded)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try write(encoder.encode(loaded), paths.settings)
            return loaded
        }
    }
    private func publish(_ loaded: AppSettings) {
        let changed = !hasValidSettings || settings != loaded
        hasValidSettings = true
        if changed {
            settings = loaded
            // 赋值完成且释放文件锁后再应用，关闭窗口等回调可能继续保存设置。
            onChange?(loaded)
        }
        if notice != nil { notice = nil }
    }
}
