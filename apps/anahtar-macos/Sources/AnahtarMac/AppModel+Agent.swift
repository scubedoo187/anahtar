import AppKit
import Foundation
import AnahtarAgentIpc

/// Command-line access (plans/cli-install-and-agent-access.md, D6–D13): the `anahtar` CLI asks
/// the unlocked app over a Unix socket and the user approves each read here.
extension AppModel {
    struct PendingAgentApproval {
        let id: UUID
        let connection: AgentConnection
        /// nil when the reference matched no single item; `unresolvedReply` then answers after approval.
        let entryID: String?
        let unresolvedReply: AgentResponse?
        let field: AgentField
        let grantKey: String?
        let alert: NSAlert
        let deadlineWorkItem: DispatchWorkItem
    }

    enum AgentDecision {
        case deny, allowOnce, allowTenMinutes, timeout, disconnected, locked
    }

    static let agentAccessKey = "AnahtarAllowCommandLineRequests"
    static let agentApprovalTimeout: TimeInterval = 120
    static let agentGrantDuration: TimeInterval = 10 * 60

    static func loadAgentAccessEnabled() -> Bool {
        UserDefaults.standard.object(forKey: agentAccessKey) as? Bool ?? true
    }

    /// `ANAHTAR_AGENT_SOCKET` lets tests use a temporary socket; the CLI reads the same variable.
    static var agentSocketPath: String {
        if let override = ProcessInfo.processInfo.environment["ANAHTAR_AGENT_SOCKET"], !override.isEmpty {
            return override
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Anahtar/agent.sock").path
    }

    /// While the setting is off the socket does not exist; this marker lets the CLI say "disabled" instead of "locked".
    static var agentDisabledMarkerPath: String { agentSocketPath + ".disabled" }

    func setAgentAccessEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.agentAccessKey)
        agentAccessEnabled = enabled
        syncAgentDisabledMarker()
        if enabled {
            startAgentServer()
        } else {
            stopAgentServer()
        }
    }

    func syncAgentDisabledMarker() {
        let path = Self.agentDisabledMarkerPath
        if agentAccessEnabled {
            try? FileManager.default.removeItem(atPath: path)
        } else {
            let directory = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            FileManager.default.createFile(atPath: path, contents: Data(), attributes: [.posixPermissions: 0o600])
        }
    }

    func startAgentServer() {
        guard unlocked, agentAccessEnabled, agentServer == nil else { return }
        let server = AgentSocketServer(path: Self.agentSocketPath) { [weak self] result, connection in
            Task { @MainActor [weak self] in
                guard let self else {
                    connection.reply(.failure(.locked, "Anahtar is not available."))
                    return
                }
                switch result {
                case let .success(request): self.handleAgentRequest(request, connection: connection)
                case let .failure(response): connection.reply(response)
                }
            }
        }
        do {
            try server.start()
            agentServer = server
        } catch {
            statusMessage = L10n.text("agent.unavailable")
        }
    }

    /// Called on lock, quit, and when the setting is turned off.
    func stopAgentServer() {
        if let pending = pendingAgentApproval {
            finishAgentApproval(pending.id, decision: .locked)
        }
        agentGrants.clear()
        agentServer?.stop()
        agentServer = nil
    }

    func handleAgentRequest(_ request: AgentRequest, connection: AgentConnection) {
        guard unlocked else { return connection.reply(.failure(.locked, "Anahtar is locked.")) }
        guard agentAccessEnabled else {
            return connection.reply(.failure(.disabled, "Command-line requests are turned off in Anahtar settings."))
        }
        switch request.op {
        case "status":
            connection.reply(.status(unlocked: true, vault: URL(fileURLWithPath: vaultPath).lastPathComponent))
        case "read":
            handleAgentRead(request, connection: connection)
        default:
            connection.reply(.failure(.bad_request, "Unknown operation."))
        }
    }

    private func handleAgentRead(_ request: AgentRequest, connection: AgentConnection) {
        guard let rawRef = request.ref, let ref = AgentSecretRef.parse(rawRef) else {
            return connection.reply(.failure(.bad_request, "Invalid reference. Use anahtar://<folder>/<title>/<field> or anahtar://<id>/<field>."))
        }
        let byID = if case .id = ref.target { true } else { false }
        // Whether an item or field exists is vault content too: say so only after approval.
        var entryID: String?
        var unresolvedReply: AgentResponse?
        switch AgentEntryResolver.resolve(ref.target, in: agentEntryRecords(includeRecycleBin: byID)) {
        case let .found(id):
            entryID = id
        case .notFound:
            unresolvedReply = .failure(.not_found, "No item matches \(rawRef).")
        case let .ambiguous(candidates):
            unresolvedReply = .failure(.ambiguous, "More than one item matches; use an id.", candidates: candidates)
        }

        let chain = connection.peerPID.map { AgentPeer.processChain(pid: $0) } ?? []
        let program = AgentPeer.requestingProgram(chain)
        let grantKey = entryID.map { AgentGrantStore.key(entryID: $0, field: ref.field, program: program?.path ?? "unknown") }
        if let entryID, let grantKey, agentGrants.isGranted(grantKey) {
            return fetchAgentValue(entryID: entryID, field: ref.field, connection: connection)
        }
        guard pendingAgentApproval == nil else {
            return connection.reply(.failure(.busy, "Another request is waiting for approval in Anahtar."))
        }
        presentAgentApproval(
            connection: connection,
            entryID: entryID,
            unresolvedReply: unresolvedReply,
            rawRef: rawRef,
            field: ref.field,
            grantKey: grantKey,
            chain: chain,
            program: program
        )
    }

    private func agentEntryRecords(includeRecycleBin: Bool) -> [AgentEntryRecord] {
        entries.compactMap { entry in
            let group = normalizeGroupPath(entry.group_path)
            if !includeRecycleBin, let bin = recycleBinPath, group == bin || group.hasPrefix(bin + "/") {
                return nil
            }
            return AgentEntryRecord(id: entry.id, groupPath: group, title: entry.title ?? "")
        }
    }

    private func presentAgentApproval(
        connection: AgentConnection,
        entryID: String?,
        unresolvedReply: AgentResponse?,
        rawRef: String,
        field: AgentField,
        grantKey: String?,
        chain: [AgentProcess],
        program: AgentProcess?
    ) {
        let entry = entryID.flatMap { id in entries.first { $0.id == id } }
        let folder = entry.map { normalizeGroupPath($0.group_path) } ?? ""
        let title = entry?.title ?? ""
        let itemText = entry == nil
            ? L10n.format("agent.unmatched_item", rawRef)
            : (folder.isEmpty ? title : "\(title) (\(folder))")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.format("agent.approval_title", program?.displayName ?? L10n.text("agent.unknown_program"))
        alert.informativeText = L10n.format(
            "agent.approval_message",
            itemText,
            agentFieldLabel(field),
            chain.isEmpty ? L10n.text("agent.unknown_program") : AgentPeer.displayChain(chain),
            program?.path ?? L10n.text("agent.unknown_program")
        )
        // Deny comes first and answers Escape; no button takes Return, so stray typing cannot approve.
        alert.addButton(withTitle: L10n.text("agent.deny")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.text("agent.allow_once")).keyEquivalent = ""
        alert.addButton(withTitle: L10n.text("agent.allow_ten_minutes"))

        let id = UUID()
        let deadline = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.finishAgentApproval(id, decision: .timeout) }
        }
        pendingAgentApproval = PendingAgentApproval(
            id: id,
            connection: connection,
            entryID: entryID,
            unresolvedReply: unresolvedReply,
            field: field,
            grantKey: grantKey,
            alert: alert,
            deadlineWorkItem: deadline
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.agentApprovalTimeout, execute: deadline)
        connection.onDisconnect { [weak self] in
            Task { @MainActor [weak self] in self?.finishAgentApproval(id, decision: .disconnected) }
        }

        bringAnahtarToFront()
        let complete: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            let decision: AgentDecision = switch response {
            case .alertSecondButtonReturn: .allowOnce
            case .alertThirdButtonReturn: .allowTenMinutes
            case .abort: .timeout // already finished by whoever aborted; ignored below
            default: .deny
            }
            self?.finishAgentApproval(id, decision: decision)
        }
        if var host = DetailWindowRegistry.mainWindow, host.isVisible {
            while let sheet = host.attachedSheet { host = sheet }
            alert.beginSheetModal(for: host) { response in
                Task { @MainActor in complete(response) }
            }
        } else {
            // No main window (e.g. closed to the menu bar): fall back to a modal alert.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.pendingAgentApproval?.id == id else { return }
                    complete(alert.runModal())
                }
            }
        }
    }

    func finishAgentApproval(_ id: UUID, decision: AgentDecision) {
        guard let pending = pendingAgentApproval, pending.id == id else { return }
        pendingAgentApproval = nil
        pending.deadlineWorkItem.cancel()
        dismissAgentAlert(pending.alert)
        let connection = pending.connection
        switch decision {
        case .deny:
            connection.reply(.failure(.denied, "The request was denied in Anahtar."))
        case .timeout:
            connection.reply(.failure(.denied, "No one answered the request in Anahtar.", reason: "timeout"))
        case .disconnected:
            break
        case .locked:
            connection.reply(.failure(.locked, "Anahtar was locked before approval."))
        case .allowOnce, .allowTenMinutes:
            guard let entryID = pending.entryID else {
                return connection.reply(pending.unresolvedReply ?? .failure(.not_found, "No item matches."))
            }
            if decision == .allowTenMinutes, let grantKey = pending.grantKey {
                agentGrants.grant(grantKey, until: Date().addingTimeInterval(Self.agentGrantDuration))
            }
            fetchAgentValue(entryID: entryID, field: pending.field, connection: connection)
        }
    }

    private func dismissAgentAlert(_ alert: NSAlert) {
        let window = alert.window
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .abort)
        } else if NSApp.modalWindow === window {
            NSApp.abortModal()
        }
    }

    /// Secrets go only to the connection: never to status messages, toasts, or diagnostics.
    private func fetchAgentValue(entryID: String, field: AgentField, connection: AgentConnection) {
        let reply: @Sendable (String?) -> Void = { value in
            guard let value, !value.isEmpty else {
                return connection.reply(.failure(.not_found, "The item has no \(field.rawValue)."))
            }
            connection.reply(.value(value, entryID: entryID, field: field))
        }
        let cached = entryDetails[entryID]
        switch field {
        case .username: return reply(cached?.username)
        case .url: return reply(cached?.url)
        case .notes: return reply(cached?.notes)
        case .password, .totp: break
        }
        let backend = backend
        let path = vaultPath
        let password = currentPasswordForSession()
        let keyFile = optionalKeyFilePath()
        backendQueue.async {
            do {
                if field == .totp {
                    let code = try backend.totpCode(TotpRequest(path: path, password: password, key_file: keyFile, selector_kind: "id", selector_value: entryID))
                    connection.reply(.value(code.code, entryID: entryID, field: field))
                } else {
                    let detail = try backend.showEntry(ShowEntryRequest(path: path, password: password, key_file: keyFile, selector_kind: "id", selector_value: entryID, reveal_password: true))
                    reply(detail.password)
                }
            } catch {
                connection.reply(.failure(.not_found, "Anahtar could not read the item."))
            }
        }
    }

    private func agentFieldLabel(_ field: AgentField) -> String {
        switch field {
        case .password: L10n.text("copy.password")
        case .username: L10n.text("copy.username")
        case .url: L10n.text("copy.website")
        case .notes: L10n.text("copy.notes")
        case .totp: L10n.text("copy.verification_code")
        }
    }
}
