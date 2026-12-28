import Foundation

public extension AppSettings {
    var updatePreferences: UpdatePreferences {
        var value = UpdatePreferences()
        value.mode = updateMode; value.skippedVersion = skippedUpdateVersion; value.nextCheck = nextUpdateCheck
        return value
    }
}
