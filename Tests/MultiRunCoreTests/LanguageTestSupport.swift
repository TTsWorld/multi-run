@testable import MultiRunCore

// 只在这段代码里换语言，测试默认仍是中文。
@MainActor
func speaking<T>(_ language: AppLanguage, _ body: () throws -> T) rethrows -> T {
    let previous = AppLanguage.current
    AppLanguage.current = language
    defer { AppLanguage.current = previous }
    return try body()
}
@MainActor
func speaking<T>(_ language: AppLanguage, _ body: () async throws -> T) async rethrows -> T {
    let previous = AppLanguage.current
    AppLanguage.current = language
    defer { AppLanguage.current = previous }
    return try await body()
}
