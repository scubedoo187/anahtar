import Foundation
import AnahtarIdleLock

@main
struct AnahtarIdleLockHarness {
    static func main() {
        do {
            try testUnlockStartsFreshDeadline()
            try testActivityControlsRemainingTime()
            try testBoundaryLocksExactlyOncePolicyIsReached()
            try testStatusIsBoundedAndNonSecret()
            try testSecurityIntervals()
            try testSecurityPreferenceRoundTrip()
            print("Idle lock harness: 6 passed")
        } catch {
            fputs("Idle lock harness failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testUnlockStartsFreshDeadline() throws {
        let policy = IdleLockPolicy(timeoutSeconds: 300)
        try expect(
            policy.effectiveIdleSeconds(systemIdleSeconds: 10_000, unlockedSessionAge: 2) == 2,
            "pre-unlock system idle must not consume a new session deadline"
        )
        try expect(!policy.shouldLock(systemIdleSeconds: 10_000, unlockedSessionAge: 299), "new session locked early")
    }

    private static func testActivityControlsRemainingTime() throws {
        let policy = IdleLockPolicy(timeoutSeconds: 300)
        try expect(policy.remainingSeconds(systemIdleSeconds: 120, unlockedSessionAge: 200) == 180, "remaining time is incorrect")
        try expect(policy.remainingSeconds(systemIdleSeconds: 1, unlockedSessionAge: 250) == 299, "recent input did not refresh idle time")
    }

    private static func testBoundaryLocksExactlyOncePolicyIsReached() throws {
        let policy = IdleLockPolicy(timeoutSeconds: 300)
        try expect(!policy.shouldLock(systemIdleSeconds: 299.999, unlockedSessionAge: 400), "policy locked before deadline")
        try expect(policy.shouldLock(systemIdleSeconds: 300, unlockedSessionAge: 300), "policy did not lock at deadline")
        try expect(policy.shouldLock(systemIdleSeconds: 400, unlockedSessionAge: 400), "policy did not remain expired")
    }

    private static func testStatusIsBoundedAndNonSecret() throws {
        let policy = IdleLockPolicy(timeoutSeconds: 300)
        try expect(policy.status(systemIdleSeconds: 0, unlockedSessionAge: 0) == "Auto-lock in 5:00", "initial status is incorrect")
        try expect(policy.status(systemIdleSeconds: 299.2, unlockedSessionAge: 400) == "Auto-lock in 0:01", "deadline status is incorrect")
        try expect(policy.status(systemIdleSeconds: 900, unlockedSessionAge: 900) == "Auto-lock in 0:00", "expired status is not bounded")
        try expect(policy.shouldLock(systemIdleSeconds: .nan, unlockedSessionAge: 300), "invalid system idle did not fail safe")
    }

    private static func testSecurityIntervals() throws {
        try expect(AutoLockInterval.default == .fiveMinutes, "auto-lock default changed")
        try expect(AutoLockInterval.never.seconds == nil, "auto-lock Never must disable its deadline")
        try expect(ClipboardClearInterval.default == .thirtySeconds, "clipboard default changed")
        try expect(ClipboardClearInterval.never.seconds == nil, "clipboard Never must disable clearing")
    }

    private static func testSecurityPreferenceRoundTrip() throws {
        let suite = "AnahtarIdleLockHarness-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw HarnessError.failed("could not create isolated preferences")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        try expect(SecurityIntervalPreferences.loadAutoLock(from: defaults) == .fiveMinutes, "missing auto-lock preference did not default")
        try expect(SecurityIntervalPreferences.loadClipboardClear(from: defaults) == .thirtySeconds, "missing clipboard preference did not default")
        try expect(!SecurityIntervalPreferences.loadMinimizeAfterPasswordCopy(from: defaults), "missing minimize-after-copy preference did not default off")
        SecurityIntervalPreferences.saveAutoLock(.never, to: defaults)
        SecurityIntervalPreferences.saveClipboardClear(.never, to: defaults)
        SecurityIntervalPreferences.saveMinimizeAfterPasswordCopy(true, to: defaults)
        try expect(SecurityIntervalPreferences.loadAutoLock(from: defaults) == .never, "auto-lock Never did not persist")
        try expect(SecurityIntervalPreferences.loadClipboardClear(from: defaults) == .never, "clipboard Never did not persist")
        try expect(SecurityIntervalPreferences.loadMinimizeAfterPasswordCopy(from: defaults), "minimize-after-copy did not persist")
        defaults.set(123, forKey: "AnahtarAutoLockIntervalSeconds")
        defaults.set(123, forKey: "AnahtarClipboardClearIntervalSeconds")
        try expect(SecurityIntervalPreferences.loadAutoLock(from: defaults) == .fiveMinutes, "invalid auto-lock preference did not fail safe")
        try expect(SecurityIntervalPreferences.loadClipboardClear(from: defaults) == .thirtySeconds, "invalid clipboard preference did not fail safe")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw HarnessError.failed(message) }
    }

    private enum HarnessError: Error, CustomStringConvertible {
        case failed(String)
        var description: String {
            switch self { case let .failed(message): return message }
        }
    }
}
