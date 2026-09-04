import Foundation

public enum DiagnosticSessionState: String, Codable, Sendable {
    case locked
    case unlocked
}

public enum DiagnosticTransportState: String, Codable, Sendable {
    case inactive
    case developmentLoopback = "development_loopback"
}

public enum DiagnosticErrorKind: String, Codable, Sendable {
    case backendUnavailable = "backend_unavailable"
    case unlockFailed = "unlock_failed"
    case transportUnavailable = "transport_unavailable"
    case assertionFailed = "assertion_failed"
    case shortcutUnavailable = "shortcut_unavailable"
}

public struct DiagnosticFeatures: Codable, Equatable, Sendable {
    public let passkeys: Bool
    public let chromeWebAuthnProxy: Bool
    public let productionXpc: Bool
    public let signedDistribution: Bool

    public init(
        passkeys: Bool = true,
        chromeWebAuthnProxy: Bool = true,
        productionXpc: Bool = false,
        signedDistribution: Bool = false
    ) {
        self.passkeys = passkeys
        self.chromeWebAuthnProxy = chromeWebAuthnProxy
        self.productionXpc = productionXpc
        self.signedDistribution = signedDistribution
    }
}

public struct DiagnosticsSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let appVersion: String
    public let buildVersion: String
    public let platform: String
    public let architecture: String
    public let sessionState: DiagnosticSessionState
    public let passkeyTransportState: DiagnosticTransportState
    public let lastErrorKind: DiagnosticErrorKind?
    public let features: DiagnosticFeatures

    public init(
        appVersion: String,
        buildVersion: String,
        platform: String,
        architecture: String,
        sessionState: DiagnosticSessionState,
        passkeyTransportState: DiagnosticTransportState,
        lastErrorKind: DiagnosticErrorKind?,
        features: DiagnosticFeatures = DiagnosticFeatures()
    ) {
        self.schemaVersion = 1
        self.appVersion = Self.bounded(appVersion)
        self.buildVersion = Self.bounded(buildVersion)
        self.platform = Self.bounded(platform)
        self.architecture = Self.bounded(architecture)
        self.sessionState = sessionState
        self.passkeyTransportState = passkeyTransportState
        self.lastErrorKind = lastErrorKind
        self.features = features
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let value = String(data: data, encoding: .utf8) else {
            throw DiagnosticsEncodingError.invalidUtf8
        }
        return value
    }

    private static func bounded(_ value: String) -> String {
        let sanitized = value.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map(String.init)
            .joined()
        return String(sanitized.prefix(160))
    }
}

public enum DiagnosticsEncodingError: Error {
    case invalidUtf8
}
