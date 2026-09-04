import Foundation

public struct IdleLockPolicy: Equatable, Sendable {
    public let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 5 * 60) {
        precondition(timeoutSeconds > 0)
        self.timeoutSeconds = timeoutSeconds
    }

    public func effectiveIdleSeconds(systemIdleSeconds: TimeInterval, unlockedSessionAge: TimeInterval) -> TimeInterval {
        let sessionAge = unlockedSessionAge.isFinite ? max(0, unlockedSessionAge) : timeoutSeconds
        let systemIdle = systemIdleSeconds.isFinite ? max(0, systemIdleSeconds) : sessionAge
        return min(systemIdle, sessionAge)
    }

    public func remainingSeconds(systemIdleSeconds: TimeInterval, unlockedSessionAge: TimeInterval) -> TimeInterval {
        max(0, timeoutSeconds - effectiveIdleSeconds(
            systemIdleSeconds: systemIdleSeconds,
            unlockedSessionAge: unlockedSessionAge
        ))
    }

    public func shouldLock(systemIdleSeconds: TimeInterval, unlockedSessionAge: TimeInterval) -> Bool {
        effectiveIdleSeconds(
            systemIdleSeconds: systemIdleSeconds,
            unlockedSessionAge: unlockedSessionAge
        ) >= timeoutSeconds
    }

    public func status(systemIdleSeconds: TimeInterval, unlockedSessionAge: TimeInterval) -> String {
        let seconds = Int(ceil(remainingSeconds(
            systemIdleSeconds: systemIdleSeconds,
            unlockedSessionAge: unlockedSessionAge
        )))
        return String(format: "Auto-lock in %d:%02d", seconds / 60, seconds % 60)
    }
}
