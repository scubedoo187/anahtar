import Foundation
import Network
import Security
import AnahtarPasskeyIpcTransport

/// Owns the owner-only per-unlock descriptor. The transport intentionally does not
/// know where session tokens are persisted.
struct PasskeyIpcSession {
    private struct Descriptor: Codable {
        let version: Int
        let token: String
    }

    private static let descriptorVersion = 1
    private static let descriptorFileName = "passkey-session.json"

    let token: String
    private let descriptorURL: URL

    static func establish() throws -> PasskeyIpcSession {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: "Anahtar.PasskeyIPC", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Could not create the passkey IPC session."])
        }
        let token = Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let descriptorURL = sessionDescriptorURL()
        let directoryURL = descriptorURL.deletingLastPathComponent()
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
            let descriptor = try JSONEncoder().encode(Descriptor(version: descriptorVersion, token: token))
            try descriptor.write(to: descriptorURL, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: descriptorURL.path)
            return PasskeyIpcSession(token: token, descriptorURL: descriptorURL)
        } catch {
            try? manager.removeItem(at: descriptorURL)
            throw error
        }
    }

    func invalidate() {
        try? FileManager.default.removeItem(at: descriptorURL)
    }

    private static func sessionDescriptorURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["ANAHTAR_PASSKEY_SESSION_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return applicationSupport
            .appendingPathComponent("Anahtar", isDirectory: true)
            .appendingPathComponent(descriptorFileName, isDirectory: false)
    }
}

/// AppModel binding around the testable local transport. Production limits remain
/// fixed in `PasskeyIpcTransportLimits.production`.
final class PasskeyIpcServer {
    private weak var model: AppModel?
    private let transport: PasskeyIpcTransport
    private var listener: NWListener?
    private let port: NWEndpoint.Port = 47683

    init(model: AppModel, sessionToken: String) {
        self.model = model
        transport = PasskeyIpcTransport(
            sessionToken: sessionToken,
            requestHandler: { [weak model] request, reply, isConnectionLive in
                Task { @MainActor [weak model] in
                    guard isConnectionLive() else { return }
                    guard let model else {
                        reply(
                            ExternalPasskeyIpcResponse(
                                id: request.id,
                                ok: false,
                                data: nil,
                                error: ExternalPasskeyIpcError(kind: "app_unavailable", message: "Anahtar app is unavailable.")
                            )
                        )
                        return
                    }
                    model.handleExternalPasskeyAssertion(request, reply: reply)
                }
            },
            cancelHandler: { [weak model] request, reply, isConnectionLive in
                Task { @MainActor [weak model] in
                    guard isConnectionLive() else { return }
                    guard let model else {
                        reply(
                            ExternalPasskeyIpcResponse(
                                id: request.id,
                                ok: false,
                                data: nil,
                                error: ExternalPasskeyIpcError(kind: "app_unavailable", message: "Anahtar app is unavailable.")
                            )
                        )
                        return
                    }
                    if model.cancelExternalPasskeyAssertionForNativeCancellation(requestID: request.requestId) {
                        reply(ExternalPasskeyIpcResponse(id: request.id, ok: true, data: nil, error: nil))
                    } else {
                        reply(
                            ExternalPasskeyIpcResponse(
                                id: request.id,
                                ok: false,
                                data: nil,
                                error: ExternalPasskeyIpcError(kind: "request_not_cancellable", message: "Passkey request is no longer awaiting approval.")
                            )
                        )
                    }
                }
            },
            disconnectHandler: { [weak model] requestID in
                Task { @MainActor [weak model] in
                    model?.cancelExternalPasskeyAssertionForDisconnectedPeer(requestID: requestID)
                }
            }
        )
    }

    var isRunning: Bool {
        listener != nil
    }

    @discardableResult
    func start() -> Bool {
        guard listener == nil else { return true }
        do {
            let parameters = NWParameters.tcp
            parameters.acceptLocalOnly = true
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: port)
            let transport = transport
            listener.newConnectionHandler = { connection in
                transport.accept(connection)
            }
            listener.stateUpdateHandler = { state in
                if case .failed = state {
                    print("Anahtar passkey IPC listener failed.")
                }
            }
            listener.start(queue: transport.queue)
            self.listener = listener
            return true
        } catch {
            print("Anahtar passkey IPC listener could not start.")
            return false
        }
    }

    func stop(allowPendingResponses: Bool = false) {
        // The app releases this server immediately after lock. Retain the transport
        // for the bounded response-drain interval so an already queued `locked`
        // reply is not lost when the listener is removed.
        if allowPendingResponses {
            let transport = transport
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(6)) {
                _ = transport
            }
        }
        transport.stop(allowPendingResponses: allowPendingResponses)
        listener?.cancel()
        listener = nil
    }
}
