import Foundation

/// Wire-level errors shared by the future app, broker, and broker-client helper.
/// Values are intentionally metadata-only: no vault material or assertion contents
/// belong in an error payload.
public enum PasskeyBrokerErrorKind: String, Codable, Sendable {
    case appUnavailable = "app_unavailable"
    case requestInProgress = "request_in_progress"
    case invalidRequest = "invalid_request"
    case oversizedRequest = "oversized_request"
    case staleRegistration = "stale_registration"
    case brokerUnavailable = "broker_unavailable"
}

public struct PasskeyBrokerError: Codable, Equatable, Sendable {
    public let kind: PasskeyBrokerErrorKind
    public let message: String

    public init(kind: PasskeyBrokerErrorKind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// Encoded as the `Data` reply from the named broker XPC services. The assertion
/// payload itself remains opaque to the broker and is validated by the app/Rust host.
public struct PasskeyBrokerResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let payload: Data?
    public let error: PasskeyBrokerError?

    public init(ok: Bool, payload: Data? = nil, error: PasskeyBrokerError? = nil) {
        self.ok = ok
        self.payload = payload
        self.error = error
    }

    public static func failure(_ kind: PasskeyBrokerErrorKind, _ message: String) -> PasskeyBrokerResponse {
        PasskeyBrokerResponse(ok: false, error: PasskeyBrokerError(kind: kind, message: message))
    }
}

public enum PasskeyBrokerPayloadError: Error, Equatable, Sendable {
    case oversized
    case malformed
}

/// The broker only forwards opaque, bounded payloads. It must not decode WebAuthn
/// data, session tokens, or assertion output.
public enum PasskeyBrokerPayload {
    public static let maximumBytes = 1_048_576

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= maximumBytes else { throw PasskeyBrokerPayloadError.oversized }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PasskeyBrokerPayloadError.malformed
        }
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let data = try JSONEncoder().encode(value)
        guard data.count <= maximumBytes else { throw PasskeyBrokerPayloadError.oversized }
        return data
    }
}

/// A metadata-only handle for the anonymous app endpoint retained by the broker.
/// The concrete `NSXPCListenerEndpoint` is intentionally held outside this value,
/// in the broker process memory only.
public struct PasskeyBrokerRegistration: Equatable, Sendable {
    public let generation: UInt64
    public let endpointSlotID: UUID

    public init(generation: UInt64, endpointSlotID: UUID) {
        self.generation = generation
        self.endpointSlotID = endpointSlotID
    }
}

public enum PasskeyBrokerRegistrationResult: Equatable, Sendable {
    case accepted(PasskeyBrokerRegistration, replacedActiveRequestID: String?)
    case staleGeneration(current: UInt64)
    case invalidGeneration
}

public enum PasskeyBrokerDeregistrationResult: Equatable, Sendable {
    case removed(terminatedActiveRequestID: String?)
    case ignored
}

public enum PasskeyBrokerForwardingResult: Equatable, Sendable {
    case forward(PasskeyBrokerRegistration)
    case appUnavailable
    case requestInProgress
    case invalidRequest
}

/// Deterministic broker ownership model. The eventual LaunchAgent owns one instance
/// on its serial queue; tests use it directly with mock endpoint maps. It stores no
/// endpoint object, vault credential, token, request payload, or cryptographic data.
public struct PasskeyBrokerStateMachine: Sendable {
    public private(set) var currentRegistration: PasskeyBrokerRegistration?
    public private(set) var activeRequestID: String?
    private var lastAcceptedGeneration: UInt64 = 0

    public init() {}

    /// Re-registration must move monotonically forward. A newer registration replaces
    /// the endpoint and tells the broker whether an old in-flight request must fail.
    public mutating func register(generation: UInt64) -> PasskeyBrokerRegistrationResult {
        guard generation > 0 else { return .invalidGeneration }
        guard generation > lastAcceptedGeneration else {
            return .staleGeneration(current: lastAcceptedGeneration)
        }
        let replacedActiveRequestID = activeRequestID
        let registration = PasskeyBrokerRegistration(generation: generation, endpointSlotID: UUID())
        lastAcceptedGeneration = generation
        currentRegistration = registration
        activeRequestID = nil
        return .accepted(registration, replacedActiveRequestID: replacedActiveRequestID)
    }

