import Foundation

public struct PasswordGeneratorOptions: Codable, Equatable, Sendable {
    public static let defaults = PasswordGeneratorOptions(
        length: 32,
        includeDigits: true,
        includeSymbols: true,
        excludeAmbiguous: false
    )

    public var length: Int
    public var includeDigits: Bool
    public var includeSymbols: Bool
    public var excludeAmbiguous: Bool

    public init(length: Int, includeDigits: Bool, includeSymbols: Bool, excludeAmbiguous: Bool) {
        self.length = length
        self.includeDigits = includeDigits
        self.includeSymbols = includeSymbols
        self.excludeAmbiguous = excludeAmbiguous
    }

    public var isValidForUI: Bool {
        (12...64).contains(length)
    }
}

public enum PasswordGeneratorPreferences {
    private static let key = "AnahtarPasswordGeneratorOptions"

    public static func load(from defaults: UserDefaults = .standard) -> PasswordGeneratorOptions {
        guard let data = defaults.data(forKey: key),
              let options = try? JSONDecoder().decode(PasswordGeneratorOptions.self, from: data),
              options.isValidForUI
        else {
            return .defaults
        }
        return options
    }

    public static func save(_ options: PasswordGeneratorOptions, to defaults: UserDefaults = .standard) {
        guard options.isValidForUI,
              let data = try? JSONEncoder().encode(options)
        else {
            return
        }
        defaults.set(data, forKey: key)
    }
}

public enum PasswordCandidateSource: Equatable, Sendable {
    case empty
    case manual
    case generated(PasswordGeneratorOptions)
}

public struct PasswordDraftState: Equatable, Sendable {
    public private(set) var source: PasswordCandidateSource = .empty
    public private(set) var isRevealed = false
    public private(set) var error: String?

    public init() {}

    public var requiresReplacementConfirmation: Bool {
        source == .manual
    }

    public var generatedOptions: PasswordGeneratorOptions? {
        guard case let .generated(options) = source else { return nil }
        return options
    }

    public mutating func userEdited(hasValue: Bool) {
        source = hasValue ? .manual : .empty
        if !hasValue {
            isRevealed = false
        }
        error = nil
    }

    public mutating func generated(with options: PasswordGeneratorOptions) {
        source = .generated(options)
        isRevealed = false
        error = nil
    }

    public mutating func failed(with message: String) {
        error = message
    }

    public mutating func toggleReveal() {
        isRevealed.toggle()
    }

    public mutating func clear() {
        source = .empty
        isRevealed = false
        error = nil
    }
}
