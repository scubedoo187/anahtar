import Foundation
import Network

public struct ExternalPasskeyIpcRequest: Codable, Sendable {
    public let id: String
    public let type: String
    public let params: ExternalPasskeyAssertParams
    public let sessionToken: String

    public init(id: String, type: String, params: ExternalPasskeyAssertParams, sessionToken: String) {
        self.id = id
        self.type = type
        self.params = params
        self.sessionToken = sessionToken
    }
}

public struct ExternalPasskeyAssertParams: Codable, Sendable {
    public let rpId: String
    public let origin: String
    public let challenge: String
    public let credentialId: String?
    public let clientDataJSON: String?

    public init(rpId: String, origin: String, challenge: String, credentialId: String?, clientDataJSON: String?) {
        self.rpId = rpId
        self.origin = origin
        self.challenge = challenge
        self.credentialId = credentialId
        self.clientDataJSON = clientDataJSON
    }
}

public struct ExternalPasskeyIpcCancelRequest: Codable, Sendable {
    public let id: String
    public let type: String
    public let requestId: String
    public let sessionToken: String

    public init(id: String, type: String, requestId: String, sessionToken: String) {
        self.id = id
        self.type = type
        self.requestId = requestId
        self.sessionToken = sessionToken
    }
}

public struct ExternalPasskeyIpcResponse: Codable, Sendable {
    public let id: String
    public let ok: Bool
    public let data: ExternalPasskeyAssertionData?
    public let error: ExternalPasskeyIpcError?

    public init(id: String, ok: Bool, data: ExternalPasskeyAssertionData?, error: ExternalPasskeyIpcError?) {
        self.id = id
        self.ok = ok
        self.data = data
        self.error = error
    }
}

public struct ExternalPasskeyAssertionData: Codable, Sendable {
    public let credentialId: String
    public let authenticatorData: String
    public let clientDataJSON: String
    public let signature: String
    public let userHandle: String?
    public let signatureCounter: Int

    public init(
        credentialId: String,
        authenticatorData: String,
        clientDataJSON: String,
        signature: String,
        userHandle: String?,
        signatureCounter: Int
    ) {
        self.credentialId = credentialId
        self.authenticatorData = authenticatorData
        self.clientDataJSON = clientDataJSON
        self.signature = signature
        self.userHandle = userHandle
        self.signatureCounter = signatureCounter
    }
}

public struct ExternalPasskeyIpcError: Codable, Sendable {
    public let kind: String
    public let message: String

