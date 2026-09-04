import Darwin
import Foundation
import Network
import AnahtarPasskeyIpcTransport

@main
struct AnahtarPasskeyIpcTransportHarness {
    private static let sessionToken = "harness-session-token"

    static func main() {
        do {
            try testIncompleteFrameTimeout()
            try testConnectionCapAndRecovery()
            try testOversizedAndInvalidSession()
            try testNativeCancellationDispatch()
            try testDisconnectAndLateReply()
            try testResponseBeforePeerCloseAndStop()
            try testQueuedLockResponseSurvivesStop()
            try testListenerRestart()
            print("Passkey IPC transport harness: 8 passed")
        } catch {
            fputs("Passkey IPC transport harness failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func testIncompleteFrameTimeout() throws {
        let transport = makeTransport(limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 80))
        let listener = try startListener(transport)
        defer { stop(listener, transport) }
        let client = try TcpClient(port: try port(of: listener))
        defer { client.close() }
        try client.send(Data("{".utf8))
        let response = try decodeResponse(client.readLine(timeout: 2))
        try expect(response.error?.kind == "request_timeout", "incomplete frame did not time out")
    }

    private static func testConnectionCapAndRecovery() throws {
        let transport = makeTransport(limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000))
        let listener = try startListener(transport)
        defer { stop(listener, transport) }
        let listenerPort = try port(of: listener)

        let first = try TcpClient(port: listenerPort)
        try first.send(Data("{".utf8))
        let second = try TcpClient(port: listenerPort)
        defer { second.close() }
        try second.send(Data("{".utf8))
        let busy = try decodeResponse(second.readLine(timeout: 2))
        try expect(busy.error?.kind == "server_busy", "connection cap did not reject second client")
        first.close()
        Thread.sleep(forTimeInterval: 0.15)

        let recovered = try TcpClient(port: listenerPort)
        defer { recovered.close() }
        try recovered.send(requestPayload(id: "recovered"))
        let success = try decodeResponse(recovered.readLine(timeout: 2))
        try expect(success.ok && success.id == "recovered", "closed slot was not recovered")
    }

    private static func testOversizedAndInvalidSession() throws {
        let dispatchCount = LockedCounter()
        let transport = makeTransport(
            limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000),
            dispatchCount: dispatchCount
        )
        let listener = try startListener(transport)
        defer { stop(listener, transport) }
        let listenerPort = try port(of: listener)

        let oversized = try TcpClient(port: listenerPort)
        try oversized.send(Data(repeating: 0x78, count: 1025))
        let oversizedResponse = try decodeResponse(oversized.readLine(timeout: 2))
        oversized.close()
        try expect(oversizedResponse.error?.kind == "oversized_request", "oversized frame was accepted")
        Thread.sleep(forTimeInterval: 0.15)

        let invalid = try TcpClient(port: listenerPort)
        defer { invalid.close() }
        try invalid.send(requestPayload(id: "invalid-session", sessionToken: "wrong"))
        let invalidResponse = try decodeResponse(invalid.readLine(timeout: 2))
        try expect(invalidResponse.error?.kind == "invalid_session", "invalid token was forwarded")
        try expect(dispatchCount.value == 0, "invalid token reached dispatcher")
        invalid.close()
        Thread.sleep(forTimeInterval: 0.15)