    /// Only the current app generation may remove its endpoint. A late deregistration
    /// from an older app instance must not make the newer unlocked app unavailable.
    public mutating func deregister(generation: UInt64) -> PasskeyBrokerDeregistrationResult {
        guard let registration = currentRegistration, registration.generation == generation else {
            return .ignored
        }
        let terminatedActiveRequestID = activeRequestID
        currentRegistration = nil
        activeRequestID = nil
        return .removed(terminatedActiveRequestID: terminatedActiveRequestID)
    }

    /// Starts exactly one opaque forward. Request IDs are used only for lifecycle
    /// ownership and are never logged by this module.
    public mutating func beginForward(requestID: String) -> PasskeyBrokerForwardingResult {
        let validRequestID = !requestID.isEmpty
            && requestID.utf8.count <= 128
            && requestID.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 95 || byte == 46
            }
        guard validRequestID else { return .invalidRequest }
        guard let currentRegistration else { return .appUnavailable }
        guard activeRequestID == nil else { return .requestInProgress }
        activeRequestID = requestID
        return .forward(currentRegistration)
    }

    /// A late endpoint reply cannot release a newer active request.
    @discardableResult
    public mutating func finishForward(requestID: String) -> Bool {
        guard activeRequestID == requestID else { return false }
        activeRequestID = nil
        return true
    }

    /// Broker restart intentionally loses all in-memory registration state. The app
    /// must re-register while unlocked; otherwise hosts receive `app_unavailable`.
    public mutating func resetForBrokerRestart() {
        currentRegistration = nil
        activeRequestID = nil
        lastAcceptedGeneration = 0
    }
}

/// App-facing anonymous endpoint retained in broker memory. Requests and replies are
/// opaque bounded `Data` so Rust remains the validation/signing authority.
@objc public protocol AnahtarPasskeyBrokerAppEndpointXpc {
    func forwardAssertion(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
}

/// Named registration service implemented by the future per-user LaunchAgent broker.
/// The endpoint can cross an existing XPC connection but is never serialized to disk.
@objc public protocol AnahtarPasskeyBrokerRegistrationXpc {
    func registerAnonymousEndpoint(
        _ endpoint: NSXPCListenerEndpoint,
        generation: NSNumber,
        withReply reply: @escaping (Data) -> Void
    )

    func deregisterAnonymousEndpoint(
        generation: NSNumber,
        withReply reply: @escaping (Data) -> Void
    )
}

/// Named host service implemented by the future per-user LaunchAgent broker.
@objc public protocol AnahtarPasskeyBrokerHostXpc {
    func forwardAssertion(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
}

/// XPC interfaces with their non-property-list endpoint class explicitly allowlisted.
/// Signing requirements are intentionally not configured here; they are Slice C/D work
/// and remain deferred until production Apple signing identities are available.
public enum AnahtarPasskeyBrokerXpcInterfaces {
    public static func registration() -> NSXPCInterface {
        let interface = NSXPCInterface(with: AnahtarPasskeyBrokerRegistrationXpc.self)
        let endpointClasses: Set<AnyHashable> = [NSXPCListenerEndpoint.self as AnyObject as! AnyHashable]
        interface.setClasses(
            endpointClasses,
            for: #selector(AnahtarPasskeyBrokerRegistrationXpc.registerAnonymousEndpoint(_:generation:withReply:)),
            argumentIndex: 0,
            ofReply: false
        )
        return interface
    }

    public static func appEndpoint() -> NSXPCInterface {
        NSXPCInterface(with: AnahtarPasskeyBrokerAppEndpointXpc.self)
    }

    public static func host() -> NSXPCInterface {
        NSXPCInterface(with: AnahtarPasskeyBrokerHostXpc.self)
    }
}