    public init(kind: String, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// Limits are fixed to `.production` by the app server. The explicit initializer is
/// for the deterministic transport harness only; browser/native-host input never
/// controls them.
public struct PasskeyIpcTransportLimits: Sendable {
    public static let production = PasskeyIpcTransportLimits(
        maxActiveConnections: 4,
        maxRequestFrameBytes: 64 * 1024,
        incompleteFrameDeadline: .seconds(10)
    )

    public let maxActiveConnections: Int
    public let maxRequestFrameBytes: Int
    public let incompleteFrameDeadline: DispatchTimeInterval

    public init(maxActiveConnections: Int, maxRequestFrameBytes: Int, incompleteFrameDeadline: DispatchTimeInterval) {
        precondition(maxActiveConnections > 0)
        precondition(maxRequestFrameBytes > 0)
        self.maxActiveConnections = maxActiveConnections
        self.maxRequestFrameBytes = maxRequestFrameBytes
        self.incompleteFrameDeadline = incompleteFrameDeadline
    }
}

private final class PasskeyIpcConnectionContext: @unchecked Sendable {
    enum State {
        case reading
        case forwarded(disconnectRequestID: String?)
        case responding
        case closed
    }

    let id = UUID()
    let connection: NWConnection
    var state: State = .reading
    var buffer = Data()
    var frameDeadline: DispatchWorkItem?
    var responseDeadline: DispatchWorkItem?

    init(connection: NWConnection) {
        self.connection = connection
    }
}

/// Local TCP framing, ownership, and cleanup. It contains no AppModel, FFI, vault,
/// session-descriptor, or signing dependency. Its serial queue owns all connection
/// context transitions; the class is unchecked-Sendable only because callbacks cross
/// Network.framework queues before being marshalled back to that queue.
public final class PasskeyIpcTransport: @unchecked Sendable {
    private static let maxResponseFrameBytes = 1_048_576

    public typealias Reply = @Sendable (ExternalPasskeyIpcResponse) -> Void
    public typealias ConnectionLiveness = @Sendable () -> Bool
    public typealias RequestHandler = @Sendable (
        _ request: ExternalPasskeyIpcRequest,
        _ reply: @escaping Reply,
        _ isConnectionLive: @escaping ConnectionLiveness
    ) -> Void
    public typealias DisconnectHandler = @Sendable (_ requestID: String) -> Void
    public typealias CancelHandler = @Sendable (
        _ request: ExternalPasskeyIpcCancelRequest,
        _ reply: @escaping Reply,
        _ isConnectionLive: @escaping ConnectionLiveness
    ) -> Void

    public let queue = DispatchQueue(label: "com.anahtar.passkey-ipc")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let limits: PasskeyIpcTransportLimits
    private let sessionToken: String
    private let requestHandler: RequestHandler
    private let cancelHandler: CancelHandler
    private let disconnectHandler: DisconnectHandler
    private var contexts: [UUID: PasskeyIpcConnectionContext] = [:]
    private var isStopped = false

    public init(
        sessionToken: String,
        limits: PasskeyIpcTransportLimits = .production,
        requestHandler: @escaping RequestHandler,
        cancelHandler: @escaping CancelHandler = { request, reply, _ in
            reply(ExternalPasskeyIpcResponse(
                id: request.id,
                ok: false,
                data: nil,
                error: ExternalPasskeyIpcError(kind: "unsupported_request", message: "Passkey IPC cancellation is unavailable.")
            ))
        },
        disconnectHandler: @escaping DisconnectHandler
    ) {
        self.sessionToken = sessionToken
        self.limits = limits
        self.requestHandler = requestHandler
        self.cancelHandler = cancelHandler
        self.disconnectHandler = disconnectHandler
        queue.setSpecific(key: queueKey, value: 1)
    }

    public func accept(_ connection: NWConnection) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isStopped else {
            connection.cancel()
            return
        }
        guard contexts.count < limits.maxActiveConnections else {
            connection.start(queue: queue)
            sendUntrackedError(kind: "server_busy", message: "Passkey IPC is busy.", connection: connection)
            return
        }

        let context = PasskeyIpcConnectionContext(connection: connection)
        contexts[context.id] = context
        connection.stateUpdateHandler = { [weak self, weak context] state in
            guard let self, let context else { return }
            switch state {
            case .failed, .cancelled:
                self.handlePeerTermination(context)
            default:
                break
            }
        }
        connection.start(queue: queue)
        armFrameDeadline(for: context)
        receiveLine(for: context)
    }

    /// Stops accepting work. When called after the app has queued a terminal lock
    /// reply, `allowPendingResponses` keeps only already-responding connections alive
    /// briefly so the peer can receive that reply; all other contexts are cancelled.
    public func stop(allowPendingResponses: Bool = false) {
        syncOnTransportQueue {
            isStopped = true
            for context in Array(contexts.values) {
                if allowPendingResponses, case .responding = context.state {
                    armResponseDeadline(for: context)
                } else {
                    close(context, notifyPeerDisconnect: false)
                }
            }
        }
    }

    private func isForwarded(_ context: PasskeyIpcConnectionContext) -> Bool {
        syncOnTransportQueue {
            guard contexts[context.id] === context else { return false }
            if case .forwarded = context.state {
                return true
            }
            return false
        }
    }

    private func syncOnTransportQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return body()
        }
        return queue.sync(execute: body)
    }

    private func armFrameDeadline(for context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        let deadline = DispatchWorkItem { [weak self, weak context] in
            guard let self, let context else { return }
            guard self.contexts[context.id] === context,
                  case .reading = context.state
            else {
                return
            }
            self.respond(
                ExternalPasskeyIpcResponse(
                    id: "unknown",
                    ok: false,
                    data: nil,
                    error: ExternalPasskeyIpcError(kind: "request_timeout", message: "Passkey IPC request timed out.")
                ),
                on: context
            )
        }
        context.frameDeadline = deadline
        queue.asyncAfter(deadline: .now() + limits.incompleteFrameDeadline, execute: deadline)
    }

    private func armResponseDeadline(for context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard context.responseDeadline == nil else { return }
        let deadline = DispatchWorkItem { [weak self, weak context] in
            guard let self, let context else { return }
            guard self.contexts[context.id] === context,
                  case .responding = context.state
            else {
                return
            }
            self.close(context, notifyPeerDisconnect: false)
        }
        context.responseDeadline = deadline
        queue.asyncAfter(deadline: .now() + .seconds(5), execute: deadline)
    }

    private func receiveLine(for context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context,
              case .reading = context.state
        else {
            return
        }
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: limits.maxRequestFrameBytes) { [weak self, weak context] data, _, isComplete, error in
            guard let self, let context else { return }
            self.queue.async {
                self.handleReceivedData(data, isComplete: isComplete, error: error, for: context)
            }
        }
    }

    private func handleReceivedData(_ data: Data?, isComplete: Bool, error: NWError?, for context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context,
              case .reading = context.state
        else {
            return
        }
        if let data {
            guard context.buffer.count + data.count <= limits.maxRequestFrameBytes else {
                respond(
                    ExternalPasskeyIpcResponse(
                        id: "unknown",
                        ok: false,
                        data: nil,
                        error: ExternalPasskeyIpcError(kind: "oversized_request", message: "Passkey IPC request is too large.")
                    ),
                    on: context
                )
                return
            }
            context.buffer.append(data)
        }
        if let newline = context.buffer.firstIndex(of: 0x0A) {
            context.frameDeadline?.cancel()
            context.frameDeadline = nil
            let trailingStart = context.buffer.index(after: newline)
            guard trailingStart == context.buffer.endIndex else {
                respond(
                    ExternalPasskeyIpcResponse(
                        id: "unknown",
                        ok: false,
                        data: nil,
                        error: ExternalPasskeyIpcError(kind: "invalid_request", message: "Passkey IPC accepts one request per connection.")
                    ),
                    on: context
                )
                return
            }
            process(Data(context.buffer[..<newline]), on: context)
            return
        }
        if error != nil || isComplete {
            close(context, notifyPeerDisconnect: false)
            return
        }
        receiveLine(for: context)
    }

    private enum IncomingRequest {
        case assertion(ExternalPasskeyIpcRequest)
        case cancel(ExternalPasskeyIpcCancelRequest)

        var id: String {
            switch self {
            case let .assertion(request): return request.id
            case let .cancel(request): return request.id
            }
        }

        var sessionToken: String {
            switch self {
            case let .assertion(request): return request.sessionToken
            case let .cancel(request): return request.sessionToken
            }
        }
    }

    private func process(_ line: Data, on context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        let incoming: IncomingRequest
        do {
            incoming = try decodeStrictRequest(line)
        } catch {
            respond(
                ExternalPasskeyIpcResponse(
                    id: "unknown",
                    ok: false,
                    data: nil,
                    error: ExternalPasskeyIpcError(kind: "invalid_json", message: "Invalid passkey IPC request JSON.")
                ),
                on: context
            )
            return
        }
        guard sessionTokenMatches(incoming.sessionToken) else {
            respond(
                ExternalPasskeyIpcResponse(
                    id: incoming.id,
                    ok: false,
                    data: nil,
                    error: ExternalPasskeyIpcError(kind: "invalid_session", message: "Passkey IPC session is unavailable.")
                ),
                on: context
            )
            return
        }
        switch incoming {
        case let .assertion(request):
            forward(on: context, disconnectRequestID: request.id) { reply, isConnectionLive in
                self.requestHandler(request, reply, isConnectionLive)
            }
        case let .cancel(request):
            forward(on: context, disconnectRequestID: nil) { reply, isConnectionLive in
                self.cancelHandler(request, reply, isConnectionLive)
            }
        }
    }

    private func forward(
        on context: PasskeyIpcConnectionContext,
        disconnectRequestID: String?,
        invoke: (@escaping Reply, @escaping ConnectionLiveness) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context,
              case .reading = context.state
        else {
            return
        }
        context.state = .forwarded(disconnectRequestID: disconnectRequestID)
        monitorPeerDisconnect(for: context)
        invoke(
            { [weak self, weak context] response in
                guard let self, let context else { return }
                self.queue.async {
                    self.respond(response, on: context)
                }
            },
            { [weak self, weak context] in
                guard let self, let context else { return false }
                return self.isForwarded(context)
            }
        )
    }

    private func decodeStrictRequest(_ line: Data) throws -> IncomingRequest {
        guard let topLevel = try JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = topLevel["type"] as? String,
              let id = topLevel["id"] as? String,
              isValidRequestID(id)
        else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid passkey IPC request shape"))
        }
        switch type {
        case "anahtar.passkey.assert":
            guard Set(topLevel.keys) == ["id", "type", "params", "sessionToken"],
                  let params = topLevel["params"] as? [String: Any]
            else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid assertion request shape"))
            }
            let allowedParams: Set<String> = ["rpId", "origin", "challenge", "credentialId", "clientDataJSON"]
            let requiredParams: Set<String> = ["rpId", "origin", "challenge"]
            guard Set(params.keys).isSubset(of: allowedParams),
                  requiredParams.isSubset(of: Set(params.keys))
            else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid assertion parameters"))
            }
            return .assertion(try JSONDecoder().decode(ExternalPasskeyIpcRequest.self, from: line))
        case "anahtar.passkey.cancel":
            guard Set(topLevel.keys) == ["id", "type", "requestId", "sessionToken"],
                  let requestID = topLevel["requestId"] as? String,
                  isValidRequestID(requestID)
            else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid cancellation request shape"))
            }
            return .cancel(try JSONDecoder().decode(ExternalPasskeyIpcCancelRequest.self, from: line))
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unsupported passkey IPC request type"))
        }
    }

    private func isValidRequestID(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= 128
            && value.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 45 || byte == 95 || byte == 46
            }
    }

    private func monitorPeerDisconnect(for context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context,
              case .forwarded = context.state
        else {
            return
        }
        context.connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak context] data, _, isComplete, error in
            guard let self, let context else { return }
            self.queue.async {
                self.handlePeerLivenessData(data, isComplete: isComplete, error: error, for: context)
            }
        }
    }

    private func handlePeerLivenessData(_ data: Data?, isComplete: Bool, error: NWError?, for context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context,
              case .forwarded = context.state
        else {
            return
        }
        if data != nil || isComplete || error != nil {
            close(context, notifyPeerDisconnect: true)
            return
        }
        monitorPeerDisconnect(for: context)
    }

    private func respond(_ response: ExternalPasskeyIpcResponse, on context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context else { return }
        switch context.state {
        case .reading, .forwarded:
            context.frameDeadline?.cancel()
            context.frameDeadline = nil
            context.state = .responding
        case .responding, .closed:
            return
        }
        let payload: Data
        do {
            let encoded = try JSONEncoder().encode(response)
            if encoded.count <= Self.maxResponseFrameBytes {
                payload = encoded + Data([0x0A])
            } else {
                let boundedError = ExternalPasskeyIpcResponse(
                    id: response.id,
                    ok: false,
                    data: nil,
                    error: ExternalPasskeyIpcError(kind: "oversized_response", message: "Passkey IPC response is too large.")
                )
                payload = try JSONEncoder().encode(boundedError) + Data([0x0A])
            }
        } catch {
            close(context, notifyPeerDisconnect: false)
            return
        }
        context.connection.send(content: payload, completion: .contentProcessed { [weak self, weak context] _ in
            guard let self, let context else { return }
            self.queue.async {
                self.close(context, notifyPeerDisconnect: false)
            }
        })
    }

    private func sendUntrackedError(kind: String, message: String, connection: NWConnection) {
        let response = ExternalPasskeyIpcResponse(
            id: "unknown",
            ok: false,
            data: nil,
            error: ExternalPasskeyIpcError(kind: kind, message: message)
        )
        guard let payload = try? JSONEncoder().encode(response) + Data([0x0A]) else {
            connection.cancel()
            return
        }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func handlePeerTermination(_ context: PasskeyIpcConnectionContext) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts[context.id] === context else { return }
        let shouldNotify: Bool
        if case let .forwarded(disconnectRequestID) = context.state {
            shouldNotify = disconnectRequestID != nil
        } else {
            shouldNotify = false
        }
        close(context, notifyPeerDisconnect: shouldNotify)
    }

    private func close(_ context: PasskeyIpcConnectionContext, notifyPeerDisconnect: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard contexts.removeValue(forKey: context.id) != nil else { return }
        let requestID: String?
        if case let .forwarded(disconnectRequestID) = context.state {
            requestID = disconnectRequestID
        } else {
            requestID = nil
        }
        context.state = .closed
        context.frameDeadline?.cancel()
        context.frameDeadline = nil
        context.responseDeadline?.cancel()
        context.responseDeadline = nil
        context.connection.cancel()
        if notifyPeerDisconnect, let requestID {
            disconnectHandler(requestID)
        }
    }

    private func sessionTokenMatches(_ candidate: String) -> Bool {
        let expected = Array(sessionToken.utf8)
        let received = Array(candidate.utf8)
        guard expected.count == received.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(expected, received) {
            difference |= left ^ right
        }
        return difference == 0
    }
}
