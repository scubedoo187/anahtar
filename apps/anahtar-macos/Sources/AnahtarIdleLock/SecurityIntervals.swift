import Foundation

public enum AutoLockInterval: Int, CaseIterable, Codable, Identifiable, Sendable {
    case never = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1_800

    public static let `default`: Self = .fiveMinutes
    public var id: Int { rawValue }
    public var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue) }

    public var label: String {
        switch self {
        case .never: return "Never"
        case .oneMinute: return "1 minute"
        case .fiveMinutes: return "5 minutes"
        case .fifteenMinutes: return "15 minutes"
        case .thirtyMinutes: return "30 minutes"
        }
    }
}

public enum ClipboardClearInterval: Int, CaseIterable, Codable, Identifiable, Sendable {
    case never = 0
    case tenSeconds = 10
    case thirtySeconds = 30
    case sixtySeconds = 60

    public static let `default`: Self = .thirtySeconds
    public var id: Int { rawValue }
    public var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue) }

    public var label: String {
        switch self {
        case .never: return "Never"
        case .tenSeconds: return "10 seconds"
        case .thirtySeconds: return "30 seconds"
        case .sixtySeconds: return "60 seconds"
        }
    }
}

public enum SecurityIntervalPreferences {
    private static let autoLockKey = "AnahtarAutoLockIntervalSeconds"
    private static let clipboardClearKey = "AnahtarClipboardClearIntervalSeconds"
    private static let minimizeAfterPasswordCopyKey = "AnahtarMinimizeAfterPasswordCopy"

    public static func loadAutoLock(from defaults: UserDefaults = .standard) -> AutoLockInterval {
        guard defaults.object(forKey: autoLockKey) != nil,
              let value = AutoLockInterval(rawValue: defaults.integer(forKey: autoLockKey))
        else {
            return .default
        }
        return value
    }

    public static func saveAutoLock(_ value: AutoLockInterval, to defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: autoLockKey)
    }

    public static func loadClipboardClear(from defaults: UserDefaults = .standard) -> ClipboardClearInterval {
        guard defaults.object(forKey: clipboardClearKey) != nil,
              let value = ClipboardClearInterval(rawValue: defaults.integer(forKey: clipboardClearKey))
        else {
            return .default
        }
        return value
    }

    public static func saveClipboardClear(_ value: ClipboardClearInterval, to defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: clipboardClearKey)
    }

    public static func loadMinimizeAfterPasswordCopy(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: minimizeAfterPasswordCopyKey)
    }

    public static func saveMinimizeAfterPasswordCopy(_ value: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: minimizeAfterPasswordCopyKey)
    }
}
