import Foundation

public enum UpdateWatch {
    public static func shouldReopen(profile: Profile, stoppedAt: Date, versionChangedAt: Date?,
                                    restartedAt: Date?, userRequestedQuit: Bool, fromOfficial: Bool, now: Date) -> Bool {
        guard profile.origin != .system, !userRequestedQuit, fromOfficial,
              let changed = versionChangedAt, let restarted = restartedAt, restarted >= changed else { return false }
        return abs(stoppedAt.timeIntervalSince(changed)) < 180 && now.timeIntervalSince(stoppedAt) >= 4
    }
}
