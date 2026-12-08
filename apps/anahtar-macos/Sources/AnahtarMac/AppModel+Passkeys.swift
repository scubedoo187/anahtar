import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers
import AnahtarPasskeyIpcTransport
import AnahtarPasskeyApprovalLifecycle
import AnahtarGlobalShortcut
import AnahtarIdleLock
import AnahtarDiagnostics
import AnahtarEntryDestination
import AnahtarPasswordGenerator

// Passkey approval (local test and native-messaging requests) and the IPC server.
extension AppModel {
    func preparePasskeyAssertion(for passkey: PasskeyMetadata) {
        guard unlocked else { return }
        guard externalPasskeyApprovalLifecycle.activeLease == nil else {
            statusMessage = L10n.text("browser_signin.waiting")
            return
        }
        passkeyApprovalSource = "local test"
        selectedPasskeyForSign = passkey
        passkeyOrigin = "https://\(passkey.rp_id)"
        passkeyChallenge = "anahtar-local-challenge-\(UUID().uuidString)"
        showPasskeyApprovalSheet = true
    }

    func handleExternalPasskeyAssertion(
        _ request: ExternalPasskeyIpcRequest,
        reply: @escaping (ExternalPasskeyIpcResponse) -> Void
    ) {
        guard unlocked else {
            reply(externalPasskeyError(id: request.id, kind: "locked", message: "Anahtar is locked."))
            return
        }
        guard externalPasskeyApprovalLifecycle.activeLease == nil else {
            reply(externalPasskeyError(id: request.id, kind: "request_in_progress", message: "Another passkey request is awaiting approval."))
            return
        }
        guard request.type == "anahtar.passkey.assert" else {
            reply(externalPasskeyError(id: request.id, kind: "invalid_request", message: "Unsupported request type."))
            return
        }
        let candidates = passkeys.filter { passkey in
            passkey.supported
                && passkey.rp_id == request.params.rpId
                && (request.params.credentialId == nil || passkey.credential_id == request.params.credentialId)
        }
        guard candidates.count == 1, let passkey = candidates.first else {
            reply(externalPasskeyError(id: request.id, kind: "credential_not_found", message: "No matching passkey credential."))
            return
        }

        let lease: PasskeyApprovalLease
        switch externalPasskeyApprovalLifecycle.begin(requestID: request.id) {
        case let .accepted(acceptedLease):
            lease = acceptedLease
        case .requestInProgress:
            reply(externalPasskeyError(id: request.id, kind: "request_in_progress", message: "Another passkey request is awaiting approval."))
            return
        case .invalidRequestID:
            reply(externalPasskeyError(id: request.id, kind: "invalid_request", message: "Invalid passkey request ID."))
            return
        }
        let deadlineWorkItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.expireExternalPasskeyApproval(lease: lease)
            }
        }
        pendingExternalPasskeyApproval = PendingExternalPasskeyApproval(
            lease: lease,
            request: request,
            passkey: passkey,
            reply: reply,
            deadlineWorkItem: deadlineWorkItem
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.externalPasskeyApprovalTimeout, execute: deadlineWorkItem)
        passkeyApprovalSource = "native messaging host"
        selectedPasskeyForSign = passkey
        passkeyOrigin = request.params.origin
        passkeyChallenge = request.params.challenge
        showPasskeyApprovalSheet = true
        statusMessage = L10n.text("browser_signin.review")
    }

    func confirmPasskeyAssertion() {
        guard unlocked else { return }
        let externalApproval = pendingExternalPasskeyApproval
        if let externalApproval, !externalPasskeyApprovalLifecycle.isAwaiting(externalApproval.lease) {
            return
        }
        guard let passkey = externalApproval?.passkey ?? selectedPasskeyForSign else { return }
        let challenge = (externalApproval?.request.params.challenge ?? passkeyChallenge)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = (externalApproval?.request.params.origin ?? passkeyOrigin)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !challenge.isEmpty, !origin.isEmpty else {
            statusMessage = L10n.text("browser_signin.incomplete")
            return
        }
        if let externalApproval {
            guard externalPasskeyApprovalLifecycle.beginSigning(externalApproval.lease) else { return }
            externalApproval.deadlineWorkItem.cancel()
        }
        let backend = backend
        let path = vaultPath
        do {
            // Kept synchronous for the approval lifecycle, but on the backend queue so it never overlaps a write.
            let request = PasskeyAssertionFfiRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                rp_id: passkey.rp_id,
                origin: origin,
                challenge: challenge,
                credential_id: passkey.credential_id.isEmpty ? nil : passkey.credential_id,
                client_data_json: externalApproval?.request.params.clientDataJSON,
                backup_dir: nil,
                no_backup: false
            )
            let response = try backendQueue.sync { try backend.assertPasskey(request) }
            // The signature counter write is ours; don't let it look like an external change.
            vaultFingerprint = backendQueue.sync { Self.fingerprint(ofVaultAt: path) }
            statusMessage = L10n.text("browser_signin.approved")
            do {
                let listRequest = vaultRequest()
                passkeys = try backendQueue.sync { try backend.listPasskeys(listRequest) }
            } catch {
                statusMessage = L10n.text("browser_signin.approved_refresh_failed")
            }
            if let externalApproval {
                _ = completeExternalPasskeyApproval(
                    lease: externalApproval.lease,
                    response: ExternalPasskeyIpcResponse(
                        id: externalApproval.request.id,
                        ok: true,
                        data: ExternalPasskeyAssertionData(
                            credentialId: response.credential_id,
                            authenticatorData: response.authenticator_data,
                            clientDataJSON: response.client_data_json,
                            signature: response.signature,
                            userHandle: response.user_handle,
                            signatureCounter: response.signature_counter
                        ),
                        error: nil
                    )
                )
            } else {
                clearPasskeyApprovalPresentation()
            }
            diagnosticLastErrorKind = nil
        } catch {
            if let externalApproval {
                _ = completeExternalPasskeyApproval(
                    lease: externalApproval.lease,
                    response: externalPasskeyError(id: externalApproval.request.id, kind: "assertion_failed", message: error.localizedDescription)
                )
            }
            diagnosticLastErrorKind = .assertionFailed
            statusMessage = error.localizedDescription
        }
    }

    func cancelPasskeyAssertion() {
        if let externalApproval = pendingExternalPasskeyApproval {
            _ = completeExternalPasskeyApproval(
                lease: externalApproval.lease,
                response: externalPasskeyError(id: externalApproval.request.id, kind: "cancelled", message: "Passkey assertion was cancelled.")
            )
            return
        }
        clearPasskeyApprovalPresentation()
    }

    func cancelExternalPasskeyAssertionForDisconnectedPeer(requestID: String) {
        guard let externalApproval = pendingExternalPasskeyApproval,
              externalApproval.request.id == requestID,
              externalPasskeyApprovalLifecycle.isAwaiting(externalApproval.lease)
        else {
            return
        }
        _ = completeExternalPasskeyApproval(
            lease: externalApproval.lease,
            response: externalPasskeyError(id: requestID, kind: "request_disconnected", message: "The browser passkey request was disconnected.")
        )
        statusMessage = L10n.text("browser_signin.ended")
    }

    @discardableResult
    func cancelExternalPasskeyAssertionForNativeCancellation(requestID: String) -> Bool {
        guard let externalApproval = pendingExternalPasskeyApproval,
              externalApproval.request.id == requestID,
              externalPasskeyApprovalLifecycle.isAwaiting(externalApproval.lease)
        else {
            return false
        }
        return completeExternalPasskeyApproval(
            lease: externalApproval.lease,
            response: externalPasskeyError(id: requestID, kind: "cancelled", message: "Passkey assertion was cancelled.")
        )
    }

    private func expireExternalPasskeyApproval(lease: PasskeyApprovalLease) {
        guard let externalApproval = pendingExternalPasskeyApproval,
              externalApproval.lease == lease,
              externalPasskeyApprovalLifecycle.isAwaiting(lease)
        else {
            return
        }
        _ = completeExternalPasskeyApproval(
            lease: lease,
            response: externalPasskeyError(id: externalApproval.request.id, kind: "approval_timeout", message: "Passkey approval timed out.")
        )
        statusMessage = L10n.text("browser_signin.timed_out")
    }

    @discardableResult
    func completeExternalPasskeyApproval(lease: PasskeyApprovalLease, response: ExternalPasskeyIpcResponse) -> Bool {
        guard let externalApproval = pendingExternalPasskeyApproval,
              externalApproval.lease == lease,
              externalPasskeyApprovalLifecycle.finish(lease)
        else {
            return false
        }
        externalApproval.deadlineWorkItem.cancel()
        pendingExternalPasskeyApproval = nil
        clearPasskeyApprovalPresentation()
        externalApproval.reply(response)
        return true
    }

    private func clearPasskeyApprovalPresentation() {
        selectedPasskeyForSign = nil
        passkeyChallenge = ""
        passkeyOrigin = ""
        passkeyApprovalSource = "local test"
        showPasskeyApprovalSheet = false
    }

    func externalPasskeyError(id: String, kind: String, message: String) -> ExternalPasskeyIpcResponse {
        ExternalPasskeyIpcResponse(
            id: id,
            ok: false,
            data: nil,
            error: ExternalPasskeyIpcError(kind: kind, message: message)
        )
    }

    func startPasskeyIpcServer() {
        stopPasskeyIpcServer()
#if DEBUG || ANAHTAR_BROWSER_SIGNIN_PREVIEW
        do {
            let session = try PasskeyIpcSession.establish()
            let server = PasskeyIpcServer(model: self, sessionToken: session.token)
            guard server.start() else {
                session.invalidate()
                diagnosticLastErrorKind = .transportUnavailable
                statusMessage = L10n.text("error.browser_signin")
                return
            }
            passkeyIpcSession = session
            passkeyIpcServer = server
        } catch {
            diagnosticLastErrorKind = .transportUnavailable
            statusMessage = L10n.text("error.browser_signin")
        }
#endif
    }

    func stopPasskeyIpcServer(allowPendingResponses: Bool = false) {
        passkeyIpcServer?.stop(allowPendingResponses: allowPendingResponses)
        passkeyIpcServer = nil
        passkeyIpcSession?.invalidate()
        passkeyIpcSession = nil
    }
}
