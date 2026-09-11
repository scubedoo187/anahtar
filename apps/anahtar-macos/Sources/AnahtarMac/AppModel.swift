import AppKit
import Foundation
import UniformTypeIdentifiers
import AnahtarPasskeyIpcTransport
import AnahtarPasskeyApprovalLifecycle
import AnahtarGlobalShortcut
import AnahtarIdleLock
import AnahtarDiagnostics
import AnahtarEntryDestination
import AnahtarPasswordGenerator

struct RecentVault: Codable, Identifiable, Hashable {
    var id: String { path }
    let path: String
    let keyFilePath: String?

    var displayName: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    var locationName: String {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        if parent.pathComponents.contains("com~apple~CloudDocs") {
            return L10n.text("location.icloud_drive")
        }
        return parent.lastPathComponent
    }
}

enum GroupSelection: Hashable {
    case allEntries
    case group(String)
}

private enum GlobalShortcutAppError: LocalizedError {
    case handlerUnavailable

    var errorDescription: String? {
        L10n.text("error.shortcut_unavailable")
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var statusMessage = L10n.text("status.ready") {
        didSet {
            if statusMessage != oldValue {
                showToast(statusMessage)
            }
        }
    }
    @Published var toastMessage: String? = nil
    @Published var vaultPath = ""
    @Published var keyFilePath = ""
    @Published var masterPassword = ""
    @Published var unlockPasswordFocusRequest = 0
    @Published var recentVaults: [RecentVault] = []
    @Published var unlocked = false
    @Published var selectedGroupSelection = GroupSelection.allEntries
    var selectedGroup: String? {
        get {
            if case let .group(path) = selectedGroupSelection {
                return path
            }
            return nil
        }
        set {
            selectedGroupSelection = newValue.map(GroupSelection.group) ?? .allEntries
        }
    }
    @Published var focusedEntryID: String? = nil
    @Published var selectedEntryID: String? = nil {
        didSet {
            if selectedEntryID != oldValue {
                loadSelectedDetail(revealPassword: false)
            }
        }
    }
    @Published var entries: [EntrySummary] = []
    @Published var visibleEntries: [EntrySummary] = []
    @Published var groups: [GroupSummary] = []
    @Published var passkeys: [PasskeyMetadata] = []
    @Published var selectedDetail: EntryDetail? = nil
    @Published var detailRevealed = false
    @Published var selectedPasskeyForSign: PasskeyMetadata?
    @Published var passkeyChallenge = ""
    @Published var passkeyOrigin = ""
    @Published var passkeyApprovalSource = "local test"
    @Published var showPasskeyApprovalSheet = false
    @Published var showAddEntrySheet = false
    @Published var showEditEntrySheet = false
    @Published var showCreateVaultSheet = false
    @Published var newVaultPath = ""
    @Published var newVaultPassword = ""
    @Published var newVaultPasswordConfirmation = ""
    @Published var newVaultError: String?
    @Published var newVaultPasswordDraft = PasswordDraftState()
    @Published var newVaultConfirmationWasEdited = false
    @Published var newVaultUsedGenerator = false
    @Published var newVaultRecoveryAcknowledged = false
    @Published var searchQuery = ""
    @Published var searchFocusRequest = 0
    @Published var detailFocusRequest = 0
    @Published var newEntryGroup = "General/Web"
    @Published var newEntryTitle = ""
    @Published var newEntryError: String?
    @Published var newEntryUsername = ""
    @Published var newEntryPassword = ""
    @Published var newEntryPasswordDraft = PasswordDraftState()
    @Published var newEntryPasswordGeneratorOptions = PasswordGeneratorOptions.defaults
    @Published var newEntryURL = ""
    @Published var newEntryNotes = ""
    @Published var editEntryGroup = ""
    @Published var editEntryTitle = ""
    @Published var editEntryUsername = ""
    @Published var editEntryPassword = ""
    @Published var editEntryPasswordDraft = PasswordDraftState()
    @Published var editEntryPasswordGeneratorOptions = PasswordGeneratorOptions.defaults
    @Published var editEntryURL = ""
    @Published var editEntryNotes = ""
    @Published var auditFindings: [AuditFinding] = []
    @Published var showAuditWindow = false
    @Published private(set) var appLanguage = AppLanguagePreferences.load()
    @Published private(set) var globalShortcut = GlobalShortcutPreferences.load()
    @Published private(set) var globalShortcutError: String?
    @Published private(set) var idleLockStatus: String?
    @Published private(set) var autoLockInterval = SecurityIntervalPreferences.loadAutoLock()
    @Published private(set) var clipboardClearInterval = SecurityIntervalPreferences.loadClipboardClear()
    @Published private(set) var minimizeAfterPasswordCopy = SecurityIntervalPreferences.loadMinimizeAfterPasswordCopy()
    @Published private(set) var passwordGeneratorOptions = PasswordGeneratorPreferences.load()

    private static let trashGroupPath = "Trash"
    private static let recentVaultsKey = "AnahtarRecentVaults"
    private static var browserSignInPreviewEnabled: Bool {
#if DEBUG || ANAHTAR_BROWSER_SIGNIN_PREVIEW
        true
#else
        false
#endif
    }
    private let backend = BackendBridge()
    private var sessionPassword = ""
    private var diagnosticLastErrorKind: DiagnosticErrorKind?
    private var toastDismissTask: Task<Void, Never>?
    private struct PendingExternalPasskeyApproval {
        let lease: PasskeyApprovalLease
        let request: ExternalPasskeyIpcRequest
        let passkey: PasskeyMetadata
        let reply: (ExternalPasskeyIpcResponse) -> Void
        let deadlineWorkItem: DispatchWorkItem
    }

    private static var debugIdleLockPolicy: IdleLockPolicy? {
#if DEBUG
        if let rawSeconds = ProcessInfo.processInfo.environment["ANAHTAR_IDLE_LOCK_TIMEOUT_SECONDS"],
           let seconds = TimeInterval(rawSeconds),
           (1...300).contains(seconds) {
            return IdleLockPolicy(timeoutSeconds: seconds)
        }
#endif
        return nil
    }

    private var effectiveIdleLockPolicy: IdleLockPolicy? {
        if let debugPolicy = Self.debugIdleLockPolicy {
            return debugPolicy
        }
        return autoLockInterval.seconds.map(IdleLockPolicy.init(timeoutSeconds:))
    }

    private static var externalPasskeyApprovalTimeout: DispatchTimeInterval {
#if DEBUG
        if let rawSeconds = ProcessInfo.processInfo.environment["ANAHTAR_PASSKEY_APPROVAL_TIMEOUT_SECONDS"],
           let seconds = Int(rawSeconds),
           (1...300).contains(seconds) {
            return .seconds(seconds)
        }
#endif
        return .seconds(5 * 60)
    }
    private var passkeyIpcServer: PasskeyIpcServer?
    private var globalShortcutManager: GlobalShortcutManager?
    private var idleLockTimer: Timer?
    private var idleLockSessionStartedAt: TimeInterval?
    private var passkeyIpcSession: PasskeyIpcSession?
    private var externalPasskeyApprovalLifecycle = PasskeyApprovalLifecycle()
    private var pendingExternalPasskeyApproval: PendingExternalPasskeyApproval?

    init() {
        loadRecentVaults()
        configureGlobalShortcut()
        if let recent = recentVaults.first {
            vaultPath = recent.path
            keyFilePath = recent.keyFilePath ?? ""
            statusMessage = L10n.text("status.recent_selected")
        }
    }
    func setAppLanguage(_ language: AppLanguage) {
        AppLanguagePreferences.save(language)
        appLanguage = language
        statusMessage = L10n.text("status.language_changed")
        if unlocked {
            updateIdleLockState()
        }
    }

    func setGlobalShortcut(_ shortcut: GlobalShortcut) throws {
        guard let globalShortcutManager else {
            throw GlobalShortcutAppError.handlerUnavailable
        }
        try globalShortcutManager.register(shortcut)
        GlobalShortcutPreferences.save(shortcut)
        globalShortcut = shortcut
        globalShortcutError = nil
    }

    private func configureGlobalShortcut() {
        do {
            let manager = try GlobalShortcutManager()
            manager.onHotKey = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.bringAnahtarToFront()
                }
            }
            try manager.register(globalShortcut)
            globalShortcutManager = manager
            globalShortcutError = nil
        } catch {
            globalShortcutError = L10n.text("settings.shortcut_error")
            diagnosticLastErrorKind = .shortcutUnavailable
        }
    }

    func copyDiagnostics() {
#if arch(arm64)
        let architecture = "arm64"
#elseif arch(x86_64)
        let architecture = "x86_64"
#else
        let architecture = "unknown"
#endif
        let snapshot = DiagnosticsSnapshot(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            buildVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
            platform: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: architecture,
            sessionState: unlocked ? .unlocked : .locked,
            passkeyTransportState: passkeyIpcServer == nil ? .inactive : .developmentLoopback,
            lastErrorKind: diagnosticLastErrorKind,
            features: DiagnosticFeatures(
                passkeys: Self.browserSignInPreviewEnabled,
                chromeWebAuthnProxy: Self.browserSignInPreviewEnabled,
                productionXpc: false,
                signedDistribution: false
            )
        )
        do {
            let encoded = try snapshot.encoded()
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(encoded, forType: .string)
            statusMessage = L10n.text("status.support_copied")
        } catch {
            statusMessage = L10n.text("status.support_failed")
        }
    }

    private func bringAnahtarToFront() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        let candidates = NSApp.windows.filter { !($0 is NSPanel) }
        let target = candidates.first(where: { $0.isMainWindow })
            ?? candidates.first(where: { $0.isKeyWindow })
            ?? candidates.first
        target?.deminiaturize(nil)
        target?.makeKeyAndOrderFront(nil)
    }

    func setAutoLockInterval(_ interval: AutoLockInterval) {
        SecurityIntervalPreferences.saveAutoLock(interval)
        autoLockInterval = interval
        if unlocked {
            startIdleLockMonitor()
        }
    }

    func setClipboardClearInterval(_ interval: ClipboardClearInterval) {
        SecurityIntervalPreferences.saveClipboardClear(interval)
        clipboardClearInterval = interval
        guard ownedClipboardValue != nil else { return }
        clipboardClearTimer?.invalidate()
        clipboardClearTimer = nil
        if let seconds = interval.seconds {
            scheduleClipboardClear(after: seconds)
        } else {
            ownedClipboardValue = nil
        }
    }

    func setMinimizeAfterPasswordCopy(_ enabled: Bool) {
        SecurityIntervalPreferences.saveMinimizeAfterPasswordCopy(enabled)
        minimizeAfterPasswordCopy = enabled
    }

    func setPasswordGeneratorOptions(_ options: PasswordGeneratorOptions) {
        guard options.isValidForUI else { return }
        PasswordGeneratorPreferences.save(options)
        passwordGeneratorOptions = options
    }

    func setNewEntryPasswordGeneratorOptions(_ options: PasswordGeneratorOptions) {
        guard options.isValidForUI else { return }
        newEntryPasswordGeneratorOptions = options
    }

    func setEditEntryPasswordGeneratorOptions(_ options: PasswordGeneratorOptions) {
        guard options.isValidForUI else { return }
        editEntryPasswordGeneratorOptions = options
    }

    func noteNewEntryPasswordEdited(_ value: String) {
        newEntryPassword = value
        newEntryPasswordDraft.userEdited(hasValue: !value.isEmpty)
    }

    func noteEditEntryPasswordEdited(_ value: String) {
        editEntryPassword = value
        editEntryPasswordDraft.userEdited(hasValue: !value.isEmpty)
    }

    func noteNewVaultPasswordEdited(_ value: String) {
        newVaultPassword = value
        newVaultPasswordDraft.userEdited(hasValue: !value.isEmpty)
        newVaultRecoveryAcknowledged = false
    }

    func noteNewVaultPasswordConfirmationEdited(_ value: String) {
        newVaultPasswordConfirmation = value
        newVaultConfirmationWasEdited = !value.isEmpty
        newVaultRecoveryAcknowledged = false
    }

    func generateNewEntryPassword() {
        guard confirmPasswordReplacementIfNeeded(newEntryPasswordDraft) else { return }
        generatePassword(options: newEntryPasswordGeneratorOptions) { [weak self] generated, options in
            self?.newEntryPassword = generated
            self?.newEntryPasswordDraft.generated(with: options)
        } onFailure: { [weak self] message in
            self?.newEntryPasswordDraft.failed(with: message)
        }
    }

    func generateEditEntryPassword() {
        guard confirmPasswordReplacementIfNeeded(editEntryPasswordDraft) else { return }
        generatePassword(options: editEntryPasswordGeneratorOptions) { [weak self] generated, options in
            self?.editEntryPassword = generated
            self?.editEntryPasswordDraft.generated(with: options)
        } onFailure: { [weak self] message in
            self?.editEntryPasswordDraft.failed(with: message)
        }
    }

    func generateNewVaultPassword() {
        let needsReplacementConfirmation = newVaultPasswordDraft.requiresReplacementConfirmation
            || newVaultConfirmationWasEdited
        if needsReplacementConfirmation, !confirm(
            title: L10n.text("password.replace_title"),
            message: L10n.text("password.replace_message")
        ) {
            return
        }
        generatePassword(options: passwordGeneratorOptions) { [weak self] generated, options in
            guard let self else { return }
            self.newVaultPassword = generated
            self.newVaultPasswordConfirmation = generated
            self.newVaultPasswordDraft.generated(with: options)
            self.newVaultConfirmationWasEdited = false
            self.newVaultUsedGenerator = true
            self.newVaultRecoveryAcknowledged = false
        } onFailure: { [weak self] message in
            self?.newVaultPasswordDraft.failed(with: message)
        }
    }

    func copyNewEntryPasswordCandidate() {
        copyDraftPassword(newEntryPassword)
    }

    func copyEditEntryPasswordCandidate() {
        copyDraftPassword(editEntryPassword)
    }

    func copyNewVaultPasswordCandidate() {
        copyDraftPassword(newVaultPassword)
    }

    private func copyDraftPassword(_ value: String) {
        guard !value.isEmpty else { return }
        copyWithOwnedClear(value, label: L10n.text("copy.password"))
    }

    private func generatePassword(
        options: PasswordGeneratorOptions,
        onSuccess: (String, PasswordGeneratorOptions) -> Void,
        onFailure: (String) -> Void
    ) {
        do {
            let generated = try backend.generatePassword(PasswordGeneratorFfiRequest(
                length: options.length,
                include_digits: options.includeDigits,
                include_symbols: options.includeSymbols,
                exclude_ambiguous: options.excludeAmbiguous
            ))
            onSuccess(generated.password, options)
        } catch {
            onFailure(error.localizedDescription)
        }
    }

    private func confirmPasswordReplacementIfNeeded(_ draft: PasswordDraftState) -> Bool {
        guard draft.requiresReplacementConfirmation else { return true }
        return confirm(
            title: L10n.text("password.replace_title"),
            message: L10n.text("password.replace_message")
        )
    }

    private func startIdleLockMonitor() {
        stopIdleLockMonitor()
        guard effectiveIdleLockPolicy != nil else {
            idleLockStatus = L10n.text("status.auto_lock_off")
            return
        }
        idleLockSessionStartedAt = ProcessInfo.processInfo.systemUptime
        updateIdleLockState()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateIdleLockState()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleLockTimer = timer
    }

    private func stopIdleLockMonitor() {
        idleLockTimer?.invalidate()
        idleLockTimer = nil
        idleLockSessionStartedAt = nil
        idleLockStatus = nil
    }

    private func updateIdleLockState() {
        guard unlocked, let idleLockSessionStartedAt else {
            stopIdleLockMonitor()
            return
        }
        let sessionAge = max(0, ProcessInfo.processInfo.systemUptime - idleLockSessionStartedAt)
        let systemIdle = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: .null
        )
        guard let policy = effectiveIdleLockPolicy else {
            idleLockStatus = L10n.text("status.auto_lock_off")
            return
        }
        if policy.shouldLock(systemIdleSeconds: systemIdle, unlockedSessionAge: sessionAge) {
            lockVault(automatic: true)
            return
        }
        let remaining = Int(ceil(policy.remainingSeconds(
            systemIdleSeconds: systemIdle,
            unlockedSessionAge: sessionAge
        )))
        idleLockStatus = L10n.format("status.auto_lock_countdown", remaining / 60, remaining % 60)
    }

    private var clipboardClearTimer: Timer?
    private var ownedClipboardValue: String?

    var filteredEntries: [EntrySummary] {
        visibleEntries.filter { entry in
            guard let selectedGroup else { return true }
            let entryPath = normalizeGroupPath(entry.group_path)
            return entryPath == selectedGroup || entryPath.hasPrefix("\(selectedGroup)/")
        }
    }

    var selectedEntryPasskeys: [PasskeyMetadata] {
        guard let selectedEntryID else { return [] }
        return passkeys.filter { $0.entry_id == selectedEntryID }
    }

    var availableEntryGroupPaths: [String] {
        EntryDestinationPolicy.availablePaths(
            groups.map(\.path),
            rootPath: rootGroupPath
        )
    }

    var canSaveNewEntry: Bool {
        !newEntryTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && availableEntryGroupPaths.contains(newEntryGroup)
    }


    private func showToast(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        toastDismissTask?.cancel()
        toastMessage = trimmed
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self?.toastMessage == trimmed {
                    self?.toastMessage = nil
                }
            }
        }
    }

    func refreshBackendStatus() {
        do {
            let status = try backend.backendStatus()
            _ = status
            statusMessage = L10n.text("status.ready")
        } catch {
            diagnosticLastErrorKind = .backendUnavailable
            statusMessage = error.localizedDescription
        }
    }


    func prepareAddEntry() {
        let availableGroups = availableEntryGroupPaths
        guard !availableGroups.isEmpty else {
            statusMessage = L10n.text("items.no_folder")
            return
        }
        guard let destination = EntryDestinationPolicy.preferredPath(
            selectedPath: selectedGroup,
            availablePaths: availableGroups
        ) else {
            statusMessage = L10n.text("items.no_folder")
            return
        }
        newEntryGroup = destination
        newEntryTitle = ""
        newEntryUsername = ""
        newEntryPassword = ""
        newEntryURL = ""
        newEntryNotes = ""
        newEntryError = nil
        newEntryPasswordDraft.clear()
        newEntryPasswordGeneratorOptions = passwordGeneratorOptions
        showAddEntrySheet = true
    }

    func saveNewEntry() {
        guard unlocked else { return }
        let title = newEntryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = newEntryGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, availableEntryGroupPaths.contains(group) else {
            newEntryError = L10n.text("items.validation")
            return
        }
        newEntryError = nil
        do {
            let report = try backend.addEntry(AddEntryFfiRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                entry: AddEntryInput(
                    group_path: group,
                    title: title,
                    username: emptyToNil(newEntryUsername),
                    password: newEntryPassword.isEmpty ? nil : newEntryPassword,
                    url: emptyToNil(newEntryURL),
                    notes: emptyToNil(newEntryNotes),
                    password_generator_options: newEntryPasswordDraft.generatedOptions.map(passwordGeneratorFfiOptions)
                ),
                backup_dir: nil,
                no_backup: true
            ))
            showAddEntrySheet = false
            clearNewEntryDraft()
            refreshAfterWrite(selecting: report.changed_entry_id)
            statusMessage = writeStatus(report)
        } catch {
            newEntryError = error.localizedDescription
            statusMessage = error.localizedDescription
        }
    }

    func cancelAddEntry() {
        showAddEntrySheet = false
        clearNewEntryDraft()
    }

    private func clearNewEntryDraft() {
        newEntryGroup = ""
        newEntryTitle = ""
        newEntryUsername = ""
        newEntryPassword = ""
        newEntryURL = ""
        newEntryNotes = ""
        newEntryError = nil
        newEntryPasswordDraft.clear()
        newEntryPasswordGeneratorOptions = .defaults
    }

    func deleteSelectedEntry() {
        guard unlocked, let selectedEntryID else { return }
        guard confirm(
            title: L10n.text("items.trash_title"),
            message: L10n.text("items.trash_message")
        ) else { return }
        do {
            try ensureTrashGroupExists()
            let report = try backend.moveEntry(MoveEntryFfiRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                entry_id: selectedEntryID,
                group_path: Self.trashGroupPath,
                backup_dir: nil,
                no_backup: true
            ))
            refreshAfterWrite(selecting: nil)
            statusMessage = "\(L10n.text("items.moved_to_trash")) \(writeStatus(report))"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func addGroupPrompt() {
        guard unlocked, let value = prompt(
            title: L10n.text("folders.new_title"),
            message: L10n.text("folders.new_message"),
            defaultValue: ""
        ) else { return }
        guard !value.contains("/") else {
            statusMessage = L10n.text("folders.invalid_name")
            return
        }
        let groupPath = selectedGroup.map { "\($0)/\(value)" } ?? value
        do {
            let report = try backend.addGroup(GroupFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), group_path: groupPath, backup_dir: nil, no_backup: false))
            refreshAfterWrite(selecting: nil)
            selectedGroup = groupPath
            statusMessage = writeStatus(report)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func renameSelectedGroupPrompt() {
        guard unlocked, let selectedGroup, let value = prompt(
            title: L10n.text("folders.rename_title"),
            message: L10n.text("folders.rename_message"),
            defaultValue: selectedGroup.split(separator: "/").last.map(String.init) ?? selectedGroup
        ) else { return }
        guard !value.contains("/") else {
            statusMessage = L10n.text("folders.invalid_name")
            return
        }
        do {
            let report = try backend.renameGroup(RenameGroupFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), group_path: selectedGroup, new_name: value, backup_dir: nil, no_backup: false))
            refreshAfterWrite(selecting: nil)
            statusMessage = writeStatus(report)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func deleteSelectedGroup() {
        guard unlocked, let selectedGroup else { return }
        guard confirm(
            title: L10n.text("folders.delete_title"),
            message: L10n.format("folders.delete_message", selectedGroup)
        ) else { return }
        do {
            let report = try backend.deleteGroup(GroupFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), group_path: selectedGroup, backup_dir: nil, no_backup: false))
            self.selectedGroup = nil
            refreshAfterWrite(selecting: nil)
            statusMessage = writeStatus(report)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func runAudit() {
        guard unlocked else { return }
        do {
            let report = try backend.auditVault(vaultRequest())
            auditFindings = report.findings
            showAuditWindow = true
            statusMessage = report.findings.isEmpty
                ? L10n.text("security.summary.none")
                : L10n.format("security.summary.count", report.findings.count)
        } catch {
            statusMessage = error.localizedDescription
        }
    }


    private func ensureTrashGroupExists() throws {
        let trashPath = normalizeGroupPath(Self.trashGroupPath)
        if groups.contains(where: { normalizeGroupPath($0.path) == trashPath }) {
            return
        }
        _ = try backend.addGroup(GroupFfiRequest(
            path: vaultPath,
            password: currentPasswordForSession(),
            key_file: optionalKeyFilePath(),
            group_path: Self.trashGroupPath,
            backup_dir: nil,
            no_backup: true
        ))
        groups = try backend.listGroups(vaultRequest())
    }

    private func refreshAfterWrite(selecting entryID: String?) {
        do {
            let snapshot = try backend.unlockSnapshot(vaultRequest())
            entries = snapshot.entries
            visibleEntries = snapshot.entries
            groups = snapshot.groups
            passkeys = snapshot.passkeys
            focusedEntryID = entryID
            selectedEntryID = entryID
            selectedDetail = nil
            detailRevealed = false
            if entryID != nil {
                loadSelectedDetail(revealPassword: false)
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }


    func prepareEditEntry() {
        guard let detail = selectedDetail else {
            statusMessage = L10n.text("items.select_first")
            return
        }
        editEntryGroup = normalizeGroupPath(detail.group_path)
        editEntryTitle = detail.title ?? ""
        editEntryUsername = detail.username ?? ""
        editEntryPassword = ""
        editEntryPasswordDraft.clear()
        editEntryPasswordGeneratorOptions = passwordGeneratorOptions(from: detail.password_generator_options) ?? passwordGeneratorOptions
        editEntryURL = detail.url ?? ""
        editEntryNotes = detail.notes ?? ""
        showEditEntrySheet = true
    }

    func saveEditedEntry() {
        guard unlocked, let selectedEntryID, let original = selectedDetail else { return }
        let title = editEntryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = editEntryGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !group.isEmpty else {
            statusMessage = L10n.text("items.validation")
            return
        }
        do {
            var report = try backend.editEntry(EditEntryFfiRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                entry_id: selectedEntryID,
                entry: EditEntryInput(
                    title: title,
                    username: emptyToNil(editEntryUsername),
                    password: editEntryPassword.isEmpty ? nil : editEntryPassword,
                    url: emptyToNil(editEntryURL),
                    notes: emptyToNil(editEntryNotes),
                    password_generator_options: editEntryPasswordDraft.generatedOptions.map(passwordGeneratorFfiOptions)
                ),
                backup_dir: nil,
                no_backup: true
            ))
            let originalGroup = normalizeGroupPath(original.group_path)
            if group != originalGroup {
                report = try backend.moveEntry(MoveEntryFfiRequest(
                    path: vaultPath,
                    password: currentPasswordForSession(),
                    key_file: optionalKeyFilePath(),
                    entry_id: selectedEntryID,
                    group_path: group,
                    backup_dir: nil,
                    no_backup: false
                ))
            }
            showEditEntrySheet = false
            clearEditEntryDraft()
            refreshAfterWrite(selecting: selectedEntryID)
            statusMessage = writeStatus(report)
        } catch {
            statusMessage = error.localizedDescription
        }
    }


    func cancelEditEntry() {
        showEditEntrySheet = false
        clearEditEntryDraft()
    }

    private func clearEditEntryDraft() {
        editEntryGroup = ""
        editEntryTitle = ""
        editEntryUsername = ""
        editEntryPassword = ""
        editEntryPasswordDraft.clear()
        editEntryPasswordGeneratorOptions = .defaults
        editEntryURL = ""
        editEntryNotes = ""
    }

    func selectRecentVault(_ recent: RecentVault) {
        vaultPath = recent.path
        keyFilePath = recent.keyFilePath ?? ""
        masterPassword = ""
        unlockPasswordFocusRequest += 1
        statusMessage = L10n.text("status.recent_selected")
    }

    func clearRecentVaults() {
        recentVaults = []
        UserDefaults.standard.removeObject(forKey: Self.recentVaultsKey)
        statusMessage = L10n.text("status.recent_cleared")
    }

    private func loadRecentVaults() {
        guard let data = UserDefaults.standard.data(forKey: Self.recentVaultsKey),
              let decoded = try? JSONDecoder().decode([RecentVault].self, from: data) else {
            recentVaults = []
            return
        }
        recentVaults = decoded.filter { !$0.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func rememberCurrentVault() {
        let path = vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        let keyFile = optionalKeyFilePath()
        let current = RecentVault(path: path, keyFilePath: keyFile)
        var updated = [current]
        updated.append(contentsOf: recentVaults.filter { $0.path != path })
        recentVaults = Array(updated.prefix(10))
        if let data = try? JSONEncoder().encode(recentVaults) {
            UserDefaults.standard.set(data, forKey: Self.recentVaultsKey)
        }
    }

    func prepareCreateVault() {
        guard !unlocked else { return }
        let panel = NSSavePanel()
        panel.title = L10n.text("create.panel_title")
        panel.prompt = L10n.text("create.panel_continue")
        panel.nameFieldStringValue = "Passwords.kdbx"
        panel.allowedContentTypes = [UTType(filenameExtension: "kdbx") ?? .data]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            statusMessage = L10n.text("create.error.existing")
            return
        }
        newVaultPath = url.path
        newVaultPassword = ""
        newVaultPasswordConfirmation = ""
        newVaultError = nil
        newVaultPasswordDraft.clear()
        newVaultConfirmationWasEdited = false
        newVaultUsedGenerator = false
        newVaultRecoveryAcknowledged = false
        showCreateVaultSheet = true
    }

    func cancelCreateVault() {
        showCreateVaultSheet = false
        newVaultPath = ""
        newVaultPassword = ""
        newVaultPasswordConfirmation = ""
        newVaultError = nil
        newVaultPasswordDraft.clear()
        newVaultConfirmationWasEdited = false
        newVaultUsedGenerator = false
        newVaultRecoveryAcknowledged = false
    }

    func createVault() {
        guard !unlocked else { return }
        guard !newVaultPassword.isEmpty else {
            newVaultError = L10n.text("create.error.empty_password")
            return
        }
        guard newVaultPassword.utf8.count <= 1024 else {
            newVaultError = L10n.text("create.error.long_password")
            return
        }
        guard newVaultPassword == newVaultPasswordConfirmation else {
            newVaultError = L10n.text("create.error.mismatch")
            return
        }
        guard !newVaultUsedGenerator || newVaultRecoveryAcknowledged else {
            newVaultError = L10n.text("create.error.recovery_acknowledgment")
            return
        }
        let path = newVaultPath
        let password = newVaultPassword
        do {
            let snapshot = try backend.createVault(CreateVaultRequest(path: path, password: password))
            vaultPath = path
            keyFilePath = ""
            entries = snapshot.entries
            visibleEntries = snapshot.entries
            groups = snapshot.groups
            passkeys = snapshot.passkeys
            selectedGroup = nil
            focusedEntryID = nil
            selectedEntryID = nil
            selectedDetail = nil
            detailRevealed = false
            unlocked = true
            sessionPassword = password
            startPasskeyIpcServer()
            startIdleLockMonitor()
            rememberCurrentVault()
            cancelCreateVault()
            masterPassword = ""
            diagnosticLastErrorKind = nil
            statusMessage = L10n.text("create.success")
        } catch {
            newVaultError = error.localizedDescription
        }
    }

    func chooseVault() {
        guard !unlocked else { return }
        if let url = openFilePanel(title: L10n.text("menu.open_vault"), allowedExtensions: ["kdbx", "kdb"]) {
            vaultPath = url.path
            unlockPasswordFocusRequest += 1
            statusMessage = L10n.format("status.vault_selected", url.lastPathComponent)
        }
    }

    func chooseKeyFile() {
        guard !unlocked else { return }
        if let url = openFilePanel(title: L10n.text("unlock.key_file"), allowedExtensions: nil) {
            keyFilePath = url.path
            statusMessage = L10n.format("status.key_selected", url.lastPathComponent)
        }
    }

    func unlockVault() {
        guard !vaultPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusMessage = L10n.text("status.choose_vault")
            return
        }
        guard !masterPassword.isEmpty else {
            statusMessage = L10n.text("status.enter_password")
            return
        }

        do {
            let snapshot = try backend.unlockSnapshot(vaultRequest())
            entries = snapshot.entries
            visibleEntries = snapshot.entries
            groups = snapshot.groups
            passkeys = snapshot.passkeys
            selectedGroup = nil
            focusedEntryID = nil
            selectedEntryID = nil
            selectedDetail = nil
            detailRevealed = false
            unlocked = true
            sessionPassword = masterPassword
            startPasskeyIpcServer()
            startIdleLockMonitor()
            rememberCurrentVault()
            masterPassword = ""
            diagnosticLastErrorKind = nil
            statusMessage = L10n.format("status.unlocked", snapshot.entries.count)
        } catch {
            diagnosticLastErrorKind = .unlockFailed
            unlockPasswordFocusRequest += 1
            statusMessage = error.localizedDescription
        }
    }

    func search() {
        updateSearchResults(showStatus: true)
    }

    func updateSearchResults(showStatus: Bool = false) {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            visibleEntries = entries
        } else {
            visibleEntries = entries.filter { entry in
                [entry.title, entry.username, entry.url, Optional(entry.group_path)]
                    .compactMap { $0?.lowercased() }
                    .contains { $0.contains(query) }
            }
        }
        focusedEntryID = nil
        selectedEntryID = nil
        selectedDetail = nil
        detailRevealed = false
        if showStatus {
            statusMessage = query.isEmpty
                ? L10n.format("status.search_count", visibleEntries.count)
                : L10n.format("status.search_results", visibleEntries.count)
        }
    }

    func resetList() {
        searchQuery = ""
        visibleEntries = entries
        focusedEntryID = nil
        selectedEntryID = nil
        selectedDetail = nil
        detailRevealed = false
        statusMessage = L10n.format("status.search_count", entries.count)
    }

    func toggleRevealPassword() {
        loadSelectedDetail(revealPassword: !detailRevealed)
    }

    func copyUsername() {
        guard let value = selectedDetail?.username, !value.isEmpty else { return }
        copyWithOwnedClear(value, label: L10n.text("copy.username"))
    }

    func copyURL() {
        guard let value = selectedDetail?.url, !value.isEmpty else { return }
        copyWithOwnedClear(value, label: L10n.text("copy.website"))
    }

    func copyPassword() {
        guard unlocked, let selectedEntryID else { return }
        do {
            let request = ShowEntryRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                selector_kind: "id",
                selector_value: selectedEntryID,
                reveal_password: true
            )
            let detail = try backend.showEntry(request)
            guard let password = detail.password, !password.isEmpty else { return }
            copyWithOwnedClear(password, label: L10n.text("copy.password"))
            minimizeAfterPasswordCopyIfEnabled()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func copyTotp() {
        guard unlocked, let selectedEntryID, selectedDetail?.has_totp == true else { return }
        do {
            let request = TotpRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                selector_kind: "id",
                selector_value: selectedEntryID
            )
            let code = try backend.totpCode(request)
            copyWithOwnedClear(code.code, label: L10n.text("copy.verification_code"))
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func loadSelectedDetail(revealPassword: Bool) {
        guard unlocked, let selectedEntryID else { return }
        do {
            let request = ShowEntryRequest(
                path: vaultPath,
                password: currentPasswordForSession(),
                key_file: optionalKeyFilePath(),
                selector_kind: "id",
                selector_value: selectedEntryID,
                reveal_password: revealPassword
            )
            selectedDetail = try backend.showEntry(request)
            detailRevealed = revealPassword
            statusMessage = L10n.text("status.details_loaded")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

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
        do {
            let response = try backend.assertPasskey(PasskeyAssertionFfiRequest(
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
            ))
            statusMessage = L10n.text("browser_signin.approved")
            do {
                passkeys = try backend.listPasskeys(vaultRequest())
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
    private func completeExternalPasskeyApproval(lease: PasskeyApprovalLease, response: ExternalPasskeyIpcResponse) -> Bool {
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

    private func externalPasskeyError(id: String, kind: String, message: String) -> ExternalPasskeyIpcResponse {
        ExternalPasskeyIpcResponse(
            id: id,
            ok: false,
            data: nil,
            error: ExternalPasskeyIpcError(kind: kind, message: message)
        )
    }

    private func startPasskeyIpcServer() {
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

    private func stopPasskeyIpcServer(allowPendingResponses: Bool = false) {
        passkeyIpcServer?.stop(allowPendingResponses: allowPendingResponses)
        passkeyIpcServer = nil
        passkeyIpcSession?.invalidate()
        passkeyIpcSession = nil
    }

    func focusEntry(_ entryID: String) {
        focusedEntryID = entryID
    }

    func selectEntry(_ entryID: String) {
        focusedEntryID = entryID
        selectedEntryID = entryID
    }

    func selectAdjacentEntry(delta: Int) {
        let candidates = filteredEntries
        guard !candidates.isEmpty else { return }
        let currentID = focusedEntryID ?? selectedEntryID
        let currentIndex = currentID.flatMap { id in candidates.firstIndex { $0.id == id } }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + delta, 0), candidates.count - 1)
        } else {
            nextIndex = delta < 0 ? candidates.count - 1 : 0
        }
        let nextEntryID = candidates[nextIndex].id
        focusedEntryID = nextEntryID
        selectedEntryID = nextEntryID
    }

    func openSelectedEntryDetail() {
        guard let entryID = focusedEntryID ?? selectedEntryID else { return }
        let previousEntryID = selectedEntryID
        selectedEntryID = entryID
        if previousEntryID == entryID {
            loadSelectedDetail(revealPassword: false)
        }
    }

    func copyValue(_ value: String, label: String) {
        guard !value.isEmpty else { return }
        copyWithOwnedClear(value, label: label)
    }

    func focusDetailAttribute() {
        detailFocusRequest += 1
    }

    func focusSearch() {
        guard unlocked else { return }
        searchFocusRequest += 1
    }

    func lockVault(automatic: Bool = false) {
        stopIdleLockMonitor()
        if let externalApproval = pendingExternalPasskeyApproval {
            _ = completeExternalPasskeyApproval(
                lease: externalApproval.lease,
                response: externalPasskeyError(id: externalApproval.request.id, kind: "locked", message: "Anahtar was locked before approval.")
            )
        }
        stopPasskeyIpcServer(allowPendingResponses: true)
        unlocked = false
        masterPassword = ""
        sessionPassword = ""
        entries = []
        visibleEntries = []
        groups = []
        passkeys = []
        searchQuery = ""
        selectedGroup = nil
        focusedEntryID = nil
        selectedEntryID = nil
        selectedDetail = nil
        detailRevealed = false
        selectedPasskeyForSign = nil
        showPasskeyApprovalSheet = false
        passkeyChallenge = ""
        passkeyOrigin = ""
        passkeyApprovalSource = "local test"
        showAuditWindow = false
        cancelAddEntry()
        cancelEditEntry()
        cancelCreateVault()
        clearClipboardTimer()
        toastDismissTask?.cancel()
        toastDismissTask = nil
        statusMessage = automatic
            ? L10n.text("status.auto_locked")
            : L10n.text("status.locked")
    }

    func refresh() {
        guard unlocked else {
            refreshBackendStatus()
            return
        }
        do {
            let snapshot = try backend.unlockSnapshot(vaultRequest())
            entries = snapshot.entries
            groups = snapshot.groups
            passkeys = snapshot.passkeys
            visibleEntries = snapshot.entries
            focusedEntryID = nil
            selectedEntryID = nil
            selectedDetail = nil
            detailRevealed = false
            statusMessage = L10n.format("status.refreshed", entries.count)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func minimizeAfterPasswordCopyIfEnabled() {
        guard minimizeAfterPasswordCopy else { return }
        DispatchQueue.main.async {
            let window = NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isKeyWindow && !($0 is NSPanel) })
            window?.miniaturize(nil)
        }
    }

    private func copyWithOwnedClear(_ value: String, label: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        clipboardClearTimer?.invalidate()
        clipboardClearTimer = nil
        guard let clearAfter = clipboardClearInterval.seconds else {
            ownedClipboardValue = nil
            statusMessage = L10n.format("status.copied_no_clear", label)
            return
        }
        ownedClipboardValue = value
        scheduleClipboardClear(after: clearAfter)
        statusMessage = L10n.format(
            "status.copied_clear",
            label,
            L10n.clipboardInterval(clipboardClearInterval)
        )
    }

    private func scheduleClipboardClear(after seconds: TimeInterval) {
        clipboardClearTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.clearClipboardIfOwned()
            }
        }
    }

    private func clearClipboardIfOwned() {
        guard let ownedClipboardValue else { return }
        let pasteboard = NSPasteboard.general
        if pasteboard.string(forType: .string) == ownedClipboardValue {
            pasteboard.clearContents()
            statusMessage = L10n.text("status.clipboard_cleared")
        }
        self.ownedClipboardValue = nil
        clipboardClearTimer = nil
    }

    private func clearClipboardTimer() {
        clipboardClearTimer?.invalidate()
        clipboardClearTimer = nil
        ownedClipboardValue = nil
    }


    private func emptyToNil(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func writeStatus(_ report: WriteReport) -> String {
        report.backup_path == nil
            ? L10n.text("status.saved")
            : L10n.text("status.saved_backup")
    }

    private func confirm(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.text("common.continue"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func prompt(title: String, message: String, defaultValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.text("common.save"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        let field = NSTextField(string: defaultValue)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func vaultRequest() -> VaultRequest {
        VaultRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath())
    }

    private func currentPasswordForSession() -> String {
        unlocked ? sessionPassword : masterPassword
    }

    private func optionalKeyFilePath() -> String? {
        let trimmed = keyFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func passwordGeneratorFfiOptions(_ options: PasswordGeneratorOptions) -> PasswordGeneratorFfiOptions {
        PasswordGeneratorFfiOptions(
            length: options.length,
            include_digits: options.includeDigits,
            include_symbols: options.includeSymbols,
            exclude_ambiguous: options.excludeAmbiguous
        )
    }

    private func passwordGeneratorOptions(from options: PasswordGeneratorFfiOptions?) -> PasswordGeneratorOptions? {
        guard let options else { return nil }
        let converted = PasswordGeneratorOptions(
            length: options.length,
            includeDigits: options.include_digits,
            includeSymbols: options.include_symbols,
            excludeAmbiguous: options.exclude_ambiguous
        )
        return converted.isValidForUI ? converted : nil
    }

    private var rootGroupPath: String? {
        groups.first(where: { !$0.path.contains("/") })?.path
    }

    func normalizeGroupPath(_ path: String) -> String {
        EntryDestinationPolicy.normalizedPath(path, rootPath: rootGroupPath)
    }

    private func openFilePanel(title: String, allowedExtensions: [String]?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let allowedExtensions {
            panel.allowedContentTypes = allowedExtensions.map { UTType(filenameExtension: $0) ?? .data }
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
