import Foundation

// 设置里选的语言，nil 是跟随系统。
public protocol LanguagePreferences: Sendable {
    var choice: AppLanguage? { get }
    func setChoice(_ choice: AppLanguage?) throws
}

// 和"系统设置 → 语言与地区 → 应用程序"用同一个值。
public struct SystemLanguagePreferences: LanguagePreferences {
    public static let application = "dev.multirun.app"
    private static let key = "AppleLanguages" as CFString
    public init() {}

    // 应用和命令行看到的语言偏好：本应用选过的，没选过就是系统的。
    public static func preferred() -> [String] {
        CFPreferencesCopyAppValue(key, application as CFString) as? [String] ?? []
    }
    public var choice: AppLanguage? {
        let own = CFPreferencesCopyValue(Self.key, Self.application as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        return own.map(AppLanguage.matching)
    }
    public func setChoice(_ choice: AppLanguage?) throws {
        CFPreferencesSetValue(Self.key, choice.map { [$0.rawValue] as CFArray }, Self.application as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(Self.application as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw MultiRunError(L("无法保存语言设置，请稍后重试。", "Couldn’t save the language setting. Try again in a moment."))
        }
    }
}

// 隔离环境把选择存在自己的目录里，不碰真实的偏好设置。
public struct RecordingLanguagePreferences: LanguagePreferences {
    private let file: URL
    private let recorder: SystemCallRecorder
    public init(paths: MultiRunPaths) {
        file = (paths.isolatedRoot ?? paths.support).appendingPathComponent("language")
        recorder = SystemCallRecorder(file: paths.systemCalls)
    }
    public var choice: AppLanguage? { (try? String(contentsOf: file, encoding: .utf8)).flatMap(AppLanguage.init) }
    public func setChoice(_ choice: AppLanguage?) throws {
        recorder.record("language.set", [choice?.rawValue ?? "system"])
        if let choice {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(choice.rawValue.utf8).write(to: file, options: .atomic)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}

extension MultiRunPaths {
    public var languagePreferences: any LanguagePreferences { isIsolated ? RecordingLanguagePreferences(paths: self) : SystemLanguagePreferences() }
}