        let unknownField = try TcpClient(port: listenerPort)
        defer { unknownField.close() }
        try unknownField.send(requestPayloadWithUnknownField(id: "unknown-field"))
        let unknownFieldResponse = try decodeResponse(unknownField.readLine(timeout: 2))
        try expect(unknownFieldResponse.error?.kind == "invalid_json", "unknown request field was accepted")
        try expect(dispatchCount.value == 0, "unknown request field reached dispatcher")
    }

    private static func testNativeCancellationDispatch() throws {
        let cancelledRequestIDs = LockedValues<String>()
        let transport = PasskeyIpcTransport(
            sessionToken: sessionToken,
            limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000),
            requestHandler: { request, reply, _ in
                reply(successResponse(id: request.id))
            },
            cancelHandler: { request, reply, _ in
                cancelledRequestIDs.append(request.requestId)
                reply(ExternalPasskeyIpcResponse(id: request.id, ok: true, data: nil, error: nil))
            },
            disconnectHandler: { _ in }
        )
        let listener = try startListener(transport)
        defer { stop(listener, transport) }
        let client = try TcpClient(port: try port(of: listener))
        defer { client.close() }
        try client.send(cancelPayload(id: "cancel-1", requestID: "request-a"))
        let response = try decodeResponse(client.readLine(timeout: 2))
        try expect(response.ok && response.id == "cancel-1", "cancellation request did not receive acknowledgement")
        try expect(cancelledRequestIDs.values == ["request-a"], "cancellation target was not dispatched exactly once")
    }

    private static func testDisconnectAndLateReply() throws {
        let forwarded = DispatchSemaphore(value: 0)
        let disconnected = LockedValues<String>()
        let savedReply = LockedReply()
        let transport = PasskeyIpcTransport(
            sessionToken: sessionToken,
            limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000),
            requestHandler: { _, reply, _ in
                savedReply.set(reply)
                forwarded.signal()
            },
            disconnectHandler: { requestID in
                disconnected.append(requestID)
            }
        )
        let listener = try startListener(transport)
        defer { stop(listener, transport) }
        let client = try TcpClient(port: try port(of: listener))
        try client.send(requestPayload(id: "disconnect-me"))
        try expect(forwarded.wait(timeout: .now() + 2) == .success, "request was not forwarded")
        client.close()
        try expect(disconnected.waitForCount(1, timeout: 2), "disconnect callback not delivered")
        try expect(disconnected.values == ["disconnect-me"], "disconnect callback duplicated or wrong")

        savedReply.reply(successResponse(id: "disconnect-me"))
        Thread.sleep(forTimeInterval: 0.1)
        try expect(disconnected.values == ["disconnect-me"], "late reply changed disconnect lifecycle")
    }

    private static func testResponseBeforePeerCloseAndStop() throws {
        let disconnected = LockedValues<String>()
        let transport = makeTransport(
            limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000),
            disconnectHandler: { requestID in disconnected.append(requestID) }
        )
        let listener = try startListener(transport)
        defer { listener.cancel() }
        let client = try TcpClient(port: try port(of: listener))
        try client.send(requestPayload(id: "respond-first"))
        let response = try decodeResponse(client.readLine(timeout: 2))
        client.close()
        try expect(response.ok, "dispatcher response did not reach client")
        Thread.sleep(forTimeInterval: 0.1)
        try expect(disconnected.values.isEmpty, "response close was treated as peer disconnect")
        transport.stop()
        try expect(disconnected.values.isEmpty, "transport stop emitted peer disconnect")
    }

    private static func testQueuedLockResponseSurvivesStop() throws {
        let forwarded = DispatchSemaphore(value: 0)
        let savedReply = LockedReply()
        let transport = PasskeyIpcTransport(
            sessionToken: sessionToken,
            limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000),
            requestHandler: { _, reply, _ in
                savedReply.set(reply)
                forwarded.signal()
            },
            disconnectHandler: { _ in }
        )
        let listener = try startListener(transport)
        defer { listener.cancel() }
        let client = try TcpClient(port: try port(of: listener))
        defer { client.close() }
        try client.send(requestPayload(id: "lock-response"))
        try expect(forwarded.wait(timeout: .now() + 2) == .success, "request was not forwarded before stop")
        savedReply.reply(ExternalPasskeyIpcResponse(
            id: "lock-response",
            ok: false,
            data: nil,
            error: ExternalPasskeyIpcError(kind: "locked", message: "Anahtar was locked before approval.")
        ))
        transport.stop(allowPendingResponses: true)
        let response = try decodeResponse(client.readLine(timeout: 2))
        try expect(response.error?.kind == "locked", "queued lock response was discarded by stop")
    }

    private static func testListenerRestart() throws {
        let firstTransport = makeTransport(limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000))
        let first = try startListener(firstTransport)
        let fixedPort = try port(of: first)
        stop(first, firstTransport)
        Thread.sleep(forTimeInterval: 0.15)

        let secondTransport = makeTransport(limits: limits(maxConnections: 1, maxBytes: 1024, timeoutMilliseconds: 2_000))
        let second = try startListener(secondTransport, port: fixedPort)
        defer { stop(second, secondTransport) }
        let client = try TcpClient(port: fixedPort)
        defer { client.close() }
        try client.send(requestPayload(id: "after-restart"))
        let response = try decodeResponse(client.readLine(timeout: 2))
        try expect(response.ok && response.id == "after-restart", "listener did not restart on same port")
    }

    private static func makeTransport(
        limits: PasskeyIpcTransportLimits,
        dispatchCount: LockedCounter? = nil,
        disconnectHandler: @escaping PasskeyIpcTransport.DisconnectHandler = { _ in }
    ) -> PasskeyIpcTransport {
        PasskeyIpcTransport(
            sessionToken: sessionToken,
            limits: limits,
            requestHandler: { request, reply, isConnectionLive in
                dispatchCount?.increment()
                guard isConnectionLive() else { return }
                reply(successResponse(id: request.id))
            },
            disconnectHandler: disconnectHandler
        )
    }

    private static func limits(maxConnections: Int, maxBytes: Int, timeoutMilliseconds: Int) -> PasskeyIpcTransportLimits {
        PasskeyIpcTransportLimits(
            maxActiveConnections: maxConnections,
            maxRequestFrameBytes: maxBytes,
            incompleteFrameDeadline: .milliseconds(timeoutMilliseconds)
        )
    }

    private static func startListener(_ transport: PasskeyIpcTransport, port: NWEndpoint.Port = .any) throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters, on: port)
        listener.newConnectionHandler = { connection in
            transport.accept(connection)
        }
        listener.start(queue: transport.queue)
        Thread.sleep(forTimeInterval: 0.1)
        _ = try self.port(of: listener)
        return listener
    }

    private static func stop(_ listener: NWListener, _ transport: PasskeyIpcTransport) {
        transport.stop()
        listener.cancel()
    }

    private static func port(of listener: NWListener) throws -> NWEndpoint.Port {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if let port = listener.port { return port }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw HarnessError("listener did not bind a port")
    }

    private static func requestPayload(id: String, sessionToken: String = sessionToken) -> Data {
        let request = ExternalPasskeyIpcRequest(
            id: id,
            type: "anahtar.passkey.assert",
            params: ExternalPasskeyAssertParams(
                rpId: "example.com",
                origin: "https://example.com",
                challenge: "Y2hhbGxlbmdl",
                credentialId: "Y3JlZA",
                clientDataJSON: nil
            ),
            sessionToken: sessionToken
        )
        return try! JSONEncoder().encode(request) + Data([0x0A])
    }

    private static func cancelPayload(id: String, requestID: String) -> Data {
        let request = ExternalPasskeyIpcCancelRequest(
            id: id,
            type: "anahtar.passkey.cancel",
            requestId: requestID,
            sessionToken: sessionToken
        )
        return try! JSONEncoder().encode(request) + Data([0x0A])
    }

    private static func requestPayloadWithUnknownField(id: String) -> Data {
        var object = try! JSONSerialization.jsonObject(with: Data(requestPayload(id: id).dropLast())) as! [String: Any]
        object["unexpected"] = true
        return try! JSONSerialization.data(withJSONObject: object) + Data([0x0A])
    }

    private static func successResponse(id: String) -> ExternalPasskeyIpcResponse {
        ExternalPasskeyIpcResponse(id: id, ok: true, data: nil, error: nil)
    }

    private static func decodeResponse(_ data: Data) throws -> ExternalPasskeyIpcResponse {
        guard !data.isEmpty else { throw HarnessError("server closed without response") }
        return try JSONDecoder().decode(ExternalPasskeyIpcResponse.self, from: data)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw HarnessError(message) }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
}

