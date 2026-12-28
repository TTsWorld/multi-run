import Foundation
import MultiRunCore

extension AppModel {
    func accountTask(_ operation: @escaping () async throws -> Void) {
        accountOperations += 1
        Task {
            defer { accountOperations -= 1; updater.relaunchConditionsChanged() }
            do { try await operation() }
            catch { report(error.localizedDescription) }
        }
    }
    func accountOperation<T>(_ operation: () async throws -> T) async throws -> T {
        accountOperations += 1
        defer { accountOperations -= 1; updater.relaunchConditionsChanged() }
        return try await operation()
    }
}
