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
import AnahtarKeymap
import AnahtarAgentIpc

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
    /// Moving the folder cursor filters items right away (N1); keep the item cursor inside the list.
    @Published var selectedGroupSelection = GroupSelection.allEntries {
        didSet {
            guard selectedGroupSelection != oldValue else { return }
            if let selectedEntryID, filteredEntries.contains(where: { $0.id == selectedEntryID }) { return }
            selectedEntryID = filteredEntries.first?.id
        }
    }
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
    /// Which pane the keyboard drives. The entry cursor is `selectedEntryID`.
    @Published var focus: KeyContext = .items
    @Published private(set) var keymap = KeymapPreferences.load()
    /// Bumped to ask the main window to open (or raise) the detail window.
    @Published var detailWindowRequest = 0
    @Published var selectedEntryID: String? = nil {
        didSet {
            if selectedEntryID != oldValue {
                showCachedDetail()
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
    @Published var agentAccessEnabled = AppModel.loadAgentAccessEnabled()
    var agentServer: AgentSocketServer?
    var agentGrants = AgentGrantStore()
    var pendingAgentApproval: PendingAgentApproval?

    private static let recentVaultsKey = "AnahtarRecentVaults"
    private static var browserSignInPreviewEnabled: Bool {
#if DEBUG || ANAHTAR_BROWSER_SIGNIN_PREVIEW
        true
#else
        false
#endif
    }
    let backend = BackendBridge()
    /// Serial so two vault writes never overlap; keeps KDF/IO off the main thread.
    let backendQueue = DispatchQueue(label: "app.anahtar.backend", qos: .userInitiated)
    /// Bumped on lock so results that arrive from an older session are dropped.
    var sessionGeneration = 0
    /// Cursor per vault path, kept in memory for this app session so unlock returns to it (N4).
    var savedCursors: [String: SavedCursor] = [:]
    var keyMatcher = KeySequenceMatcher()
    var entryDetails: [String: EntryDetail] = [:]
    var recycleBinPath: String?
    var vaultFingerprint: String?
    @Published private(set) var backendBusy = false
    var backendCallsInFlight = 0 {
        didSet { backendBusy = backendCallsInFlight > 0 }
    }
    private var sessionPassword = ""
    var diagnosticLastErrorKind: DiagnosticErrorKind?
    private var toastDismissTask: Task<Void, Never>?
    struct PendingExternalPasskeyApproval {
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

    static var externalPasskeyApprovalTimeout: DispatchTimeInterval {
#if DEBUG
        if let rawSeconds = ProcessInfo.processInfo.environment["ANAHTAR_PASSKEY_APPROVAL_TIMEOUT_SECONDS"],
           let seconds = Int(rawSeconds),
           (1...300).contains(seconds) {
            return .seconds(seconds)
        }
#endif
        return .seconds(5 * 60)
    }
    var passkeyIpcServer: PasskeyIpcServer?
    private var globalShortcutManager: GlobalShortcutManager?
    private var idleLockTimer: Timer?
    private var idleLockSessionStartedAt: TimeInterval?
    var passkeyIpcSession: PasskeyIpcSession?
    var externalPasskeyApprovalLifecycle = PasskeyApprovalLifecycle()
    var pendingExternalPasskeyApproval: PendingExternalPasskeyApproval?

    init() {
        loadRecentVaults()
        configureGlobalShortcut()
        syncAgentDisabledMarker()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopAgentServer()
                try? FileManager.default.removeItem(atPath: Self.agentDisabledMarkerPath)
            }
        }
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

    func bringAnahtarToFront() {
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

    var clipboardClearTimer: Timer?
    var ownedClipboardValue: String?

    var filteredEntries: [EntrySummary] {
        visibleEntries.filter { entry in
            let entryPath = normalizeGroupPath(entry.group_path)
            guard let selectedGroup else {
                // Trashed items stay out of "All Items"; open the recycle bin folder to see them.
                return !isPath(entryPath, inside: recycleBinPath)
            }
            return isPath(entryPath, inside: selectedGroup)
        }
    }

    /// "All Items" count, matching the list: recycle-bin entries are excluded.
    var allItemsCount: Int {
        entries.filter { !isPath(normalizeGroupPath($0.group_path), inside: recycleBinPath) }.count
    }

    private func isPath(_ path: String, inside group: String?) -> Bool {
        guard let group else { return false }
        return path == group || path.hasPrefix("\(group)/")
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


    /// Nothing to copy: leave the clipboard alone and say so (N9).
    func noValueToast() {
        showToast(L10n.text("copy.no_value"))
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
        let request = AddEntryFfiRequest(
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
            no_backup: false
        )
        perform(write: true, { try $0.addEntry(request) }, onError: { [weak self] error in
            self?.newEntryError = error.localizedDescription
        }) { [weak self] report in
            guard let self else { return }
            showAddEntrySheet = false
            clearNewEntryDraft()
            await refreshAfterWrite(selecting: report.changed_entry_id)
            statusMessage = writeStatus(report)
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
        // Items already in the recycle bin are deleted for good (D14).
        let permanent = entries.first { $0.id == selectedEntryID }
            .map { isPath(normalizeGroupPath($0.group_path), inside: recycleBinPath) } ?? false
        guard confirm(
            title: L10n.text(permanent ? "items.delete_permanently_title" : "items.trash_title"),
            message: L10n.text(permanent ? "items.delete_permanently_message" : "items.trash_message")
        ) else { return }
        let request = EntryIdFfiRequest(
            path: vaultPath,
            password: currentPasswordForSession(),
            key_file: optionalKeyFilePath(),
            entry_id: selectedEntryID,
            backup_dir: nil,
            no_backup: false
        )
        // The cursor moves to the next item, or the previous one at the end of the list (N10).
        let list = filteredEntries
        let index = list.firstIndex { $0.id == selectedEntryID }
        let nextID = index.flatMap { i in i + 1 < list.count ? list[i + 1].id : (i > 0 ? list[i - 1].id : nil) }
        perform(write: true, { try permanent ? $0.deleteEntry(request) : $0.trashEntry(request) }) { [weak self] report in
            guard let self else { return }
            await refreshAfterWrite(selecting: nextID)
            statusMessage = "\(L10n.text(permanent ? "items.deleted_permanently" : "items.moved_to_trash")) \(writeStatus(report))"
        }
    }

    var isRecycleBinSelected: Bool {
        selectedGroup != nil && selectedGroup == recycleBinPath
    }

    /// Entries in the recycle bin and its subfolders.
    var recycleBinEntryCount: Int {
        entries.filter { isPath(normalizeGroupPath($0.group_path), inside: recycleBinPath) }.count
    }

    func emptyRecycleBin() {
        let count = recycleBinEntryCount
        guard unlocked, count > 0 else { return }
        guard confirm(
            title: L10n.text("folders.empty_bin_title"),
            message: L10n.format("folders.empty_bin_message", count)
        ) else { return }
        let request = VaultWriteFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), backup_dir: nil, no_backup: false)
        perform(write: true, { try $0.emptyRecycleBin(request) }) { [weak self] report in
            guard let self else { return }
            await refreshAfterWrite(selecting: nil)
            statusMessage = "\(L10n.text("folders.bin_emptied")) \(writeStatus(report))"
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
        let request = GroupFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), group_path: groupPath, backup_dir: nil, no_backup: false)
        perform(write: true, { try $0.addGroup(request) }) { [weak self] report in
            guard let self else { return }
            await refreshAfterWrite(selecting: nil)
            selectedGroup = groupPath
            statusMessage = writeStatus(report)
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
        let request = RenameGroupFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), group_path: selectedGroup, new_name: value, backup_dir: nil, no_backup: false)
        perform(write: true, { try $0.renameGroup(request) }) { [weak self] report in
            guard let self else { return }
            await refreshAfterWrite(selecting: nil)
            statusMessage = writeStatus(report)
        }
    }

    func deleteSelectedGroup() {
        guard unlocked, let selectedGroup else { return }
        guard confirm(
            title: L10n.text("folders.delete_title"),
            message: L10n.format("folders.delete_message", selectedGroup)
        ) else { return }
        let request = GroupFfiRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath(), group_path: selectedGroup, backup_dir: nil, no_backup: false)
        perform(write: true, { try $0.deleteGroup(request) }) { [weak self] report in
            guard let self else { return }
            self.selectedGroup = nil
            await refreshAfterWrite(selecting: nil)
            statusMessage = writeStatus(report)
        }
    }

    func runAudit() {
        guard unlocked else { return }
        let request = vaultRequest()
        perform({ try $0.auditVault(request) }) { [weak self] report in
            guard let self else { return }
            auditFindings = report.findings
            showAuditWindow = true
            statusMessage = report.findings.isEmpty
                ? L10n.text("security.summary.none")
                : L10n.format("security.summary.count", report.findings.count)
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
        let request = EditEntryFfiRequest(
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
                password_generator_options: editEntryPasswordDraft.generatedOptions.map(passwordGeneratorFfiOptions),
                group_path: group != normalizeGroupPath(original.group_path) ? group : nil
            ),
            backup_dir: nil,
            no_backup: false
        )
        perform(write: true, { try $0.editEntry(request) }) { [weak self] report in
            guard let self else { return }
            showEditEntrySheet = false
            clearEditEntryDraft()
            await refreshAfterWrite(selecting: selectedEntryID)
            statusMessage = writeStatus(report)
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
        guard !backendBusy else { return }
        perform({ backend in
            let snapshot = try backend.createVault(CreateVaultRequest(path: path, password: password))
            return LoadedSnapshot(snapshot: snapshot, fingerprint: Self.fingerprint(ofVaultAt: path))
        }, onError: { [weak self] error in
            self?.newVaultError = error.localizedDescription
        }) { [weak self] loaded in
            guard let self, !unlocked else { return }
            vaultPath = path
            keyFilePath = ""
            applySnapshot(loaded)
            restoreCursor(for: path)
            unlocked = true
            sessionPassword = password
            startPasskeyIpcServer()
            startAgentServer()
            startIdleLockMonitor()
            rememberCurrentVault()
            cancelCreateVault()
            masterPassword = ""
            diagnosticLastErrorKind = nil
            statusMessage = L10n.text("create.success")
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

        guard !backendBusy else { return }
        let request = vaultRequest()
        let password = masterPassword
        statusMessage = L10n.text("status.unlocking")
        Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await loadSnapshot(request)
                guard !unlocked else { return }
                applySnapshot(loaded)
                restoreCursor(for: request.path)
                unlocked = true
                sessionPassword = password
                startPasskeyIpcServer()
                startAgentServer()
                startIdleLockMonitor()
                rememberCurrentVault()
                masterPassword = ""
                diagnosticLastErrorKind = nil
                statusMessage = L10n.format("status.unlocked", loaded.snapshot.entries.count)
            } catch {
                diagnosticLastErrorKind = .unlockFailed
                unlockPasswordFocusRequest += 1
                statusMessage = error.localizedDescription
            }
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
        selectedEntryID = nil
        if showStatus {
            statusMessage = query.isEmpty
                ? L10n.format("status.search_count", visibleEntries.count)
                : L10n.format("status.search_results", visibleEntries.count)
        }
    }

    func resetList() {
        searchQuery = ""
        visibleEntries = entries
        selectedEntryID = nil
        statusMessage = L10n.format("status.search_count", entries.count)
    }

    func toggleRevealPassword() {
        loadSelectedDetail(revealPassword: !detailRevealed)
    }

    func copyUsername() {
        guard let value = selectedDetail?.username, !value.isEmpty else { return noValueToast() }
        copyWithOwnedClear(value, label: L10n.text("copy.username"))
    }

    func copyURL() {
        guard let value = selectedDetail?.url, !value.isEmpty else { return noValueToast() }
        copyWithOwnedClear(value, label: L10n.text("copy.website"))
    }

    func copyPassword() {
        guard unlocked, let selectedEntryID else { return }
        let request = ShowEntryRequest(
            path: vaultPath,
            password: currentPasswordForSession(),
            key_file: optionalKeyFilePath(),
            selector_kind: "id",
            selector_value: selectedEntryID,
            reveal_password: true
        )
        perform({ try $0.showEntry(request) }) { [weak self] detail in
            guard let self else { return }
            guard let password = detail.password, !password.isEmpty else { return noValueToast() }
            copyWithOwnedClear(password, label: L10n.text("copy.password"))
            minimizeAfterPasswordCopyIfEnabled()
        }
    }

    func copyTotp() {
        guard unlocked, let selectedEntryID else { return }
        guard selectedDetail?.has_totp == true else { return noValueToast() }
        let request = TotpRequest(
            path: vaultPath,
            password: currentPasswordForSession(),
            key_file: optionalKeyFilePath(),
            selector_kind: "id",
            selector_value: selectedEntryID
        )
        perform({ try $0.totpCode(request) }) { [weak self] code in
            self?.copyWithOwnedClear(code.code, label: L10n.text("copy.verification_code"))
        }
    }

    /// Non-secret details come from the unlock snapshot; only revealing the password reopens the vault.
    func loadSelectedDetail(revealPassword: Bool) {
        guard unlocked, let selectedEntryID else { return }
        guard revealPassword else {
            showCachedDetail()
            return
        }
        let request = ShowEntryRequest(
            path: vaultPath,
            password: currentPasswordForSession(),
            key_file: optionalKeyFilePath(),
            selector_kind: "id",
            selector_value: selectedEntryID,
            reveal_password: true
        )
        perform({ try $0.showEntry(request) }) { [weak self] detail in
            // The user may have moved to another entry while the vault was opening.
            guard let self, self.selectedEntryID == detail.id else { return }
            selectedDetail = detail
            detailRevealed = true
            statusMessage = L10n.text("status.details_loaded")
        }
    }

    func selectEntry(_ entryID: String) {
        selectedEntryID = entryID
        focus = .items
    }

    func selectAdjacentEntry(delta: Int) {
        let candidates = filteredEntries
        guard !candidates.isEmpty else { return }
        let currentID = selectedEntryID
        let currentIndex = currentID.flatMap { id in candidates.firstIndex { $0.id == id } }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + delta, 0), candidates.count - 1)
        } else {
            nextIndex = delta < 0 ? candidates.count - 1 : 0
        }
        selectedEntryID = candidates[nextIndex].id
    }

    func openSelectedEntryDetail() {
        guard selectedEntryID != nil else { return }
        detailWindowRequest += 1
    }

    func setKeymap(_ keymap: Keymap) {
        self.keymap = keymap
        KeymapPreferences.save(keymap)
    }

    /// Puts the cursor back where it was when this vault was last locked; otherwise the first item.
    func restoreCursor(for path: String) {
        let saved = savedCursors[path]
        var group = saved?.group ?? .allEntries
        if case let .group(groupPath) = group, !groups.contains(where: { normalizeGroupPath($0.path) == groupPath }) {
            group = .allEntries
        }
        selectedGroupSelection = group
        let candidates = filteredEntries
        let entryID = saved?.entryID.flatMap { id in candidates.contains { $0.id == id } ? id : nil }
        selectedEntryID = entryID ?? candidates.first?.id
        focus = saved?.focus ?? .items
        showCachedDetail()
    }

    func copyValue(_ value: String, label: String) {
        guard !value.isEmpty else { return }
        copyWithOwnedClear(value, label: label)
    }

    func focusSearch() {
        guard unlocked else { return }
        focus = .search
        // ⌘F from the detail window brings the main window forward.
        DetailWindowRegistry.mainWindow?.makeKeyAndOrderFront(nil)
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
        stopAgentServer()
        if unlocked {
            savedCursors[vaultPath] = SavedCursor(
                focus: focus == .items ? .items : .groups,
                group: selectedGroupSelection,
                entryID: selectedEntryID
            )
        }
        sessionGeneration += 1
        unlocked = false
        masterPassword = ""
        sessionPassword = ""
        entryDetails = [:]
        recycleBinPath = nil
        vaultFingerprint = nil
        entries = []
        visibleEntries = []
        groups = []
        passkeys = []
        searchQuery = ""
        selectedGroup = nil
        selectedEntryID = nil
        selectedDetail = nil
        detailRevealed = false
        focus = .items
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

    /// Reloads from disk. After a write conflict it keeps the status message and the selection,
    /// so an open edit sheet can be saved again on top of the reloaded vault.
    func refresh(afterConflict: Bool = false) {
        guard unlocked else {
            refreshBackendStatus()
            return
        }
        let request = vaultRequest()
        let generation = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await loadSnapshot(request)
                guard generation == sessionGeneration else { return }
                applySnapshot(loaded)
                if let selectedEntryID, entryDetails[selectedEntryID] != nil {
                    showCachedDetail()
                } else {
                    selectedEntryID = nil
                    selectedDetail = nil
                    detailRevealed = false
                }
                if !afterConflict {
                    statusMessage = L10n.format("status.refreshed", entries.count)
                }
            } catch {
                guard generation == sessionGeneration else { return }
                statusMessage = error.localizedDescription
            }
        }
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

    func confirm(title: String, message: String) -> Bool {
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

    func vaultRequest() -> VaultRequest {
        VaultRequest(path: vaultPath, password: currentPasswordForSession(), key_file: optionalKeyFilePath())
    }

    func currentPasswordForSession() -> String {
        unlocked ? sessionPassword : masterPassword
    }

    func optionalKeyFilePath() -> String? {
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

struct SavedCursor {
    let focus: KeyContext
    let group: GroupSelection
    let entryID: String?
}