private final class LockedValues<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []
    var values: [Value] { lock.withLock { stored } }
    func append(_ value: Value) { lock.withLock { stored.append(value) } }
    func waitForCount(_ count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if values.count >= count { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return values.count >= count
    }
}

private final class LockedReply: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PasskeyIpcTransport.Reply?
    func set(_ reply: @escaping PasskeyIpcTransport.Reply) { lock.withLock { stored = reply } }
    func reply(_ response: ExternalPasskeyIpcResponse) { lock.withLock { stored }?(response) }
}

private struct HarnessError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class TcpClient {
    private var descriptor: Int32

    init(port: NWEndpoint.Port) throws {
        descriptor = socket(AF_INET6, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw HarnessError("could not create socket") }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = port.rawValue.bigEndian
        address.sin6_addr = in6addr_loopback
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        guard result == 0 else {
            close()
            throw HarnessError("could not connect to listener")
        }
    }

    deinit { close() }

    func close() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }

    func send(_ data: Data) throws {
        var sent = 0
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while sent < data.count {
                let written = Darwin.send(descriptor, baseAddress.advanced(by: sent), data.count - sent, 0)
                guard written > 0 else { throw HarnessError("could not write to listener") }
                sent += written
            }
        }
    }

    func readLine(timeout: TimeInterval) -> Data {
        var result = Data()
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 1024)
        while Date() < deadline {
            let count = Darwin.recv(descriptor, &buffer, buffer.count, 0)
            if count <= 0 { break }
            result.append(buffer, count: count)
            if result.last == 0x0A { break }
        }
        return result
    }
}
