import Foundation

public enum AppLanguage: String, CaseIterable, Sendable {
    case english = "en", chinese = "zh-Hans"

    // 进程启动时定一次，之后不变。单元测试不设，用中文。
    public static var current = AppLanguage.chinese

    // 和系统给应用挑语言的办法一样：两种里挑一个，挑不出就用第一种，英文。
    public static func matching(_ preferences: [String]) -> AppLanguage {
        Bundle.preferredLocalizations(from: allCases.map(\.rawValue), forPreferences: preferences).first.flatMap(Self.init) ?? .english
    }

    // 隔离环境不看真实的系统设置，没指定时用中文。
    public static func atLaunch(options: DevelopmentOptions, preferences: any LanguagePreferences, system: () -> [String]) -> AppLanguage {
        options.isIsolated ? options.language ?? preferences.choice ?? .chinese : matching(system())
    }
}

// 两种语言写在一起，漏了哪种都编译不过。
public func L(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String, in language: AppLanguage = .current) -> String {
    language == .english ? english() : chinese()
}
