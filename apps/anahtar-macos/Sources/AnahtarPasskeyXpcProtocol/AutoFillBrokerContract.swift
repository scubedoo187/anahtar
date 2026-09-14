import Foundation

/// Native macOS Password AutoFill uses a separate contract from passkey/WebAuthn
/// requests. List responses contain metadata only; password material is allowed
/// only in the selected-credential response and is never persisted by this module.
public enum AutoFillServiceKind: String, Codable, Equatable, Sendable {
    case domain
    case url
}

public enum AutoFillBrokerErrorKind: String, Codable, Equatable, Sendable {
    case appUnavailable = "app_unavailable"
    case brokerUnavailable = "broker_unavailable"
    case locked = "locked"
    case userInteractionRequired = "user_interaction_required"
    case staleIdentity = "stale_identity"
    case credentialNotFound = "credential_not_found"
    case invalidRequest = "invalid_request"
    case oversizedRequest = "oversized_request"
    case timedOut = "timed_out"
    case cancelled = "cancelled"
}

public struct AutoFillBrokerError: Codable, Equatable, Sendable {
    public let kind: AutoFillBrokerErrorKind
    public let message: String

    public init(kind: AutoFillBrokerErrorKind, message: String) {
        self.kind = kind
        self.message = message
    }
}

public struct AutoFillServiceIdentifier: Codable, Equatable, Sendable {
    public let kind: AutoFillServiceKind
    public let identifier: String

    public init(kind: AutoFillServiceKind, identifier: String) {
        self.kind = kind
        self.identifier = identifier
    }
}

public struct AutoFillListRequest: Codable, Equatable, Sendable {
    public let requestID: String
    public let serviceIdentifiers: [AutoFillServiceIdentifier]

    public init(requestID: String, serviceIdentifiers: [AutoFillServiceIdentifier]) throws {
        guard Self.isBoundedRequestID(requestID), serviceIdentifiers.count <= 16,
              serviceIdentifiers.allSatisfy(Self.isBoundedIdentifier(_:)) else {
            throw AutoFillContractError.invalidRequest
        }
        self.requestID = requestID
        self.serviceIdentifiers = serviceIdentifiers
    }

    private static func isBoundedRequestID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 &&
            value.utf8.allSatisfy { byte in
                (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) ||
                    (byte >= 97 && byte <= 122) || byte == 45 || byte == 95
            }
    }

    private static func isBoundedIdentifier(_ value: AutoFillServiceIdentifier) -> Bool {
        !value.identifier.isEmpty && value.identifier.utf8.count <= 2_048 &&
            !value.identifier.unicodeScalars.contains(where: { $0 == "\0" })
    }
}

/// Metadata shown in the provider's account picker. This type intentionally has
/// no password, token, vault path, or backend error field.
public struct AutoFillCandidate: Codable, Equatable, Sendable {
    public let identityRecordID: String
    public let serviceHost: String
    public let title: String?
    public let username: String

    public init(identityRecordID: String, serviceHost: String, title: String?, username: String) {
        self.identityRecordID = identityRecordID
        self.serviceHost = serviceHost
        self.title = title
        self.username = username
    }
}

public struct AutoFillProvideRequest: Codable, Equatable, Sendable {
    public let requestID: String
    public let identityRecordID: String
    public let serviceIdentifier: AutoFillServiceIdentifier
    public let interactive: Bool

    public init(
        requestID: String,
        identityRecordID: String,
        serviceIdentifier: AutoFillServiceIdentifier,
        interactive: Bool
    ) throws {
        guard !requestID.isEmpty, requestID.utf8.count <= 128,
              !identityRecordID.isEmpty, identityRecordID.utf8.count <= 256,
              !serviceIdentifier.identifier.isEmpty, serviceIdentifier.identifier.utf8.count <= 2_048 else {
            throw AutoFillContractError.invalidRequest
        }
        self.requestID = requestID
        self.identityRecordID = identityRecordID
        self.serviceIdentifier = serviceIdentifier
        self.interactive = interactive
    }
}

public struct AutoFillCredential: Codable, Equatable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public struct AutoFillBrokerResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let payload: Data?
    public let error: AutoFillBrokerError?

    public init(ok: Bool, payload: Data? = nil, error: AutoFillBrokerError? = nil) {
        self.ok = ok
        self.payload = payload
        self.error = error
    }

    public static func failure(_ kind: AutoFillBrokerErrorKind, _ message: String) -> AutoFillBrokerResponse {
        AutoFillBrokerResponse(
            ok: false,
            error: AutoFillBrokerError(kind: kind, message: message)
        )
    }
}

public enum AutoFillContractError: Error, Equatable, Sendable {
    case invalidRequest
    case oversizedPayload
    case malformedPayload
}

public enum AutoFillBrokerPayload {
    public static let maximumBytes = 262_144

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let data = try JSONEncoder().encode(value)
        guard data.count <= maximumBytes else { throw AutoFillContractError.oversizedPayload }
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= maximumBytes else { throw AutoFillContractError.oversizedPayload }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AutoFillContractError.malformedPayload
        }
    }
}

/// The signed broker exposes only bounded Data payloads. It does not decode or
/// retain vault credentials; the app endpoint remains the Rust-backed authority.
@objc public protocol AnahtarAutoFillBrokerEndpoint {
    func listCandidates(_ request: Data, withReply reply: @escaping (Data) -> Void)
    func provideCredential(_ request: Data, withReply reply: @escaping (Data) -> Void)
}
