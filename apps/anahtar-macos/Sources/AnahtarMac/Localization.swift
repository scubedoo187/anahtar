import Foundation
import AnahtarIdleLock

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case english
    case korean

    var id: String { rawValue }

    fileprivate var localizationCode: String? {
        switch self {
        case .system: nil
        case .english: "en"
        case .korean: "ko"
        }
    }

    var displayName: String {
        switch self {
        case .system: L10n.text("language.system")
        case .english: "English"
        case .korean: "한국어"
        }
    }
}

enum AppLanguagePreferences {
    private static let key = "AnahtarAppLanguage"

    static func load(from defaults: UserDefaults = .standard) -> AppLanguage {
        guard let rawValue = defaults.string(forKey: key),
              let language = AppLanguage(rawValue: rawValue)
        else {
            return .system
        }
        return language
    }

    static func save(_ language: AppLanguage, to defaults: UserDefaults = .standard) {
        if language == .system {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(language.rawValue, forKey: key)
        }
    }
}

enum L10n {
    private static let forcedTables: [String: [String: String]] = {
        var result: [String: [String: String]] = [:]
        for code in ["en", "ko"] {
            guard let url = Bundle.module.url(
                forResource: "Localizable",
                withExtension: "strings",
                subdirectory: nil,
                localization: code
            ),
            let data = try? Data(contentsOf: url),
            let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
            else {
                continue
            }
            result[code] = table
        }
        return result
    }()

    static func text(_ key: String) -> String {
        let language = AppLanguagePreferences.load()
        if let code = language.localizationCode,
           let value = forcedTables[code]?[key] {
            return value
        }
        return Bundle.module.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let locale: Locale
        switch AppLanguagePreferences.load() {
        case .system: locale = .current
        case .english: locale = Locale(identifier: "en")
        case .korean: locale = Locale(identifier: "ko")
        }
        return String(format: text(key), locale: locale, arguments: arguments)
    }

    static func autoLockInterval(_ interval: AutoLockInterval) -> String {
        switch interval {
        case .never: return text("duration.never")
        case .oneMinute: return text("duration.1_minute")
        case .fiveMinutes: return text("duration.5_minutes")
        case .fifteenMinutes: return text("duration.15_minutes")
        case .thirtyMinutes: return text("duration.30_minutes")
        }
    }

    static func clipboardInterval(_ interval: ClipboardClearInterval) -> String {
        switch interval {
        case .never: return text("duration.never")
        case .tenSeconds: return text("duration.10_seconds")
        case .thirtySeconds: return text("duration.30_seconds")
        case .sixtySeconds: return text("duration.60_seconds")
        }
    }
}

extension AuditFinding {
    var userFacingKind: String {
        switch kind {
        case "missing_username": return L10n.text("security.kind.missing_username")
        case "missing_url": return L10n.text("security.kind.missing_website")
        case "totp_available": return L10n.text("security.kind.verification_code")
        case "weak_password": return L10n.text("security.kind.short_password")
        case "reused_password": return L10n.text("security.kind.reused_password")
        default: return L10n.text("security.kind.review")
        }
    }

    var userFacingMessage: String {
        switch kind {
        case "missing_username": return L10n.text("security.message.missing_username")
        case "missing_url": return L10n.text("security.message.missing_website")
        case "totp_available": return L10n.text("security.message.verification_code")
        case "weak_password": return L10n.text("security.message.short_password")
        case "reused_password": return L10n.text("security.message.reused_password")
        default: return L10n.text("security.message.review")
        }
    }
}
