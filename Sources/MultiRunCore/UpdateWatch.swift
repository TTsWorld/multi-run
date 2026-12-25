// Adapted from MultiClaude (https://github.com/QuentinCar0n/multiclaude), Copyright 2026 Soma Labs, Apache License 2.0. Modified.
import Foundation

public enum UpdateWatch {
    public static func shouldReopen(profile: Profile, stoppedAt: Date, versionChangedAt: Date?,
                                    restartedAt: Date?, userRequestedQuit: Bool, fromOfficial: Bool, now: Date) -> Bool {
        guard profile.origin != .system, !userRequestedQuit, fromOfficial,
              let versionChangedAt, let restartedAt, restartedAt >= versionChangedAt else { return false }
        return abs(stoppedAt.timeIntervalSince(versionChangedAt)) < 180 && now.timeIntervalSince(stoppedAt) >= 4
    }
}
